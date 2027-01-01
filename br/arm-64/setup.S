// setup.S (arm64): YAML 1.2 (serde_norway 0.9.42 subset) parser, metadata.json parser,
// 4-layer configuration loader, and full tracker discovery (--db, BEADS_DIR, BD_DB/BD_DATABASE/BEADS_DB,
// upward walk for .beads/_beads, symlinks, redirect chains, linked git worktrees, and env vars).
#include "asm.h"
#include "layout.h"
#include "db.h"
#include "line.h"
#include "sysdef.h"
#include "typed.h"

#define S_IFMT   0xF000
#define S_IFIFO  0x1000
#define S_IFDIR  0x4000
#define S_IFREG  0x8000
#define S_IFLNK  0xA000
#define S_IWUSR  0x0080
#define E_NOTDIR 20
#define MAX_DEPTH 64
#define MAX_YAML_DEPTH 32
#define MAX_JSON_DEPTH 64
#define MAX_SYMLINKS 40
#define MAX_REDIRECTS 10

// YAML_NODE (32 bytes)
#define YAML_NULL   0
#define YAML_BOOL   1
#define YAML_SCALAR 2
#define YAML_SEQ    3
#define YAML_MAP    4
#define YAML_TAGGED 5
#define YN_KIND  0
#define YN_DATA  8

// YAML_ENTRY (64 bytes)
#define YE_KEY_P  0
#define YE_IS_STR 16
#define YE_VAL    32
#define YE_SIZE   64

// YAML_KV (32 bytes)
#define YKV_KEY_P 0
#define YKV_VAL_P 16
#define YKV_SIZE  32

// YAML_LINE (48 bytes)

// Growable vector header (24 bytes; allocate 32 on stack/structs)
#define YV_PTR 0
#define YV_LEN 8
#define YV_CAP 16

// DB placement constants (match api.h)
#define DB_PLACE_STANDARD 0
#define DB_PLACE_NAMED    1
#define DB_PLACE_EXTERNAL 2

// Global resolved setup/config state (512 bytes in BSS)
#define SC_START_P              0
#define SC_START_N              8
#define SC_START_CAP            16
#define SC_RUN_P                24
#define SC_RUN_N                32
#define SC_RUN_CAP              40
#define SC_ACTOR_P              48
#define SC_ACTOR_N              56
#define SC_DB_OV_P              64
#define SC_DB_OV_N              72
#define SC_META_DB_P            80
#define SC_META_DB_N            88
#define SC_META_JSONL_P         96
#define SC_META_JSONL_N         104
#define SC_ISSUE_PFX_P          112
#define SC_ISSUE_PFX_N          120
#define SC_LOCK_TIMEOUT         128
#define SC_RETENTION_DAYS       136
#define SC_DIR_DEV              144
#define SC_DIR_INO              152
#define SC_NO_DB                160
#define SC_NO_AUTO_IMPORT       161
#define SC_NO_AUTO_FLUSH        162
#define SC_HISTORY_ENABLED      163
#define SC_HAS_LOCK_TIMEOUT     164
#define SC_HAS_RETENTION        165
#define SC_INHERITED_ENABLED    166
#define SC_PREFIX_UNUSABLE      167
#define SC_HAS_CONFIGURED_PFX   168
#define SC_DB_PLACE             169
#define SC_HAS_CLI_DB           170
#define SC_FAST_OPEN_DISABLED   171
#define SC_STARTUP_CACHE        172
#define SC_DISPLAY_COLOR        173
#define SC_PROJ_INHERITED       174
#define SC_HAS_BR_INH           175
#define SC_BR_INH_VAL           176
#define SC_YAML_ALLOW_DUP       177
#define SC_EMIT_FAULT           178
#define E_ISDIR                 21
#define HOLD_TWO_BITS           3
#define HOLD_THREE_BITS         7
#define HOLD_THREE_OPEN_BITS    15
#define H_SIZE_LOCAL            128
#define SC_DIR_MODE             180
#define SC_DB_PAR_MODE          184
#define SC_DB_MODE              188
#define SC_DB_GID               192
#define SC_ENV_HOME_P           200
#define SC_ENV_HOME_N           208
#define SC_ENV_BEADS_DIR        216
#define SC_ENV_BD_DB            224
#define SC_ENV_BD_DATABASE      232
#define SC_ENV_BEADS_DB         240
#define SC_ENV_BEADS_JSONL      248
#define SC_ENV_BEADS_CACHE      256
#define SC_ENV_BR_FMT           264
#define SC_ENV_TOON_FMT         272
#define SC_ENV_NO_COLOR         280
#define SC_ENV_TERM             288
#define SC_CLI_DB               296
#define SC_DB_PARENT_P          304
#define SC_DB_PARENT_N          312
#define SC_DB_FILE_P            320
#define SC_DB_FILE_N            328
#define SC_DB_PAR_DEV           336
#define SC_DB_PAR_INO           344
#define SC_SOURCE_P             352     // STR: the tracker's folder as it was found, before redirects
#define SC_SOURCE_N             360
#define SC_SOURCE_NAMED         368     // u8: 1 if --db or a variable names it, 0 if it was found on the way up
#define SC_WHO                  376     // STR: who names it, as br's errors say it: BEADS_DIR, or database override '..'
#define SC_FSQLITE_SHARED       392     // u8: 1 if FSQLITE_TRUSTED_UNIX_DATABASE or FSQLITE_TRUSTED_UNIX_GID set
#define SC_DB_BAD               393     // u8: 1 if SU_DB exists and is non-reg/symlink/unreadable/nlink!=1/ro-fast-open
#define SC_DB_EXISTS            394     // u8: 1 if lstat(SU_DB) succeeded
#define SC_DB_PAR_MISSING       395     // u8: 1 if SU_DB parent directory does not exist (ENOENT)
#define SC_DB_FROM_CACHE        396     // u8: 1 if SU_DB came from BEADS_CACHE_DIR, 2 if metadata.json names a folder, too
#define SC_DB_RAW_P             400     // STR: exact database_path string for <database-authority sha256=...>
#define SC_DB_RAW_N             408
#define SC_ONLY_PATHS           416     // u8: 1 for setup_settings
#define SC_FOUND                417     // u8: 1 once the tracker's folder is found
#define SC_JSONL_OUTSIDE        418     // u8: 1 if BEADS_JSONL points outside SU_DIR (non-sync storage cmd)
#define SC_JSONL_NAMED          419     // u8: 1 if SU_JSONL is what BEADS_JSONL says, as it's spelled there
#define SC_JSONL_BY_DB          420     // u8: 1 if SU_JSONL is the file beside the database of --db
#define SC_SAYS_WHY             422     // u8: 1 if setup_open_fault has br's words for what stopped it: the redirect, or something odd in issues.jsonl's place
#define SC_JSONL_NAME           423     // u8: what is wrong with the name of SU_JSONL (s_jsonl_name_kind), and JN_THERE, JN_SAYS
#define JN_BAD                  1       // `br` lets no command use a file of that name
#define JN_SYNC                 2       // `sync` wants .jsonl
#define JN_ODD                  4       // not known what `sync` does with it
#define JN_THERE                8       // JN_BAD, and the file is there
#define JN_ODD_ALL              16      // not known what the others do with it
#define JN_SAYS                 32      // it's the name that .su_fault_jsonl_nonreg tells
#define JN_DOTS                 64      // metadata.json has a name with ".." for it: SC_JSONL_RAW is that whole path as it's spelled
#define JN_INSIDE               128     // and it leads back into the tracker's folder
#define SC_JSONL_RAW            432     // STR
#define SC_FELL_BACK            421     // u8: 1 if br goes on without the database, as it can't bring it to the new schema
#define SK_STATUS    1
#define SK_WITNESS   2
#define SK_FLUSH     3
#define SK_IMPORT    4
#define SK_MERGE     5
#define SK_RECONCILE 6
#define SK_PLAN      9              // --reconcile --dry-run
#define SC_READ                 451     // u8: 1 once the four settings files and metadata.json are read
#define SC_JSONL_REFUSED        450     // u8: a change is made though `br` then doesn't write issues.jsonl: 1 it's outside, 2 for its name
#define SC_JSONL_EXT            449     // u8: why `sync` doesn't take a file outside the tracker's folder (XJ_*), 0 if it does
#define XJ_GIT                  1
#define XJ_NAME                 2       // not .jsonl
#define XJ_OUTSIDE              3       // without --allow-external-jsonl
#define XJ_NONREG               4
#define XJ_LINK                 5
#define XJ_NODIR                6       // it isn't there, and its folder neither
#define SC_DIR_SHUT             448     // u8: 1 if nobody may look up a name in the tracker's folder
#define SC_OVERRIDE_DIR         424     // const char *: explicit routed beads_dir for setup_open_dir
#define SC_SIZE                 512

BSS_SYM(g_setup_cfg, SC_SIZE, 4)
BSS_SYM(g_opened, SU_SIZE, 4)         // SETUP: the first tracker that setup_open opened
BSS_SYM(g_su_config, 8, 3)          // setup_config_fault: 1 for an import, 2

TEXT

// Load st_mode from stat buffer in `base` into `dst`
.macro LOAD_MODE dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_MODE_OFF]
#else
    ldr \dst, [\base, #STAT_MODE_OFF]
#endif
.endm

// Load st_nlink from stat buffer in `base` into `dst`
.macro LOAD_LINKS dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_LINKS_OFF]
#else
    ldr \dst, [\base, #STAT_LINKS_OFF]
#endif
.endm

// Load (st_dev, st_ino) from stat buffer in `base`
.macro LOAD_DEV_INO ddev, dino, base
#ifdef OS_MAC
    ldrsw \ddev, [\base, #0]
#else
    ldr \ddev, [\base, #0]
#endif
    ldr \dino, [\base, #STAT_INO_OFF]
.endm

// ============================================================================
// Basic byte / string / vector / file helpers
// ============================================================================

// s_c_len(x0 = C string) -> x0 length (leaf)
s_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// s_utf8_len(x0 = C string): byte length if valid UTF-8 (RFC 3629), or -1
s_utf8_len:
    mov x1, x0
1:  ldrb w2, [x0]
    cbz w2, 9f
    tbz w2, #7, 2f
    cmp w2, #0xC2
    b.lo 8f
    cmp w2, #0xDF
    b.hi 3f
    ldrb w3, [x0, #1]
    and w4, w3, #0xC0
    cmp w4, #0x80
    b.ne 8f
    add x0, x0, #2
    b 1b
2:  add x0, x0, #1
    b 1b
3:  cmp w2, #0xEF
    b.hi 5f
    ldrb w3, [x0, #1]
    cmp w2, #0xE0
    b.ne 31f
    cmp w3, #0xA0
    b.lo 8f
    cmp w3, #0xBF
    b.hi 8f
    b 33f
31: cmp w2, #0xED
    b.ne 32f
    cmp w3, #0x80
    b.lo 8f
    cmp w3, #0x9F
    b.hi 8f
    b 33f
32: and w4, w3, #0xC0
    cmp w4, #0x80
    b.ne 8f
33: ldrb w3, [x0, #2]
    and w4, w3, #0xC0
    cmp w4, #0x80
    b.ne 8f
    add x0, x0, #3
    b 1b
5:  cmp w2, #0xF4
    b.hi 8f
    ldrb w3, [x0, #1]
    cmp w2, #0xF0
    b.ne 51f
    cmp w3, #0x90
    b.lo 8f
    cmp w3, #0xBF
    b.hi 8f
    b 53f
51: cmp w2, #0xF4
    b.ne 52f
    cmp w3, #0x80
    b.lo 8f
    cmp w3, #0x8F
    b.hi 8f
    b 53f
52: and w4, w3, #0xC0
    cmp w4, #0x80
    b.ne 8f
53: ldrb w3, [x0, #2]
    and w4, w3, #0xC0
    cmp w4, #0x80
    b.ne 8f
    ldrb w3, [x0, #3]
    and w4, w3, #0xC0
    cmp w4, #0x80
    b.ne 8f
    add x0, x0, #4
    b 1b
8:  mov x0, #-1
    ret
9:  sub x0, x0, x1
    ret

// s_starts(x0 = C str, x1 = prefix C str): 1 if str starts with prefix, else 0
s_starts:
1:  ldrb w2, [x1], #1
    cbz w2, 2f
    ldrb w3, [x0], #1
    cmp w2, w3
    b.eq 1b
    mov x0, #0
    ret
2:  mov x0, #1
    ret

// s_starts_n(x0 = ptr, x1 = len, x2 = prefix C str): 1 if ptr[0..len) starts with C str, else 0
s_starts_n:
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

// s_memeq(x0 = a, x1 = a_n, x2 = b, x3 = b_n): 1 if equal, else 0
s_memeq:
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

// s_memeq_c(x0 = ptr, x1 = len, x2 = C string): 1 if equal, else 0
s_memeq_c:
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

// s_copy_c(x0 = dst, x1 = src C string): copies including NUL, returns dst at NUL
s_copy_c:
1:  ldrb w2, [x1], #1
    strb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, #1
    ret

// s_copy_n(x0 = dst, x1 = src, x2 = len): copies len bytes, returns dst + len
s_copy_n:
    cbz x2, 2f
1:  ldrb w3, [x1], #1
    strb w3, [x0], #1
    subs x2, x2, #1
    b.ne 1b
2:  ret

// s_dup_z(x0 = p, x1 = n): arena-allocated copy with trailing NUL. Returns x0 = ptr, x1 = n.
s_dup_z:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov x1, x19
    mov x2, x20
    bl s_copy_n
    strb wzr, [x0]
    sub x0, x0, x20
    mov x1, x20
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_strip_sp_tab(x0 = p, x1 = n): strips ASCII ' ' and '\t' from both ends -> x0 = p', x1 = n'
s_strip_sp_tab:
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

// s_trim_ascii_ws(x0 = p, x1 = n): strips ' ', '\t', '\n', '\r', '\v', '\f' from both ends -> x0, x1
s_trim_ascii_ws:
1:  cbz x1, 3f
    ldrb w2, [x0]
    cmp w2, #' '
    b.eq 11f
    sub w3, w2, #9
    cmp w3, #4                      // 9..13 (\t, \n, \v, \f, \r)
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

// s_trim_uni_impl(x0 = p, x1 = n): trims Unicode White_Space (via white() in record.S) from both ends -> x0, x1
s_trim_uni_impl:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    add x20, x0, x1
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0                     // trimmed start
    mov x21, x19                    // scan cur
    mov x22, x19                    // last non-white end
1:  cmp x21, x20
    b.hs 2f
    mov x0, x21
    mov x1, x20
    bl SYM(white)
    cbnz x0, 11f
    // Not whitespace: advance one UTF-8 byte (or char; non-ws bytes advance at least 1, check UTF-8 lead)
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
2:  mov x0, x19
    sub x1, x22, x19
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// y_vec_push(x0 = YVEC *, x1 = elem_size): appends one zeroed element, returns its address
y_vec_push:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldp x21, x22, [x19, #YV_PTR]    // ptr, len
    ldr x9, [x19, #YV_CAP]
    cmp x22, x9
    b.lo 3f
    lsl x9, x9, #1
    mov x10, #8
    cmp x9, x10
    csel x9, x9, x10, hs
    str x9, [x19, #YV_CAP]
    mul x0, x9, x20
    bl SYM(arena_alloc)
    str x0, [x19, #YV_PTR]
    mul x2, x22, x20
    mov x1, x21
    mov x21, x0
    bl s_copy_n
3:  madd x0, x22, x20, x21
    add x22, x22, #1
    str x22, [x19, #YV_LEN]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// y_buf_push(x0 = YVEC * (byte buffer), x1 = src, x2 = len): appends bytes to growable byte buffer
y_buf_push:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    cbz x2, 9f
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldp x9, x22, [x19, #YV_PTR]     // ptr, len
    ldr x10, [x19, #YV_CAP]
    add x11, x22, x21               // needed
    cmp x11, x10
    b.ls 2f
    // Grow cap until >= needed (min 32)
    mov x12, #32
    cmp x10, x12
    csel x10, x10, x12, hs
1:  cmp x10, x11
    b.hs 11f
    lsl x10, x10, #1
    b 1b
11: str x10, [x19, #YV_CAP]
    mov x0, x10
    bl SYM(arena_alloc)
    ldr x1, [x19, #YV_PTR]
    str x0, [x19, #YV_PTR]
    mov x2, x22
    bl s_copy_n
2:  ldr x9, [x19, #YV_PTR]
    add x0, x9, x22
    mov x1, x20
    mov x2, x21
    bl s_copy_n
    add x22, x22, x21
    str x22, [x19, #YV_LEN]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// y_buf_push_b(x0 = YVEC *, w1 = byte): appends 1 byte
y_buf_push_b:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    strb w1, [sp, #16]
    add x1, sp, #16
    mov x2, #1
    bl y_buf_push
    ldp x29, x30, [sp], #32
    ret

// s_map_reg(x0 = path, w1 = open_flags, x2 = STR *out):
// Opens path, verifies S_IFREG, mmaps if non-empty, closes fd.
// Returns 0 = mapped, 1 = ENOENT/ENOTDIR, -E_ACCES/-E_ISDIR on permission/directory, else -1.
s_map_reg:
    stp x29, x30, [sp, #-(48 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x2
    stp xzr, xzr, [x19]
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #AT_ENOENT
    b.eq 6f
    cmn x0, #E_NOTDIR
    b.eq 6f
    cmn x0, #E_ACCES
    b.eq 9f
    cmn x0, #E_ISDIR
    b.eq 9f
    tbnz x0, #63, 8f
    mov x20, x0
    add x1, sp, #48
    bl SYM(sys_fstat)
    tbnz x0, #63, 7f
    add x9, sp, #48
    LOAD_MODE w2, x9
    and w2, w2, #S_IFMT
    cmp w2, #S_IFDIR
    b.eq 71f
    cmp w2, #S_IFREG
    b.ne 7f
    ldr x21, [sp, #(48 + STAT_SIZE_OFF)]
    cbz x21, 5f
    mov x0, x21
    mov x1, #PROT_READ
    mov x2, #MAP_PRIVATE
    mov x3, x20
    bl SYM(sys_mmap)
    tbnz x0, #63, 7f
    stp x0, x21, [x19]
5:  mov x0, x20
    bl SYM(sys_close)
    mov x0, #0
    b 9f
6:  mov x0, #1
    b 9f
71: mov x0, x20
    bl SYM(sys_close)
    mov x0, #-E_ISDIR
    b 9f
7:  mov x0, x20
    bl SYM(sys_close)
8:  mov x0, #-1
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + STAT_STRUCT)
    ret

// s_cat2(x0 = p1, x1 = n1, x2 = p2, x3 = n2, x4 = STR *out): arena-allocated concatenation with trailing NUL.
s_cat2:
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
    add x24, x20, x22
    add x0, x24, #1
    bl SYM(arena_alloc)
    str x0, [sp, #64]
    mov x1, x19
    mov x2, x20
    bl s_copy_n
    mov x1, x21
    mov x2, x22
    bl s_copy_n
    strb wzr, [x0]
    ldr x0, [sp, #64]
    stp x0, x24, [x23]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// Component 1: YAML 1.2 (serde_norway 0.9.42 subset) parser
// ============================================================================

// y_parse_u128_rad(x0 = digits, x1 = len, w2 = rad [2,8,10,16]):
// Parses unsigned integer up to 2^128-1.
// Returns x0 = 0 ok (x1 = lo, x2 = hi), x0 = 1 overflow (>2^128-1), x0 = -1 invalid digit / empty.
y_parse_u128_rad:
    cbz x1, 9f
    mov x3, #0                      // lo
    mov x4, #0                      // hi
    mov x5, #0                      // overflow flag
    mov w6, w2                      // rad
1:  cbz x1, 8f
    ldrb w7, [x0], #1
    sub x1, x1, #1
    // digit value into w8
    sub w8, w7, #'0'
    cmp w8, #9
    b.ls 11f
    orr w8, w7, #0x20
    sub w8, w8, #'a'
    cmp w8, #5
    b.hi 9f
    add w8, w8, #10
11: cmp w8, w6
    b.hs 9f
    cbnz x5, 1b                     // already overflowed; still validate remaining digits!
    // Multiply (x4:x3) by rad (2, 8, 10, 16)
    cmp w6, #10
    b.eq 2f
    // Power of 2: shift count k = 1 (rad=2), 3 (rad=8), 4 (rad=16)
    mov w9, #1
    cmp w6, #8
    csel w9, w9, w9, ne
    b.ne 12f
    mov w9, #3
    b 13f
12: cmp w6, #16
    b.ne 13f
    mov w9, #4
13: // Check top k bits of hi
    mov w10, #64
    sub w10, w10, w9
    lsr x11, x4, x10
    cbnz x11, 7f
    lsl x4, x4, x9
    lsr x11, x3, x10
    orr x4, x4, x11
    lsl x3, x3, x9
    b 3f
2:  // Multiply (x4:x3) by 10: t = (x4:x3)*2, u = t*4, sum = u + t
    lsr x11, x4, #61                // if top 3 bits of hi != 0, *8 overflows!
    cbnz x11, 7f
    // t = (hi:lo) << 1
    lsl x9, x4, #1
    lsr x11, x3, #63
    orr x9, x9, x11                 // t_hi
    lsl x10, x3, #1                 // t_lo
    // u = (hi:lo) << 3
    lsl x12, x4, #3
    lsr x11, x3, #61
    orr x12, x12, x11               // u_hi
    lsl x13, x3, #3                 // u_lo
    // sum_lo = u_lo + t_lo
    add x3, x13, x10
    cmp x3, x13
    cset x14, lo                    // carry
    // sum_hi = u_hi + t_hi + carry
    add x15, x12, x9
    cmp x15, x12
    b.lo 7f
    add x4, x15, x14
    cmp x4, x15
    b.lo 7f
3:  // Add digit x8 to (x4:x3)
    uxtw x8, w8
    add x9, x3, x8
    cmp x9, x3
    cset x14, lo
    mov x3, x9
    add x10, x4, x14
    cmp x10, x4
    b.lo 7f
    mov x4, x10
    b 1b
7:  mov x5, #1
    b 1b
8:  mov x0, x5
    mov x1, x3
    mov x2, x4
    ret
9:  mov x0, #-1
    ret

// int64_t yaml_is_int128_rejected(const uint8_t *p, uint64_t n):
// 1 if 65..128-bit integer literal rejected by serde_norway 0.9.42 (S13.1.2 / S41.1), else 0.
FN(yaml_is_int128_rejected)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, #0                     // is_neg = 0
    cbz x20, 8f
    ldrb w2, [x19]
    cmp w2, #'-'
    b.ne 1f
    mov x21, #1
    add x19, x19, #1
    sub x20, x20, #1
    b 2f
1:  cmp w2, #'+'
    b.ne 2f
    add x19, x19, #1
    sub x20, x20, #1
2:  cbz x20, 8f
    // Check 0x / 0o / 0b
    cmp x20, #2
    b.ls 3f
    ldrb w2, [x19]
    cmp w2, #'0'
    b.ne 3f
    ldrb w3, [x19, #1]
    mov w4, #16
    cmp w3, #'x'
    b.eq 21f
    mov w4, #8
    cmp w3, #'o'
    b.eq 21f
    mov w4, #2
    cmp w3, #'b'
    b.ne 3f
21: add x0, x19, #2
    sub x1, x20, #2
    mov w2, w4
    bl y_parse_u128_rad
    b 4f
3:  // Decimal: reject multi-digit leading zero ("00...")
    cmp x20, #1
    b.ls 31f
    ldrb w2, [x19]
    cmp w2, #'0'
    b.eq 8f
31: mov x0, x19
    mov x1, x20
    mov w2, #10
    bl y_parse_u128_rad
4:  cbnz x0, 8f                     // -1 invalid or 1 (>2^128-1) -> NOT rejected
    // Valid u128 in (x2:x1)
    cbnz x21, 5f
    // Unsigned: rejected iff hi != 0 (> MAX_U64)
    cmp x2, #0
    cset x0, ne
    b 9f
5:  // Negative: rejected iff MAX_I64_NEG (2^63) < n <= MAX_I128_NEG (2^127)
    mov x3, #(1 << 63)
    cbnz x2, 51f
    cmp x1, x3
    cset x0, hi
    b 9f
51: cmp x2, x3
    b.lo 6f
    b.hi 8f
    // hi == 2^63: rejected iff lo == 0
    cmp x1, #0
    cset x0, eq
    b 9f
6:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(yaml_is_int128_rejected)

// int64_t yaml_is_usable_prefix(const uint8_t *p, uint64_t n):
// Exact S13.1.1 rule (setup.rt::is_usable_prefix): returns 1 if an ASCII alnum appears before 64 sign chars in "_-.:#".
FN(yaml_is_usable_prefix)
    mov x2, #0                      // signs count
1:  cbz x1, 8f
    ldrb w3, [x0], #1
    sub x1, x1, #1
    sub w4, w3, #'0'
    cmp w4, #9
    b.ls 7f
    orr w4, w3, #0x20
    sub w4, w4, #'a'
    cmp w4, #25
    b.ls 7f
    cmp w3, #'_'
    b.eq 2f
    cmp w3, #'-'
    b.eq 2f
    cmp w3, #'.'
    b.eq 2f
    cmp w3, #':'
    b.eq 2f
    cmp w3, #'#'
    b.ne 1b
2:  add x2, x2, #1
    cmp x2, #64
    b.eq 8f
    b 1b
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret
END(yaml_is_usable_prefix)

// y_scalar_bytes(x0 = const YAML_NODE *, x1 = STR *out): 1 if Bool/Scalar, 0 otherwise
y_scalar_bytes:
    ldr x2, [x0, #YN_KIND]
    cmp x2, #YAML_BOOL
    b.ne 1f
    ldr x3, [x0, #YN_DATA]
    cbz x3, 11f
    ADDR x2, y_lit_true
    mov x3, #4
    stp x2, x3, [x1]
    mov x0, #1
    ret
11: ADDR x2, y_lit_false
    mov x3, #5
    stp x2, x3, [x1]
    mov x0, #1
    ret
1:  cmp x2, #YAML_SCALAR
    b.ne 2f
    ldp x2, x3, [x0, #YN_DATA]
    stp x2, x3, [x1]
    mov x0, #1
    ret
2:  mov x0, #0
    ret

// y_flatten_rec(x0 = const YAML_NODE *, x1 = pfx_p, x2 = pfx_n, x3 = YVEC *out_kvs)
y_flatten_rec:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // node
    mov x20, x1                     // pfx_p
    mov x21, x2                     // pfx_n
    mov x22, x3                     // out_kvs YVEC*
    ldr x4, [x19, #YN_KIND]
    cmp x4, #YAML_MAP
    b.eq 1f
    cmp x4, #YAML_SEQ
    b.eq 3f
    // Scalar/Bool/Null
    mov x0, x19
    add x1, sp, #80
    bl y_scalar_bytes
    cbz x0, 9f
    mov x0, x22
    mov x1, #YKV_SIZE
    bl y_vec_push
    stp x20, x21, [x0, #YKV_KEY_P]
    ldp x2, x3, [sp, #80]
    stp x2, x3, [x0, #YKV_VAL_P]
    b 9f

1:  // YAML_MAP
    ldp x23, x24, [x19, #YN_DATA]   // entries*, count
    mov x25, #0
2:  cmp x25, x24
    b.hs 9f
    add x26, x23, x25, lsl #6       // entry* (YE_SIZE = 64)
    ldr x4, [x26, #YE_IS_STR]
    cbz x4, 29f                     // skip non-str keys (matching serde_yml key.as_str())
    ldp x4, x5, [x26, #YE_KEY_P]
    cbnz x21, 21f
    // Empty prefix: next = key
    add x0, x26, #YE_VAL
    mov x1, x4
    mov x2, x5
    mov x3, x22
    bl y_flatten_rec
    b 29f
21: // Non-empty prefix: next = prefix + "." + key
    add x0, x21, x5
    add x0, x0, #2
    bl SYM(arena_alloc)
    str x0, [sp, #80]
    mov x1, x20
    mov x2, x21
    bl s_copy_n
    mov w3, #'.'
    strb w3, [x0], #1
    ldp x1, x2, [x26, #YE_KEY_P]
    bl s_copy_n
    strb wzr, [x0]
    ldr x1, [sp, #80]
    sub x2, x0, x1
    add x0, x26, #YE_VAL
    mov x3, x22
    bl y_flatten_rec
29: add x25, x25, #1
    b 2b

3:  // YAML_SEQ: join scalar/bool items with ','
    add x23, sp, #96                // joined byte YVEC (32B)
    stp xzr, xzr, [x23]
    str xzr, [x23, #16]
    ldp x24, x25, [x19, #YN_DATA]   // nodes*, count
    mov x26, #0                     // first=0 -> not yet emitted
    mov x4, #0                      // i
    str x4, [sp, #128]
4:  ldr x4, [sp, #128]
    cmp x4, x25
    b.hs 5f
    add x0, x24, x4, lsl #5         // YN_SIZE = 32
    add x1, sp, #80
    bl y_scalar_bytes
    cbz x0, 41f
    cbz x26, 40f
    mov x0, x23
    mov w1, #','
    bl y_buf_push_b
40: mov x26, #1
    mov x0, x23
    ldp x1, x2, [sp, #80]
    bl y_buf_push
41: ldr x4, [sp, #128]
    add x4, x4, #1
    str x4, [sp, #128]
    b 4b
5:  mov x0, x22
    mov x1, #YKV_SIZE
    bl y_vec_push
    stp x20, x21, [x0, #YKV_KEY_P]
    ldp x2, x3, [x23, #YV_PTR]
    cbnz x2, 51f
    ADDR x2, str_empty_lit
51: stp x2, x3, [x0, #YKV_VAL_P]

9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// uint64_t yaml_flatten(const YAML_NODE *doc, YAML_KV **out):
// Flattens Map/Scalar/Bool into dot-joined keys (as br's flatten_yaml); returns count.
FN(yaml_flatten)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1                     // out
    add x20, sp, #32                // YVEC (32B)
    stp xzr, xzr, [x20]
    str xzr, [x20, #16]
    ADDR x1, str_empty_lit
    mov x2, #0
    mov x3, x20
    bl y_flatten_rec
    ldp x1, x0, [x20, #YV_PTR]      // ptr, count
    str x1, [x19]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(yaml_flatten)

// y_untag(x0 = const YAML_NODE *) -> what stands behind its tag
y_untag:
1:  ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_TAGGED
    b.ne 2f
    ldr x0, [x0, #YN_DATA]
    b 1b
2:  ret

// y_doc_inherited_enabled(x0 = const YAML_NODE *doc): 1 if root.inherited_context.enabled == Bool(true), else 0
y_doc_inherited_enabled:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    bl y_untag
    ldr x1, [x0, #YN_KIND]
    cmp x1, #YAML_MAP
    b.ne 8f
    ldp x19, x20, [x0, #YN_DATA]
1:  cbz x20, 8f
    ldr x1, [x19, #YE_IS_STR]
    cbz x1, 11f
    ldp x0, x1, [x19, #YE_KEY_P]
    ADDR x2, ckey_inherited_context
    bl s_memeq_c
    cbnz x0, 2f
11: add x19, x19, #YE_SIZE
    sub x20, x20, #1
    b 1b
2:  add x0, x19, #YE_VAL
    bl y_untag
    ldr x1, [x0, #YN_KIND]
    cmp x1, #YAML_MAP
    b.ne 8f
    ldp x19, x20, [x0, #YN_DATA]
3:  cbz x20, 8f
    ldr x1, [x19, #YE_IS_STR]
    cbz x1, 31f
    ldp x0, x1, [x19, #YE_KEY_P]
    ADDR x2, ckey_enabled
    bl s_memeq_c
    cbnz x0, 4f
31: add x19, x19, #YE_SIZE
    sub x20, x20, #1
    b 3b
4:  ldr x1, [x19, #(YE_VAL + YN_KIND)]
    cmp x1, #YAML_BOOL
    b.ne 8f
    ldr x0, [x19, #(YE_VAL + YN_DATA)]
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// Component 2: Full JSON metadata.json parser
// ============================================================================

// s_jws(x0 = cur, x1 = end): skip JSON whitespace (' ', '\t', '\n', '\r') -> x0
s_jws:
1:  cmp x0, x1
    b.hs 2f
    ldrb w2, [x0]
    cmp w2, #' '
    b.eq 11f
    cmp w2, #'\t'
    b.eq 11f
    cmp w2, #'\n'
    b.eq 11f
    cmp w2, #'\r'
    b.ne 2f
11: add x0, x0, #1
    b 1b
2:  ret

// s_jstr_scan(x0 = cur, x1 = end, x2 = STR *out_raw_inside):
// Scans JSON string starting at '"', validates escapes minimally & unescapes via json_unescape.
// Returns x0 = new cur past closing '"', or 0 on error. *out_raw_inside receives unescaped STR.
s_jstr_read:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // cur
    mov x20, x1                     // end
    mov x21, x2                     // out STR*
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #'"'
    b.ne 9f
    add x19, x19, #1
    mov x22, x19                    // inside start
    mov w4, #0                      // has_escape
1:  cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #'"'
    b.eq 2f
    cmp w3, #0x20
    b.lo 9f                         // unescaped control char invalid in JSON
    cmp w3, #'\\'
    b.ne 11f
    mov w4, #1
    add x19, x19, #2
    cmp x19, x20
    b.hi 9f
    b 1b
11: add x19, x19, #1
    b 1b
2:  sub x1, x19, x22                // inside len
    add x19, x19, #1                // past closing '"'
    cbnz w4, 3f
    stp x22, x1, [x21]
    mov x0, x19
    b 10f
3:  mov x0, x22
    mov x2, x21
    bl SYM(json_unescape)
    cbnz x0, 9f
    mov x0, x19
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// s_jval_skip(x0 = cur, x1 = end, x2 = depth): validates and skips any JSON value.
// Returns x0 = new cur, or 0 on error.
s_jval_skip:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    cmp x2, #MAX_JSON_DEPTH
    b.hi 9f
    mov x21, x2                     // depth
    mov x20, x1                     // end
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #'"'
    b.ne 1f
    mov x0, x19
    mov x1, x20
    add x2, sp, #48
    bl s_jstr_read
    b 10f
1:  cmp w3, #'{'
    b.ne 2f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #'}'
    b.ne 11f
    add x0, x19, #1
    b 10f
11: mov x0, x19
    mov x1, x20
    add x2, sp, #48
    bl s_jstr_read
    cbz x0, 9f
    mov x1, x20
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #':'
    b.ne 9f
    add x0, x19, #1
    mov x1, x20
    add x2, x21, #1
    bl s_jval_skip
    cbz x0, 9f
    mov x1, x20
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #','
    b.ne 12f
    add x0, x19, #1
    mov x1, x20
    bl s_jws
    mov x19, x0
    b 11b
12: cmp w3, #'}'
    b.ne 9f
    add x0, x19, #1
    b 10f

2:  cmp w3, #'['
    b.ne 3f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #']'
    b.ne 21f
    add x0, x19, #1
    b 10f
21: mov x0, x19
    mov x1, x20
    add x2, x21, #1
    bl s_jval_skip
    cbz x0, 9f
    mov x1, x20
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #','
    b.ne 22f
    add x0, x19, #1
    mov x1, x20
    bl s_jws
    mov x19, x0
    b 21b
22: cmp w3, #']'
    b.ne 9f
    add x0, x19, #1
    b 10f

3:  // true / false / null
    sub x4, x20, x19
    cmp w3, #'t'
    b.ne 31f
    cmp x4, #4
    b.lo 9f
    mov x0, x19
    mov x1, #4
    ADDR x2, y_lit_true
    bl s_memeq_c
    cbz x0, 9f
    add x0, x19, #4
    b 10f
31: cmp w3, #'f'
    b.ne 32f
    cmp x4, #5
    b.lo 9f
    mov x0, x19
    mov x1, #5
    ADDR x2, y_lit_false
    bl s_memeq_c
    cbz x0, 9f
    add x0, x19, #5
    b 10f
32: cmp w3, #'n'
    b.ne 4f
    cmp x4, #4
    b.lo 9f
    mov x0, x19
    mov x1, #4
    ADDR x2, lit_null
    bl s_memeq_c
    cbz x0, 9f
    add x0, x19, #4
    b 10f

4:  // JSON number: -?(0|[1-9][0-9]*)(.[0-9]+)?([eE][+-]?[0-9]+)?
    cmp w3, #'-'
    b.ne 41f
    add x19, x19, #1
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
41: cmp w3, #'0'
    b.ne 42f
    add x19, x19, #1
    b 43f
42: sub w4, w3, #'1'
    cmp w4, #8
    b.hi 9f
    add x19, x19, #1
421: cmp x19, x20
    b.hs 43f
    ldrb w3, [x19]
    sub w4, w3, #'0'
    cmp w4, #9
    b.hi 43f
    add x19, x19, #1
    b 421b
43: cmp x19, x20
    b.hs 45f
    ldrb w3, [x19]
    cmp w3, #'.'
    b.ne 44f
    add x19, x19, #1
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    sub w4, w3, #'0'
    cmp w4, #9
    b.hi 9f
    add x19, x19, #1
431: cmp x19, x20
    b.hs 44f
    ldrb w3, [x19]
    sub w4, w3, #'0'
    cmp w4, #9
    b.hi 44f
    add x19, x19, #1
    b 431b
44: cmp x19, x20
    b.hs 45f
    ldrb w3, [x19]
    orr w4, w3, #0x20
    cmp w4, #'e'
    b.ne 45f
    add x19, x19, #1
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #'+'
    b.eq 441f
    cmp w3, #'-'
    b.ne 442f
441: add x19, x19, #1
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
442: sub w4, w3, #'0'
    cmp w4, #9
    b.hi 9f
    add x19, x19, #1
443: cmp x19, x20
    b.hs 45f
    ldrb w3, [x19]
    sub w4, w3, #'0'
    cmp w4, #9
    b.hi 45f
    add x19, x19, #1
    b 443b
45: mov x0, x19
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// s_take_metadata(x0 = p, x1 = n): s_parse_metadata, and what serde takes besides that: a list with the fields in their order. 0, or NOT_MINE
//   x19 p  x20 n
s_take_metadata:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR  [sp, #48] = TYM_SIZE bytes
    mov x19, x0
    mov x20, x1
    bl s_parse_metadata
    cbz x0, 9f
    mov x0, x19
    mov x1, x20
    bl SYM(k_utf8)
    cbz x0, 8f
    mov x0, x19
    mov x1, x20
    mov x2, #TYPED_METADATA
    add x3, sp, #48
    add x4, sp, #32
    bl SYM(typed_json)
    cbnz x0, 8f
    ADDR x19, SYM(g_setup_cfg)
    ldp x0, x1, [sp, #(48 + TYM_DATABASE)]
    bl s_trim_ascii_ws
    cbz x1, 1f                      // blank, or not there: beads.db
    ldp x0, x1, [sp, #(48 + TYM_DATABASE)]
    bl s_dup_z
    stp x0, x1, [x19, #SC_META_DB_P]
1:  ldp x0, x1, [sp, #(48 + TYM_JSONL)]
    bl s_trim_ascii_ws
    cbz x1, 2f
    ldp x0, x1, [sp, #(48 + TYM_JSONL)]
    bl s_dup_z
    stp x0, x1, [x19, #SC_META_JSONL_P]
2:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// s_parse_metadata(x0 = ptr, x1 = len):
// Parses metadata.json into g_setup_cfg (SC_META_DB, SC_META_JSONL, SC_HAS_RETENTION, SC_RETENTION_DAYS).
// Returns 0 ok, NOT_MINE on malformed JSON / invalid types / duplicate known keys.
s_parse_metadata:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // cur
    add x20, x0, x1                 // end
    bl SYM(k_utf8)
    cbz x0, .pm_fail
    mov x21, #0                     // seen mask (bit0=database, bit1=jsonl_export, bit2=backend, bit3=retention)
    ADDR x26, SYM(g_setup_cfg)

    mov x0, x19
    mov x1, x20
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs .pm_fail
    ldrb w0, [x19]
    cmp w0, #'{'
    b.ne .pm_fail
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs .pm_fail
    ldrb w0, [x19]
    cmp w0, #'}'
    b.eq .pm_end_obj

.pm_pair:
    mov x0, x19
    mov x1, x20
    add x2, sp, #80                 // key STR
    bl s_jstr_read
    cbz x0, .pm_fail
    mov x19, x0
    ldp x22, x23, [sp, #80]         // key_p, key_n

    mov x0, x19
    mov x1, x20
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs .pm_fail
    ldrb w0, [x19]
    cmp w0, #':'
    b.ne .pm_fail
    add x0, x19, #1
    mov x1, x20
    bl s_jws
    mov x19, x0

    // Match "database"
    mov x0, x22
    mov x1, x23
    ADDR x2, mkey_database
    bl s_memeq_c
    cbz x0, .pm_k_jsonl
    tbnz x21, #0, .pm_fail
    orr x21, x21, #1
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl s_jstr_read
    cbz x0, .pm_fail
    mov x19, x0
    ldp x0, x1, [sp, #96]
    bl s_trim_ascii_ws
    cbz x1, .pm_after_val           // blank -> default beads.db
    ldp x0, x1, [sp, #96]
    bl s_dup_z
    stp x0, x1, [x26, #SC_META_DB_P]
    b .pm_after_val

.pm_k_jsonl:
    mov x0, x22
    mov x1, x23
    ADDR x2, mkey_jsonl
    bl s_memeq_c
    cbz x0, .pm_k_backend
    tbnz x21, #1, .pm_fail
    orr x21, x21, #2
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl s_jstr_read
    cbz x0, .pm_fail
    mov x19, x0
    ldp x0, x1, [sp, #96]
    bl s_trim_ascii_ws
    cbz x1, .pm_after_val           // blank -> None
    ldp x0, x1, [sp, #96]           // NOTE: preserve exact unescaped string (e.g. " issues.jsonl")!
    bl s_dup_z
    stp x0, x1, [x26, #SC_META_JSONL_P]
    b .pm_after_val

.pm_k_backend:
    mov x0, x22
    mov x1, x23
    ADDR x2, mkey_backend
    bl s_memeq_c
    cbz x0, .pm_k_ret
    tbnz x21, #2, .pm_fail
    orr x21, x21, #4
    // Accept null or string
    sub x3, x20, x19
    cmp x3, #4
    b.lo 1f
    mov x0, x19
    mov x1, #4
    ADDR x2, lit_null
    bl s_memeq_c
    cbz x0, 1f
    add x19, x19, #4
    b .pm_after_val
1:  mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl s_jstr_read
    cbz x0, .pm_fail
    mov x19, x0
    b .pm_after_val

.pm_k_ret:
    mov x0, x22
    mov x1, x23
    ADDR x2, mkey_retention
    bl s_memeq_c
    cbz x0, .pm_k_other
    tbnz x21, #3, .pm_fail
    orr x21, x21, #8
    // Accept null or 1..19 ASCII digits (non-negative integer)
    sub x3, x20, x19
    cmp x3, #4
    b.lo 2f
    mov x0, x19
    mov x1, #4
    ADDR x2, lit_null
    bl s_memeq_c
    cbz x0, 2f
    add x19, x19, #4
    b .pm_after_val
2:  mov x24, x19                    // start of digits
    mov x25, #0                     // acc
    mov x3, #0                      // count
21: cmp x19, x20
    b.hs 22f
    ldrb w4, [x19]
    sub w5, w4, #'0'
    cmp w5, #9
    b.hi 22f
    add x3, x3, #1
    cmp x3, #19
    b.hi .pm_fail
    mov x6, #10
    mul x25, x25, x6
    uxtw x5, w5
    add x25, x25, x5
    add x19, x19, #1
    b 21b
22: cbz x3, .pm_fail
    // Reject leading zero like 01? JSON rejects 01; also reject '.' / 'e' / 'E' after digits
    cmp x3, #1
    b.ls 23f
    ldrb w4, [x24]
    cmp w4, #'0'
    b.eq .pm_fail
23: cmp x19, x20
    b.hs 24f
    ldrb w4, [x19]
    cmp w4, #'.'
    b.eq .pm_fail
    orr w4, w4, #0x20
    cmp w4, #'e'
    b.eq .pm_fail
24: cbz x25, .pm_after_val
    mov w0, #1
    strb w0, [x26, #SC_HAS_RETENTION]
    str x25, [x26, #SC_RETENTION_DAYS]
    b .pm_after_val

.pm_k_other:
    // Unknown key in metadata.json: skip any valid JSON value!
    mov x0, x19
    mov x1, x20
    mov x2, #0
    bl s_jval_skip
    cbz x0, .pm_fail
    mov x19, x0

.pm_after_val:
    mov x0, x19
    mov x1, x20
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs .pm_fail
    ldrb w0, [x19]
    cmp w0, #','
    b.eq 3f
    cmp w0, #'}'
    b.eq .pm_end_obj
    b .pm_fail
3:  add x0, x19, #1
    mov x1, x20
    bl s_jws
    mov x19, x0
    b .pm_pair

.pm_end_obj:
    add x0, x19, #1
    mov x1, x20
    bl s_jws
    cmp x0, x20
    b.ne .pm_fail
    mov x0, #0
    b .pm_ret
.pm_fail:
    mov x0, #NOT_MINE
.pm_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// ============================================================================
// Component 3: 4-Layer Configuration Loader
// ============================================================================

// s_key_norm_buf(x0 = key_p, x1 = key_n, w2 = from_ch, w3 = to_ch, x4 = STR *out): trimmed, in lower case and with to_ch for from_ch, a new text. -> 1
s_key_norm_buf:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x4
    mov w20, w2
    mov w21, w3
    stp x0, x1, [sp, #48]
    add x0, sp, #48
    bl SYM(text_trim)
    add x0, sp, #48
    mov x1, x19
    bl SYM(text_lower)
    ldp x9, x10, [x19]
1:  cbz x10, 2f
    sub x10, x10, #1
    ldrb w11, [x9, x10]
    cmp w11, w20
    b.ne 1b
    strb w21, [x9, x10]
    b 1b
2:  mov x0, #1
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// s_is_startup_key(x0 = norm_p, x1 = norm_n): 1 if startup key (setup.rt::is_startup_key), else 0
s_is_startup_key:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    // Check prefixes
    ADDR x21, startup_prefixes
1:  ldr x2, [x21], #8
    cbz x2, 2f
    mov x0, x19
    mov x1, x20
    bl s_starts_n
    cbnz x0, 8f
    b 1b
2:  // Check exact names
    ADDR x21, startup_exact
3:  ldr x2, [x21], #8
    cbz x2, 7f
    mov x0, x19
    mov x1, x20
    bl s_memeq_c
    cbnz x0, 8f
    b 3b
7:  mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_cfg_put_vec(x0 = YVEC *vec, x1 = canon_p, x2 = canon_n, x3 = val_p, x4 = val_n):
// Replaces existing entry with key == canon, else appends new YAML_KV.
s_cfg_put_vec:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // vec
    mov x20, x1                     // key_p
    mov x21, x2                     // key_n
    mov x22, x3                     // val_p
    mov x23, x4                     // val_n
    ldp x24, x5, [x19, #YV_PTR]     // entries*, count
    str x5, [sp, #64]
1:  ldr x5, [sp, #64]
    cbz x5, 2f
    sub x5, x5, #1
    str x5, [sp, #64]
    ldp x0, x1, [x24, #YKV_KEY_P]
    mov x2, x20
    mov x3, x21
    bl s_memeq
    cbnz x0, 3f
    add x24, x24, #YKV_SIZE
    b 1b
3:  stp x22, x23, [x24, #YKV_VAL_P]
    b 9f
2:  mov x0, x19
    mov x1, #YKV_SIZE
    bl y_vec_push
    stp x20, x21, [x0, #YKV_KEY_P]
    stp x22, x23, [x0, #YKV_VAL_P]
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// s_cfg_insert(x0 = key_p, x1 = key_n, x2 = val_p, x3 = val_n):
// Inserts into g_setup_cfg startup or runtime map per is_startup_key(normal(key)).
s_cfg_insert:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // key_p
    mov x20, x1                     // key_n
    mov x21, x2                     // val_p
    mov x22, x3                     // val_n
    // norm: '_' -> '-'
    mov w2, #'_'
    mov w3, #'-'
    add x4, sp, #48                 // norm STR
    bl s_key_norm_buf
    cbz x0, 9f
    // canon: '-' -> '_'
    mov x0, x19
    mov x1, x20
    mov w2, #'-'
    mov w3, #'_'
    add x4, sp, #64                 // canon STR
    bl s_key_norm_buf
    cbz x0, 9f
    // db: a blank one doesn't hide the one of a file that counts less, so the last one that isn't blank is kept here
    ldp x0, x1, [sp, #64]
    ADDR x2, ck_db
    bl s_memeq_c
    cbz x0, 2f
    mov x0, x21
    mov x1, x22
    bl s_trim_uni_impl
    cbz x1, 2f
    bl s_dup_z
    ADDR x5, SYM(g_setup_cfg)
    stp x0, x1, [x5, #SC_DB_OV_P]
2:  ldp x0, x1, [sp, #64]           // the name of another project stays as it is written
    ADDR x2, sp_ext_key
    bl s_starts_n
    cbz x0, 4f
    stp x19, x20, [sp, #80]
    add x0, sp, #80
    bl SYM(text_trim)
    ldr x0, [sp, #88]
    bl SYM(arena_alloc)
    ldp x1, x2, [sp, #80]
    ldr x3, [sp, #64]
    mov x4, #0
3:  add x5, x1, x4
    cmp x4, #18
    csel x5, x3, x5, lo             // the first eighteen are small letters
    csel x6, x4, xzr, lo
    ldrb w7, [x5, x6]
    strb w7, [x0, x4]
    add x4, x4, #1
    cmp x4, x2
    b.lo 3b
    stp x0, x2, [sp, #64]
4:  ldp x0, x1, [sp, #48]
    bl s_is_startup_key
    ADDR x5, SYM(g_setup_cfg)
    cbnz x0, 1f
    add x5, x5, #SC_RUN_P
1:  mov x0, x5
    ldp x1, x2, [sp, #64]
    mov x3, x21
    mov x4, x22
    bl s_cfg_put_vec
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// s_cfg_find_vec(x0 = YVEC *vec, x1 = canon_cstr, x2 = STR *out): 1 if found, 0 else
s_cfg_find_vec:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0, #YV_PTR]     // entries*, count
    mov x21, x1                     // canon C str
    mov x22, x2                     // out STR*
1:  cbz x20, 8f
    ldp x0, x1, [x19, #YKV_KEY_P]
    mov x2, x21
    bl s_memeq_c
    cbnz x0, 7f
    add x19, x19, #YKV_SIZE
    sub x20, x20, #1
    b 1b
7:  ldp x0, x1, [x19, #YKV_VAL_P]
    stp x0, x1, [x22]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// s_parse_bool_str(x0 = p, x1 = n): returns 1 (true), 0 (false), or -1 (invalid)
s_parse_bool_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    bl s_trim_uni_impl
    mov x19, x0
    mov x20, x1
    cbz x20, 9f
    cmp x20, #5
    b.hi 9f
    // Pack lowercased ASCII bytes into x3
    mov x3, #0
    mov x4, #0
1:  cmp x4, x20
    b.hs 2f
    ldrb w5, [x19, x4]
    tbnz w5, #7, 9f
    cmp w5, #'A'
    b.lo 11f
    cmp w5, #'Z'
    b.hi 11f
    add w5, w5, #32
11: lsl x6, x4, #3
    lsl x5, x5, x6
    orr x3, x3, x5
    add x4, x4, #1
    b 1b
2:  cmp x20, #1
    b.ne 3f
    cmp w3, #'1'
    b.eq 7f
    cmp w3, #'y'
    b.eq 7f
    cmp w3, #'0'
    b.eq 6f
    cmp w3, #'n'
    b.eq 6f
    b 9f
3:  cmp x20, #2
    b.ne 4f
    mov w4, #0x6E6F                 // "on"
    cmp w3, w4
    b.eq 7f
    mov w4, #0x6F6E                 // "no"
    cmp w3, w4
    b.eq 6f
    b 9f
4:  cmp x20, #3
    b.ne 5f
    movz w4, #0x6579                // "yes"
    movk w4, #0x73, lsl #16
    cmp w3, w4
    b.eq 7f
    movz w4, #0x666F                // "off"
    movk w4, #0x66, lsl #16
    cmp w3, w4
    b.eq 6f
    b 9f
5:  cmp x20, #4
    b.ne 51f
    movz w4, #0x7274                // "true"
    movk w4, #0x6575, lsl #16
    cmp w3, w4
    b.eq 7f
    b 9f
51: // len == 5: "false"
    movz x4, #0x6166
    movk x4, #0x736C, lsl #16
    movk x4, #0x65, lsl #32
    cmp x3, x4
    b.eq 6f
9:  mov x0, #-1
    b 10f
6:  mov x0, #0
    b 10f
7:  mov x0, #1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_is_inherited_env_enabled(x0 = p, x1 = n): 1 if trimmed lower is non-empty and not 0/false/no
s_is_inherited_env_enabled:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    bl s_trim_uni_impl
    mov x19, x0
    mov x20, x1
    cbz x20, 8f
    cmp x20, #1
    b.ne 1f
    ldrb w2, [x19]
    cmp w2, #'0'
    b.eq 8f
    b 7f
1:  cmp x20, #2
    b.ne 2f
    ldrb w2, [x19, #0]
    ldrb w3, [x19, #1]
    orr w2, w2, #0x20
    orr w3, w3, #0x20
    cmp w2, #'n'
    b.ne 7f
    cmp w3, #'o'
    b.eq 8f
    b 7f
2:  cmp x20, #5
    b.ne 7f
    // check case-insensitive "false"
    mov x0, x19
    mov x1, #5
    bl s_parse_bool_str
    cbz x0, 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_is_fast_open_disabled(x0 = p, x1 = n): 1 if trimmed lower is "1"/"true"/"yes"/"on", else 0 (NOT "y")
s_is_fast_open_disabled:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    bl s_trim_uni_impl
    mov x19, x0
    mov x20, x1
    cmp x20, #1
    b.ne 1f
    ldrb w2, [x19]
    cmp w2, #'1'
    cset x0, eq
    b 9f
1:  mov x0, x19
    mov x1, x20
    bl s_parse_bool_str
    cmp x0, #1
    cset x0, eq
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_parse_u64_trimmed(x0 = p, x1 = n, x2 = u64 *out): 1 ok, 0 invalid
s_parse_u64_trimmed:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x2
    bl s_trim_uni_impl
    cbz x1, 8f
    mov w2, #10
    bl y_parse_u128_rad
    cbnz x0, 8f                     // invalid or >2^128-1
    cbnz x2, 8f                     // >u64::MAX
    str x1, [x19]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_dir_shut(x0 = what became of a file of the tracker's folder, x1 = its path; x20 the settings) -> x0, or 1, as for a file that isn't there, if the folder can't be
// searched: `br` asks whether these files exist before it reads them
s_dir_shut:
    cmn x0, #E_ACCES
    b.ne 9f
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    str x0, [sp, #16]
    mov x0, x1
    add x1, sp, #32
    bl SYM(sys_stat)
    ldr x9, [sp, #16]
    cmn x0, #E_ACCES
    b.ne 1f
    mov w10, #1
    strb w10, [x20, #SC_DIR_SHUT]
    mov x9, #1
1:  mov x0, x9
    ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
9:  ret

// s_load_yaml_layer(x0 = path, w1 = record_proj_inherited):
// Reads YAML file (follows symlinks), parses, flattens into g_setup_cfg.
// ENOENT / ENOTDIR -> returns 0 (empty layer). Malformed / unreadable -> NOT_MINE.
s_load_yaml_layer:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov w19, w1                     // record_proj_inherited
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    add x2, sp, #48                 // STR file (16B)
    bl s_map_reg
    tbnz x0, #63, 10f               // preserve -E_ACCES / -E_ISDIR / -1
    cbnz x0, 8f                     // 1 == ENOENT/ENOTDIR -> empty layer
    ldp x0, x1, [sp, #48]
    add x2, sp, #64                 // YAML_NODE doc (32B)
    bl SYM(yaml_parse)
    cbnz x0, 91f
    cbz w19, 1f
    add x0, sp, #64
    bl y_doc_inherited_enabled
    ADDR x1, SYM(g_setup_cfg)
    strb w0, [x1, #SC_PROJ_INHERITED]
1:  ldr x0, [sp, #(64 + YN_KIND)]
    cmp x0, #YAML_NULL
    b.eq 8f                         // a list or a single value stands under the empty key
    add x0, sp, #64
    add x1, sp, #96                 // YAML_KV* out
    bl SYM(yaml_flatten)
    mov x20, x0                     // count
    ldr x21, [sp, #96]              // kvs*
    mov x22, #0
2:  cmp x22, x20
    b.hs 8f
    add x4, x21, x22, lsl #5        // YKV_SIZE = 32
    ldp x0, x1, [x4, #YKV_KEY_P]
    ldp x2, x3, [x4, #YKV_VAL_P]
    bl s_cfg_insert
    add x22, x22, #1
    b 2b
8:  mov x0, #0
    b 10f
91: ADDR x9, SYM(g_setup_cfg)
    ldrb w9, [x9, #SC_EMIT_FAULT]
    cbz w9, 9f
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #48]
    cbz x1, 9f
    bl SYM(k_utf8)
    cbz x0, 93f
    ldp x0, x1, [sp, #48]
    add x2, sp, #96                 // STR msg
    bl SYM(yaml_diagnose_error)
    cbz x0, 9f
    ldp x0, x1, [sp, #96]
    bl SYM(error_yaml)
    b 94f
93: ADDR x0, s_not_utf8
    mov x1, #34
    bl SYM(error_io)
94: cmp x0, #0
    b.le 92f
    mov x1, x21
    bl SYM(fault_keep)
    b 9f
92: ADDR x9, SYM(g_ctx)
    str x21, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// s_load_env_layer(): inserts BD_* and 4 BEADS_* aliases into g_setup_cfg
s_load_env_layer:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    ADDR x0, SYM(g_ctx)
    ldr x19, [x0, #CTX_ENVP]
    cbz x19, 8f
1:  ldr x20, [x19], #8
    cbz x20, 4f
    mov x0, x20
    ADDR x1, env_bd
    bl s_starts
    cbz x0, 1b
    // Find '=' in x20 + 3
    add x21, x20, #3                // rest_p
    mov x22, #0                     // rest_n
11: ldrb w2, [x21, x22]
    cbz w2, 1b
    cmp w2, #'='
    b.eq 12f
    add x22, x22, #1
    b 11b
12: add x23, x21, x22
    add x23, x23, #1                // val_p
    mov x0, x23
    bl s_c_len
    mov x24, x0                     // val_n
    // Allocate 3 buffers of size rest_n + 1 (rest_lower, dotted, dashed)
    add x0, x22, #1
    lsl x1, x0, #1
    add x0, x0, x1                  // 3 * (rest_n + 1)
    bl SYM(arena_alloc)
    mov x25, x0                     // lower_p
    add x26, x25, x22
    add x26, x26, #1                // dotted_p
    add x3, x26, x22
    add x3, x3, #1                  // dashed_p
    str x3, [sp, #80]
    mov x4, #0
13: cmp x4, x22
    b.hs 14f
    ldrb w5, [x21, x4]
    cmp w5, #'A'
    b.lo 131f
    cmp w5, #'Z'
    b.hi 131f
    add w5, w5, #32
131: strb w5, [x25, x4]
    mov w6, #'.'
    cmp w5, #'_'
    csel w6, w6, w5, eq
    strb w6, [x26, x4]
    mov w6, #'-'
    cmp w5, #'_'
    csel w6, w6, w5, eq
    strb w6, [x3, x4]
    add x4, x4, #1
    b 13b
14: strb wzr, [x25, x22]
    strb wzr, [x26, x22]
    strb wzr, [x3, x22]
    // Insert lower, dotted, dashed
    mov x0, x25
    mov x1, x22
    mov x2, x23
    mov x3, x24
    bl s_cfg_insert
    mov x0, x26
    mov x1, x22
    mov x2, x23
    mov x3, x24
    bl s_cfg_insert
    ldr x0, [sp, #80]
    mov x1, x22
    mov x2, x23
    mov x3, x24
    bl s_cfg_insert
    b 1b

4:  // 4 BEADS_* mapped aliases
    ADDR x20, beads_env_aliases
5:  ldp x21, x22, [x20], #16        // env_name_eq, target_key
    cbz x21, 8f
    mov x0, x21
    bl SYM(env_find)
    cbz x0, 5b
    mov x23, x0
    bl s_c_len
    mov x24, x0
    mov x0, x22
    bl s_c_len
    mov x1, x0
    mov x0, x22
    mov x2, x23
    mov x3, x24
    bl s_cfg_insert
    b 5b

8:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// s_normalize_prefix(x0 = raw_p, x1 = raw_n, x2 = STR *out):
// Matches br-src normalize_prefix: trim, lowercase ASCII, strip trailing '-', fallback "br".
s_normalize_prefix:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x21, x2
    bl s_trim_uni_impl
    mov x19, x0
    mov x20, x1
1:  cbz x20, 2f
    sub x3, x20, #1
    ldrb w4, [x19, x3]
    cmp w4, #'-'
    b.ne 2f
    sub x20, x20, #1
    b 1b
2:  cbnz x20, 3f
    ADDR x0, str_default_pfx
    mov x1, #2
    stp x0, x1, [x21]
    b 9f
3:  add x0, x20, #1
    bl SYM(arena_alloc)
    mov x3, #0
4:  cmp x3, x20
    b.hs 5f
    ldrb w4, [x19, x3]
    cmp w4, #'A'
    b.lo 41f
    cmp w4, #'Z'
    b.hi 41f
    add w4, w4, #32
41: strb w4, [x0, x3]
    add x3, x3, #1
    b 4b
5:  strb wzr, [x0, x20]
    stp x0, x20, [x21]
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// Component 4: Path, Symlink, Redirect, Worktree, and --db Helpers
// ============================================================================

// s_is_beads_name(x0 = p, x1 = n): 1 if ".beads" or "_beads", else 0
s_is_beads_name:
    cmp x1, #6
    b.ne 9f
    ldrb w2, [x0, #0]
    cmp w2, #'.'
    b.eq 1f
    cmp w2, #'_'
    b.ne 9f
1:  ldrb w2, [x0, #1]
    cmp w2, #'b'
    b.ne 9f
    ldrb w2, [x0, #2]
    cmp w2, #'e'
    b.ne 9f
    ldrb w2, [x0, #3]
    cmp w2, #'a'
    b.ne 9f
    ldrb w2, [x0, #4]
    cmp w2, #'d'
    b.ne 9f
    ldrb w2, [x0, #5]
    cmp w2, #'s'
    cset x0, eq
    ret
9:  mov x0, #0
    ret

// s_trim_slashes(x0 = p, x1 = n): strips trailing '/' (preserving "/" if all slashes) -> x0 = p, x1 = n'
s_trim_slashes:
    mov x2, #0                      // pos
    mov x3, #0                      // seen_non_slash
    mov x4, #0                      // last_non_slash_end
1:  cmp x2, x1
    b.hs 2f
    ldrb w5, [x0, x2]
    add x2, x2, #1
    cmp w5, #'/'
    b.eq 1b
#ifdef OS_WIN
    cmp w5, #'\\'
    b.eq 1b
#endif
    mov x3, #1
    mov x4, x2
    b 1b
2:  cbnz x3, 3f
    cmp x1, #0
    cset x1, ne                     // all slashes -> 1, empty -> 0
    ret
3:
#ifdef OS_WIN
    // Keep trailing separator on drive root "X:\\" or "X:/"
    cmp x4, #2
    b.ne 4f
    cmp x1, #3
    b.lo 4f
    ldrb w5, [x0, #1]
    cmp w5, #':'
    b.ne 4f
    mov x4, #3
4:
#endif
    mov x1, x4
    ret

#ifdef OS_WIN
// s_win_name(x0 = p, x1 = n) -> 1 if Windows can have a file of that path, else 0. A colon behind the drive's would name a stream inside a file, and
// the locks beside a name with one of the other letters would be there before the system refuses it
s_win_name:
    mov x2, #0
    cmp x1, #2
    b.lo 1f
    ldrb w3, [x0, #1]
    cmp w3, #':'
    b.ne 1f
    cmp x1, #2
    b.eq 3f
    ldrb w3, [x0, #2]
    CMP_SEP w3
    b.ne 3f
    mov x2, #2
1:  cmp x2, x1
    b.hs 2f
    ldrb w3, [x0, x2]
    add x2, x2, #1
    cmp w3, #32
    b.lo 3f
    cmp w3, #':'
    b.eq 3f
    cmp w3, #'<'
    b.eq 3f
    cmp w3, #'>'
    b.eq 3f
    cmp w3, #34
    b.eq 3f
    cmp w3, #'|'
    b.eq 3f
    cmp w3, #'?'
    b.eq 3f
    cmp w3, #'*'
    b.ne 1b
3:  mov x0, #0
    ret
2:  mov x0, #1
    ret
#endif

// s_split_parent_file(x0 = p, x1 = n, x2 = STR *out_parent, x3 = STR *out_file):
// Matches beads_rattle/src/dbpath.rt::split_parent_file. Returns 1 ok, 0 if empty/./..
s_split_parent_file:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x2                     // out_parent
    mov x20, x3                     // out_file
    bl s_trim_slashes
    // Scan x0[0..x1)
    mov x2, #0                      // pos
    mov x3, #0                      // seen_non_slash
    mov x4, #0                      // last_non
    mov x5, #0                      // parent_end
    mov x6, #0                      // has_slash
    mov x7, #0                      // name_start
1:  cmp x2, x1
    b.hs 2f
    ldrb w8, [x0, x2]
    cmp w8, #'/'
    b.eq 105f
#ifdef OS_WIN
    cmp w8, #'\\'
    b.ne 11f
105:
#else
    b.ne 11f
105:
#endif
    cbz x3, 10f
    mov x5, x4
10: mov x6, #1
    add x7, x2, #1
    b 12f
11: mov x3, #1
    add x4, x2, #1
12: add x2, x2, #1
    b 1b
2:  add x8, x0, x7                  // file_p
    sub x9, x1, x7                  // file_n
    cbz x9, 9f
    cmp x9, #1
    b.ne 21f
    ldrb w10, [x8]
    cmp w10, #'.'
    b.eq 9f
    b 22f
21: cmp x9, #2
    b.ne 22f
    ldrb w10, [x8, #0]
    ldrb w11, [x8, #1]
    cmp w10, #'.'
    b.ne 22f
    cmp w11, #'.'
    b.eq 9f
22: // parent len
    mov x10, #0
    cbz x6, 23f
    mov x10, #1
    cbz x5, 23f
    mov x10, x5
#ifdef OS_WIN
    cmp x10, #2
    b.ne 23f
    ldrb w11, [x0, #1]
    cmp w11, #':'
    cinc x10, x10, eq
#endif
23: stp x0, x10, [x19]
    stp x8, x9, [x20]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_beads_dir_of(x0 = p, x1 = n, x2 = STR *out):
// Finds prefix ending at the LAST ".beads" or "_beads" component (dbpath.rt::beads_dir_of).
// Returns 1 if found (NUL-terminated copy in *out), 0 if none.
s_beads_dir_of:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out
    mov x22, #0                     // pos
    mov x23, #0                     // comp_start
    mov x24, #-1                    // found_end
1:  cmp x22, x20
    b.hs 2f
    ldrb w3, [x19, x22]
    cmp w3, #'/'
    b.eq 105f
#ifdef OS_WIN
    cmp w3, #'\\'
    b.ne 11f
105:
#else
    b.ne 11f
105:
#endif
    add x0, x19, x23
    sub x1, x22, x23
    bl s_is_beads_name
    cbz x0, 10f
    mov x24, x22
10: add x23, x22, #1
11: add x22, x22, #1
    b 1b
2:  add x0, x19, x23
    sub x1, x20, x23
    bl s_is_beads_name
    cbz x0, 3f
    mov x24, x20
3:  tbnz x24, #63, 8f
    mov x0, x19
    mov x1, x24
    bl s_dup_z
    stp x0, x1, [x21]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// uint64_t setup_dir_of_db(const char *path, STR *out): the tracker's folder that a database's path names (its last .beads or _beads). 1, or 0 if it names none
FN(setup_dir_of_db)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl s_c_len
    mov x1, x0
    mov x0, x19
    mov x2, x20
    bl s_beads_dir_of
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(setup_dir_of_db)

// s_path_join(x0 = base_p, x1 = base_n, x2 = rel_p, x3 = rel_n, x4 = STR *out):
// Joins base + "/" + rel (if rel starts with '/', copies rel; if base empty or ".", copies rel).
// Allocates NUL-terminated path in arena.
s_path_join:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // base_p
    mov x20, x1                     // base_n
    mov x21, x2                     // rel_p
    mov x22, x3                     // rel_n
    mov x23, x4                     // out
    cbz x22, 1f
    ldrb w5, [x21]
    CMP_ABS x21, w5
    b.eq 2f
#ifdef OS_WIN
    cmp w5, #'\\'
    b.eq 2f
    cmp x22, #2
    b.lo 1f
    ldrb w5, [x21, #1]
    cmp w5, #':'
    b.eq 2f
#endif
1:  cbz x20, 2f
    cmp x20, #1
    b.ne 3f
    ldrb w5, [x19]
    cmp w5, #'.'
    b.eq 2f
    CMP_SEP w5
    b.ne 3f
    // base == "/"
    add x0, x22, #2
    bl SYM(arena_alloc)
    mov x4, x0
    mov w5, #SEP
    strb w5, [x0], #1
    mov x1, x21
    mov x2, x22
    bl s_copy_n
    strb wzr, [x0]
    add x1, x22, #1
    stp x4, x1, [x23]
    b 9f
2:  mov x0, x21
    mov x1, x22
    bl s_dup_z
    stp x0, x1, [x23]
    b 9f
3:  // Trim trailing separator from base
    mov x0, x19
    mov x1, x20
    bl s_trim_slashes
    mov x20, x1
    add x0, x20, x22
    add x0, x0, #2
    bl SYM(arena_alloc)
    mov x4, x0
    mov x1, x19
    mov x2, x20
    bl s_copy_n
#ifdef OS_WIN
    // Do not double separator if trimmed base ends with '\\' or '/' (e.g. "C:\\")
    sub x5, x20, #1
    ldrb w5, [x19, x5]
    cmp w5, #'\\'
    b.eq 35f
    CMP_SEP w5
    b.eq 35f
    mov w5, #'\\'
    strb w5, [x0], #1
35:
#else
    mov w5, #SEP
    strb w5, [x0], #1
#endif
    mov x1, x21
    mov x2, x22
    bl s_copy_n
    strb wzr, [x0]
    sub x1, x0, x4
    stp x4, x1, [x23]
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// s_path_build_comps(x0 = abs_flag, x1 = YVEC *comps, x2 = STR *out): builds NUL-terminated path from STR components
s_path_build_comps:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // abs_flag
    ldp x20, x21, [x1, #YV_PTR]     // STR*, count
    mov x22, x2                     // out
    // Compute total length
    mov x23, x19                    // 1 if abs else 0
    mov x3, #0
1:  cmp x3, x21
    b.hs 2f
    cbz x3, 11f
    add x23, x23, #1                // '/'
11: add x4, x20, x3, lsl #4
    ldr x5, [x4, #8]
    add x23, x23, x5
    add x3, x3, #1
    b 1b
2:  cbnz x23, 21f
    ADDR x0, str_dot
    mov x1, #1
    stp x0, x1, [x22]
    b 9f
21: add x0, x23, #1
    bl SYM(arena_alloc)
    mov x24, x0                     // dst start
#ifndef OS_WIN
    cbz x19, 3f
    mov w3, #'/'
    strb w3, [x0], #1
#endif
3:  mov x3, #0
4:  cmp x3, x21
    b.hs 5f
    cbz x3, 41f
#ifdef OS_WIN
    mov w4, #'\\'
#else
    mov w4, #'/'
#endif
    strb w4, [x0], #1
41: add x4, x20, x3, lsl #4
    ldp x1, x2, [x4]
    str x3, [sp, #64]
    bl s_copy_n
    ldr x3, [sp, #64]
    add x3, x3, #1
    b 4b
5:
#ifdef OS_WIN
    cbz x19, 51f                    // X: alone is the drive's root
    cmp x21, #1
    b.ne 51f
    mov w4, #92
    strb w4, [x0], #1
51:
#endif
    strb wzr, [x0]
    sub x1, x0, x24
    stp x24, x1, [x22]
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// s_path_norm_symlinks(x0 = path_p, x1 = path_n, x2 = STR *out, x3 = hops_left):
// Normalizes path collapsing '.', '//', and 'X/..' (expanding symlinks via sys_readlink on X before '..'
// and on the final component!), returning NUL-terminated path in *out. 0 ok, -1 error/ELOOP.
s_path_norm_symlinks:
    sub sp, sp, #(192 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out STR*
    mov x22, x3                     // hops_left
    cbz x20, .pns_fail
    cmp x22, #0
    b.le .pns_fail

    // abs_flag = (p[0] == '/')
    ldrb w3, [x19]
    CMP_ABS x19, w3
    cset x23, eq                    // abs_flag
    add x24, sp, #96                // comps YVEC of STR (32B)
    stp xzr, xzr, [x24]
    str xzr, [x24, #16]

    mov x25, #0                     // pos
.pns_comp:
    cmp x25, x20
    b.hs .pns_done_comps
    ldrb w3, [x19, x25]
    cmp w3, #'/'
    b.eq 101f
#ifdef OS_WIN
    cmp w3, #'\\'
    b.ne 1f
101:
#else
    b.ne 1f
101:
#endif
    add x25, x25, #1
    b .pns_comp
1:  mov x26, x25                    // comp_start
2:  cmp x25, x20
    b.hs 3f
    ldrb w3, [x19, x25]
    cmp w3, #'/'
    b.eq 3f
#ifdef OS_WIN
    cmp w3, #'\\'
    b.eq 3f
#endif
    add x25, x25, #1
    b 2b
3:  sub x27, x25, x26               // comp_n
    add x28, x19, x26               // comp_p
    // Skip "."
    cmp x27, #1
    b.ne 4f
    ldrb w3, [x28]
    cmp w3, #'.'
    b.eq .pns_comp
4:  // Handle ".."
    cmp x27, #2
    b.ne 5f
    ldrb w3, [x28, #0]
    ldrb w4, [x28, #1]
    cmp w3, #'.'
    b.ne 5f
    cmp w4, #'.'
    b.ne 5f
    // "..": check if comps has a non-".." top component
    ldr x3, [x24, #YV_LEN]
    cbz x3, 45f
    ldr x4, [x24, #YV_PTR]
    sub x5, x3, #1
    add x5, x4, x5, lsl #4
    ldp x6, x7, [x5]
    cmp x7, #2
    b.ne 41f
    ldrb w8, [x6, #0]
    ldrb w9, [x6, #1]
    cmp w8, #'.'
    b.ne 41f
    cmp w9, #'.'
    b.eq 45f                        // top is ".." -> push ".."
41: // Build current prefix path to check if top component is a symlink!
#ifdef OS_WIN
    cbz x23, 411f
    cmp x3, #1
    b.eq .pns_comp                  // nothing is above X:
411:
#endif
    mov x0, x23
    mov x1, x24
    add x2, sp, #128                // tmp STR
    bl s_path_build_comps
    mov x0, #AT_FDCWD
    ldr x1, [sp, #128]
    add x2, sp, #192                // STAT
    bl SYM(sys_statat)
    tbnz x0, #63, 43f               // not existing -> collapse lexically
    add x9, sp, #192
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFLNK
    b.ne 43f
    // Top component IS a symlink! Readlink, join with parent + remainder (".." + rest), recurse!
    mov x0, #4096
    bl SYM(arena_alloc)
    str x0, [sp, #144]              // linkbuf
    mov x1, x0
    ldr x0, [sp, #128]
    mov x2, #4095
    bl SYM(sys_readlink)
    tbnz x0, #63, .pns_fail
    str x0, [sp, #152]              // linklen
    ldr x1, [sp, #144]
    strb wzr, [x1, x0]
    // Pop top component to get parent
    ldr x3, [x24, #YV_LEN]
    sub x3, x3, #1
    str x3, [x24, #YV_LEN]
    mov x0, x23
    mov x1, x24
    add x2, sp, #160                // parent STR
    bl s_path_build_comps
    // Join parent + linkbuf (if parent == "." and !abs_flag, s_path_join drops ".")
    ldp x0, x1, [sp, #160]
    ldp x2, x3, [sp, #144]
    add x4, sp, #128                // expanded STR
    bl s_path_join
    // Append "/" + p[comp_start..n) (which starts with "..")
    ldp x0, x1, [sp, #128]
    add x2, x19, x26
    sub x3, x20, x26
    add x4, sp, #160
    bl s_path_join
    ldp x0, x1, [sp, #160]
    mov x2, x21
    sub x3, x22, #1
    bl s_path_norm_symlinks
    b .pns_ret
43: // Not a symlink: pop top component!
    ldr x3, [x24, #YV_LEN]
    sub x3, x3, #1
    str x3, [x24, #YV_LEN]
    b .pns_comp
45: // No non-".." to pop: if abs_flag, ignore ".." at root; else push ".."
    cbnz x23, .pns_comp
5:  mov x0, x24
    mov x1, #16
    bl y_vec_push
    stp x28, x27, [x0]
    b .pns_comp

.pns_done_comps:
    mov x0, x23
    mov x1, x24
    mov x2, x21
    bl s_path_build_comps
    // Check if the final resolved path itself is a symlink (and if so, expand & recurse!)
    mov x0, #AT_FDCWD
    ldr x1, [x21]
    add x2, sp, #192
    bl SYM(sys_statat)
    tbnz x0, #63, .pns_ok
    add x9, sp, #192
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFLNK
    b.ne .pns_ok
    // Final component is a symlink: expand and recurse!
    mov x0, #4096
    bl SYM(arena_alloc)
    str x0, [sp, #144]
    mov x1, x0
    ldr x0, [x21]
    mov x2, #4095
    bl SYM(sys_readlink)
    tbnz x0, #63, .pns_fail
    str x0, [sp, #152]
    ldr x1, [sp, #144]
    strb wzr, [x1, x0]
    // Parent of final component: pop last comp if any
    ldr x3, [x24, #YV_LEN]
    cbz x3, .pns_fail
    sub x3, x3, #1
    str x3, [x24, #YV_LEN]
    mov x0, x23
    mov x1, x24
    add x2, sp, #160
    bl s_path_build_comps
    ldp x0, x1, [sp, #160]
    ldp x2, x3, [sp, #144]
    add x4, sp, #128
    bl s_path_join
    ldp x0, x1, [sp, #128]
    mov x2, x21
    sub x3, x22, #1
    bl s_path_norm_symlinks
    b .pns_ret

.pns_ok:
    mov x0, #0
    b .pns_ret
.pns_fail:
    mov x0, #-1
.pns_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(192 + STAT_STRUCT)
    ret

// s_check_beads_dir_valid(x0 = path_p, x1 = path_n, x2 = STR *out_resolved, x3 = u64 *out_dev, x4 = u64 *out_ino, x5 = u32 *out_mode, w6 = allow_under):
// Normalizes symlinks on path, stats it (must be S_IFDIR), checks final basename is ".beads" (or "_beads" if allow_under).
// Returns 1 ok, 0 invalid.
s_check_beads_dir_valid:
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x2                     // out_resolved
    mov x20, x3                     // out_dev
    mov x21, x4                     // out_ino
    mov x22, x5                     // out_mode
    mov w23, w6                     // allow_under
    mov x2, x19
    mov x3, #MAX_SYMLINKS
    bl s_path_norm_symlinks
    cbnz x0, 8f
    ldr x0, [x19]
    add x1, sp, #112
    bl SYM(sys_stat)
    tbnz x0, #63, 8f
    add x9, sp, #112
    LOAD_MODE w3, x9
    and w4, w3, #S_IFMT
    cmp w4, #S_IFDIR
    b.ne 8f
    str w3, [x22]
    LOAD_DEV_INO x4, x5, x9
    str x4, [x20]
    str x5, [x21]
    // Check basename of *out_resolved
    ldp x0, x1, [x19]
    add x2, sp, #64                 // parent STR
    add x3, sp, #80                 // file STR
    bl s_split_parent_file
    cbz x0, 8f
    ldp x0, x1, [sp, #80]
    cbnz w23, 1f
    ADDR x2, str_beads
    bl s_memeq_c
    b 9f
1:  bl s_is_beads_name
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret

// s_follow_redirects(x0 = start_p, x1 = start_n, x2 = STR *out_dir, x3 = u64 *out_dev, x4 = u64 *out_ino, x5 = u32 *out_mode):
// Matches setup.rt::follow_redirects (up to 10 hops, cycle check via (dev,ino), <=4096 B, final basename .beads/_beads).
// Returns 1 ok, 0 invalid.
s_follow_redirects:
    sub sp, sp, #(368 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // Stack:
    //   [sp, #80..95]   cur STR
    //   [sp, #96..111]  tmp STR
    //   [sp, #112..127] file STR
    //   [sp, #128..143] dev, ino
    //   [sp, #144..159] mode, depth
    //   [sp, #160..351] visited[12] of {dev, ino} = 192 bytes
    //   [sp, #368..]    STAT_STRUCT
    mov x19, x2                     // out_dir
    mov x20, x3                     // out_dev
    mov x21, x4                     // out_ino
    mov x22, x5                     // out_mode
    mov x2, sp
    add x2, x2, #80
    mov x3, #MAX_SYMLINKS
    bl s_path_norm_symlinks
    cbnz x0, .fr_fail

    // Stat initial cur
    ldr x0, [sp, #80]
    add x1, sp, #368
    bl SYM(sys_stat)
    tbnz x0, #63, .fr_fail
    add x9, sp, #368
    LOAD_MODE w3, x9
    and w4, w3, #S_IFMT
    cmp w4, #S_IFDIR
    b.ne .fr_fail
    str w3, [sp, #144]
    LOAD_DEV_INO x23, x24, x9
    stp x23, x24, [sp, #160]        // visited[0]
    mov x25, #1                     // visited_cnt = 1 (depth = visited_cnt - 1)

.fr_loop:
    // Build cur + "/redirect"
    ldp x0, x1, [sp, #80]
    ADDR x2, str_redirect
    mov x3, #8
    add x4, sp, #96
    bl s_path_join
    ldr x0, [sp, #96]
    add x1, sp, #368
    bl SYM(sys_stat)
    tbnz x0, #63, .fr_done          // no redirect file
    add x9, sp, #368
    LOAD_MODE w3, x9
    and w4, w3, #S_IFMT
    cmp w4, #S_IFREG
    b.ne .fr_done                   // not a regular file -> not a redirect
    ldr x3, [sp, #(368 + STAT_SIZE_OFF)]
    cmp x3, #4096
    b.hi .fr_too_long
    ldr x0, [sp, #96]
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    add x2, sp, #112
    bl s_map_reg
    cbnz x0, .fr_fail
    ldp x0, x1, [sp, #112]
    cmp x1, #4096
    b.hi .fr_too_long
    bl SYM(k_utf8)
    cbz x0, .fr_fail
    ldp x0, x1, [sp, #112]
    bl s_trim_uni_impl
    cbz x1, .fr_done                // empty redirect -> stop
    cmp x25, #(MAX_REDIRECTS + 1)
    b.hs .fr_fail                   // depth >= 10 -> fail
    stp x0, x1, [sp, #128]          // what the redirect says
    // Join target against cur
    mov x2, x0
    mov x3, x1
    ldp x0, x1, [sp, #80]
    add x4, sp, #96
    bl s_path_join
    // Normalize symlinks on next
    ldr x0, [sp, #96]
    add x1, sp, #368
    bl SYM(sys_stat)
    cmn x0, #E_NOENT
    b.eq .fr_gone
    ldp x0, x1, [sp, #96]
    add x2, sp, #112
    mov x3, #MAX_SYMLINKS
    bl s_path_norm_symlinks
    cbnz x0, .fr_fail
    // Stat next
    ldr x0, [sp, #112]
    add x1, sp, #368
    bl SYM(sys_stat)
    tbnz x0, #63, .fr_fail
    add x9, sp, #368
    LOAD_MODE w3, x9
    and w4, w3, #S_IFMT
    cmp w4, #S_IFDIR
    b.ne .fr_file
    LOAD_DEV_INO x4, x5, x9
    // Self-redirect check against current (x23, x24)
    cmp x4, x23
    b.ne 1f
    cmp x5, x24
    b.eq .fr_done
1:  // Cycle check against visited[0..x25)
    mov x6, #0
    add x7, sp, #160
2:  cmp x6, x25
    b.hs 3f
    add x8, x7, x6, lsl #4
    ldp x10, x11, [x8]
    cmp x4, x10
    b.ne 21f
    cmp x5, x11
    b.eq .fr_loop_err               // cycle!
21: add x6, x6, #1
    b 2b
3:  // Accept hop
    add x8, x7, x25, lsl #4
    stp x4, x5, [x8]
    add x25, x25, #1
    mov x23, x4
    mov x24, x5
    str w3, [sp, #144]
    ldp x0, x1, [sp, #112]
    stp x0, x1, [sp, #80]
    b .fr_loop

.fr_done:
    // Verify final basename is ".beads" or "_beads"
    ldp x0, x1, [sp, #80]
    add x2, sp, #96                 // parent
    add x3, sp, #112                // file
    bl s_split_parent_file
    cbnz x0, 1f
    // "." / ".." / "/" -> canonicalize to inspect actual basename (e.g. redirect to "..")
    ldr x0, [sp, #80]
    add x1, sp, #96
    bl SYM(policy_canonical_path)
    cbnz x0, .fr_fail
    ldp x0, x1, [sp, #96]
    add x2, sp, #128                // parent
    add x3, sp, #112                // file
    bl s_split_parent_file
    cbz x0, .fr_not_beads
1:  ldp x0, x1, [sp, #112]
    bl s_is_beads_name
    cbz x0, .fr_not_beads
    ldp x0, x1, [sp, #80]
    stp x0, x1, [x19]
    str x23, [x20]
    str x24, [x21]
    ldr w3, [sp, #144]
    str w3, [x22]
    mov x0, #1
    b .fr_ret
.fr_not_beads:
    ldp x0, x1, [sp, #80]
    stp x0, x1, [x19]
    mov x0, #2
    b .fr_ret
.fr_gone:                           // nothing there: what the redirect says, behind the canonical folder that has the redirect
    ldr x0, [sp, #80]
    add x1, sp, #112
    bl SYM(policy_canonical_path)
    cbnz x0, .fr_fail
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [sp, #128]
    mov x4, x19
    bl s_path_join
    mov x0, #3
    b .fr_ret
.fr_file:                           // no folder: its canonical path
    ldr x0, [sp, #112]
    mov x1, x19
    bl SYM(policy_canonical_path)
    cbnz x0, .fr_fail
    mov x0, #3
    b .fr_ret
.fr_too_long:                       // redirect file > 4096 bytes: <canon_cur>/redirect
    ldr x0, [sp, #80]
    add x1, sp, #112
    bl SYM(policy_canonical_path)
    cbnz x0, .fr_fail
    ldp x0, x1, [sp, #112]
    ADDR x2, str_redirect
    mov x3, #8
    mov x4, x19
    bl s_path_join
    mov x0, #4
    b .fr_ret
.fr_loop_err:                       // cycle: "<canon_cur> -> <next_raw>"
    ldr x0, [sp, #80]
    add x1, sp, #96
    bl SYM(policy_canonical_path)
    cbnz x0, .fr_fail
    ldp x0, x1, [sp, #96]
    ldp x2, x3, [sp, #128]
    add x4, sp, #112
    bl s_path_join
    ldp x0, x1, [sp, #96]
    ADDR x2, err_sym_arrow
    mov x3, #err_sym_arrow_len
    add x4, sp, #96
    bl s_cat2
    ldp x0, x1, [sp, #96]
    ldp x2, x3, [sp, #112]
    mov x4, x19
    bl s_cat2
    mov x0, #5
    b .fr_ret
.fr_fail:
    mov x0, #0
.fr_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(368 + STAT_STRUCT)
    ret

// s_primary_beads_from_git(x0 = git_file_p, x1 = git_file_n, x2 = wt_root_p, x3 = wt_root_n, x4 = STR *out_primary):
// Matches setup.rt::primary_beads_dir_from_git_file. Returns 1 if primary .beads dir found, else 0.
s_primary_beads_from_git:
    sub sp, sp, #(224 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x2                     // wt_root_p
    mov x20, x3                     // wt_root_n
    mov x21, x4                     // out_primary
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    add x2, sp, #64                 // file STR
    bl s_map_reg
    cbnz x0, .pg_none
    ldp x22, x23, [sp, #64]         // cur, rem
    mov x0, x22
    mov x1, x23
    bl SYM(k_utf8)
    cbz x0, .pg_none
    // Find first line whose trimmed content starts with "gitdir:"
1:  cbz x23, .pg_none
    mov x24, #0
11: cmp x24, x23
    b.hs 12f
    ldrb w3, [x22, x24]
    cmp w3, #'\n'
    b.eq 12f
    add x24, x24, #1
    b 11b
12: mov x0, x22
    mov x1, x24
    bl s_trim_ascii_ws
    stp x0, x1, [sp, #80]
    ADDR x2, str_gitdir_pfx
    bl s_starts_n
    cbnz x0, 2f
    cmp x24, x23
    b.hs .pg_none
    add x24, x24, #1
    add x22, x22, x24
    sub x23, x23, x24
    b 1b
2:  ldp x3, x4, [sp, #80]
    add x0, x3, #7
    sub x1, x4, #7
    bl s_trim_ascii_ws
    cbz x1, .pg_none
    // gitdir = join(wt_root, raw_gitdir)
    mov x2, x0
    mov x3, x1
    mov x0, x19
    mov x1, x20
    add x4, sp, #80                 // gitdir STR
    bl s_path_join
    // Check gitdir/commondir
    ldp x0, x1, [sp, #80]
    ADDR x2, str_commondir
    mov x3, #9
    add x4, sp, #96                 // commondir_path STR
    bl s_path_join
    ldr x0, [sp, #96]
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    add x2, sp, #112                // commondir file STR
    bl s_map_reg
    cbnz x0, 3f
    ldp x0, x1, [sp, #112]
    bl SYM(k_utf8)
    cbz x0, .pg_none
    ldp x0, x1, [sp, #112]
    bl s_trim_ascii_ws
    cbz x1, .pg_none
    mov x2, x0
    mov x3, x1
    ldp x0, x1, [sp, #80]
    add x4, sp, #128                // common_dir STR
    bl s_path_join
    b 4f
3:  // No commondir file: check parent(gitdir) basename == "worktrees"
    ldp x0, x1, [sp, #80]
    add x2, sp, #144                // worktrees STR
    add x3, sp, #160                // leaf STR
    bl s_split_parent_file
    cbz x0, .pg_none
    ldp x0, x1, [sp, #144]
    add x2, sp, #128                // common_dir STR
    add x3, sp, #160                // wt_name STR
    bl s_split_parent_file
    cbz x0, .pg_none
    ldp x0, x1, [sp, #160]
    ADDR x2, str_worktrees
    bl s_memeq_c
    cbz x0, .pg_none
4:  // Normalize symlinks & '..' on common_dir
    ldp x0, x1, [sp, #128]
    add x2, sp, #144                // common_canon STR
    mov x3, #MAX_SYMLINKS
    bl s_path_norm_symlinks
    cbnz x0, .pg_none
    // Verify basename == ".git"
    ldp x0, x1, [sp, #144]
    add x2, sp, #160                // primary_root STR
    add x3, sp, #176                // git_base STR
    bl s_split_parent_file
    cbz x0, .pg_none
    ldp x0, x1, [sp, #176]
    ADDR x2, str_git
    bl s_memeq_c
    cbz x0, .pg_none
    // primary_beads = join(primary_root, ".beads")
    ldp x0, x1, [sp, #160]
    ADDR x2, str_beads
    mov x3, #6
    mov x4, x21
    bl s_path_join
    ldr x0, [x21]
    add x1, sp, #224
    bl SYM(sys_stat)
    tbnz x0, #63, .pg_none
    add x9, sp, #224
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.ne .pg_none
    mov x0, #1
    b .pg_ret
.pg_none:
    mov x0, #0
.pg_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(224 + STAT_STRUCT)
    ret

// s_is_inside_dir(x0 = dir_p, x1 = dir_n, x2 = target_dev, x3 = target_ino):
// Walks upwards from dir_p via "/.." checking if any ancestor has (target_dev, target_ino). 1 yes, 0 no.
s_is_inside_dir:
    sub sp, sp, #(128 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x2                     // target_dev
    mov x20, x3                     // target_ino
    // Copy initial dir_p (or "." if empty)
    cbnz x1, 0f
    ADDR x0, str_dot
    mov x1, #1
0:  bl s_dup_z
    stp x0, x1, [sp, #80]           // cur STR
    mov x21, #0                     // depth
    mov x22, #0                     // prev_dev
    mov x23, #0                     // prev_ino
1:  ldr x0, [sp, #80]
    add x1, sp, #128
    bl SYM(sys_stat)
    tbnz x0, #63, 8f
    add x9, sp, #128
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.ne 8f
    LOAD_DEV_INO x4, x5, x9
    cmp x4, x19
    b.ne 2f
    cmp x5, x20
    b.eq 7f
2:  cbz x21, 3f
    cmp x4, x22
    b.ne 3f
    cmp x5, x23
    b.eq 8f                         // reached root
3:  cmp x21, #MAX_DEPTH
    b.hs 8f
    mov x22, x4
    mov x23, x5
    add x21, x21, #1
    ldp x0, x1, [sp, #80]
    ADDR x2, str_dotdot
    mov x3, #2
    add x4, sp, #80
    bl s_path_join
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(128 + STAT_STRUCT)
    ret

// s_check_routes_file_empty(x0 = path):
// 0 if file doesn't exist, is a directory (S13.5), or is valid UTF-8 with only blank/# comment lines.
// NOT_MINE if unreadable, non-UTF-8, or contains any route entry (handled by policy.S).
s_check_routes_file_empty:
    sub sp, sp, #(80 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // path
    add x1, sp, #80
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 8f
    cmn x0, #E_NOTDIR
    b.eq 8f
    tbnz x0, #63, 9f
    add x9, sp, #80
    LOAD_MODE w2, x9
    and w2, w2, #S_IFMT
    cmp w2, #S_IFDIR
    b.eq 8f                         // directory in place of routes.jsonl -> absent (S13.5)
    cmp w2, #S_IFREG
    b.ne 9f
    mov x0, x19
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    add x2, sp, #48
    bl s_map_reg
    cbnz x0, 9f
    ldp x19, x20, [sp, #48]         // cur, rem
    mov x0, x19
    mov x1, x20
    bl SYM(k_utf8)
    cbz x0, 9f
1:  cbz x20, 8f
    mov x2, #0
2:  cmp x2, x20
    b.hs 3f
    ldrb w3, [x19, x2]
    cmp w3, #'\n'
    b.eq 3f
    add x2, x2, #1
    b 2b
3:  // Trim ASCII whitespace on line [x19..x19+x2)
    mov x0, x19
    mov x1, x2
    str x2, [sp, #64]
    bl s_trim_ascii_ws
    cbz x1, 4f
    ldrb w3, [x0]
    cmp w3, #'#'
    b.ne 9f                         // non-comment line -> NOT_MINE (belongs to policy.S)
4:  ldr x2, [sp, #64]
    cmp x2, x20
    b.hs 8f
    add x2, x2, #1
    add x19, x19, x2
    sub x20, x20, x2
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT)
    ret

// s_is_excluded_jsonl(x0 = p, x1 = n): 1 if in setup.rt::is_excluded_jsonl list, else 0
s_is_excluded_jsonl:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x21, excluded_jsonl_names
1:  ldr x2, [x21], #8
    cbz x2, 8f
    mov x0, x19
    mov x1, x20
    bl s_memeq_c
    cbnz x0, 7f
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// Component 5: s_beside (generalized for custom DB filename and parent dir)
// ============================================================================

#define SB_BUF 4096

// s_is_ours(x0 = folder_fd, x1 = name, x2 = STAT *, x24 = euid):
// 1 if plain file of this user (x24) with nlink==1 and mode&0600==0600, 2 if disappeared concurrently, else 0.
// Leaves mode in w9 and size in x10.
s_is_ours:
    mov w3, #0
// s_is_ours_ro(x0 = folder_fd, x1 = name, x2 = STAT *, w3 = allow_ro, x24 = euid):
// Same as s_is_ours, but when w3 != 0 requires mode&0400==0400 instead of 0600.
s_is_ours_ro:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x2, [sp, #16]
    str w3, [sp, #24]
    bl SYM(sys_statat)
    ldr x2, [sp, #16]
    ldr w3, [sp, #24]
    ldp x29, x30, [sp], #32
    cmn x0, #AT_ENOENT
    b.eq 2f
    tbnz x0, #63, 1f
    LOAD_MODE w9, x2
    LOAD_LINKS w11, x2
    ldr w12, [x2, #STAT_UID_OFF]
    ldr x10, [x2, #STAT_SIZE_OFF]
    and w13, w9, #S_IFMT
    cmp w13, #S_IFREG
    b.ne 1f
    cmp w11, #1
    b.eq 4f
    tbz w3, #1, 1f                  // bit 1: the caller looks after other names, w11 is their number
4:  cmp w12, w24
    b.ne 1f
    mov w14, #0600
    tbz w3, #0, 3f
    mov w14, #0400
3:  and w13, w9, w14
    cmp w13, w14
    b.ne 1f
    mov x0, #1
    ret
2:  mov x0, #2                      // disappeared concurrently between getdents and statat
    ret
1:  mov x0, #0
    ret

// s_lock_is_ours(x0 = folder_fd, x1 = name, x2 = STAT *, x24 = euid):
// 1 if plain regular file of this user (x24) with mode&0600==0600 (hard links allowed for locks), else 0.
s_lock_is_ours:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x2, [sp, #16]
    bl SYM(sys_statat)
    ldr x2, [sp, #16]
    ldp x29, x30, [sp], #32
    tbnz x0, #63, 1f
    LOAD_MODE w9, x2
    ldr w12, [x2, #STAT_UID_OFF]
    and w13, w9, #S_IFMT
    cmp w13, #S_IFREG
    b.ne 1f
    cmp w12, w24
    b.ne 1f
    and w13, w9, #0600
    cmp w13, #0600
    b.ne 1f
    mov x0, #1
    ret
1:  mov x0, #0
    ret

// s_ends_with_c(x0 = str_cstr, x1 = suf_cstr): 1 if str ends with suf, else 0
s_ends_with_c:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    bl s_c_len
    mov x21, x0                     // str_len
    mov x0, x20
    bl s_c_len
    cmp x21, x0
    b.lo 8f
    sub x9, x21, x0
    add x0, x19, x9
    mov x1, x20
    bl SYM(c_equal)
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_sync_argv_flags(): bit0=flush, bit1=status, bit2=import, bit3=rename_prefix, bit4=other_mode (no side effects on CTX_FLAGS)
s_sync_argv_flags:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_ARGC]
    ldr x20, [x9, #CTX_ARGV]
    mov x21, #1
    mov x22, #0                     // bit0=flush, bit1=status, bit2=import, bit3=rename_prefix, bit4=other
1:  cmp x21, x19
    b.hs 6f
    ldr x0, [x20, x21, lsl #3]
    cbz x0, 6f
    ldrb w9, [x0]
    cmp w9, #'-'
    b.ne 5f
    ldrb w9, [x0, #1]
    cmp w9, #'-'
    b.ne 5f
    ldrb w9, [x0, #2]
    cbz w9, 6f                      // "--" ends options
    ADDR x1, opt_s_status
    bl SYM(c_equal)
    cbz x0, 2f
    orr x22, x22, #2
    b 5f
2:  ldr x0, [x20, x21, lsl #3]
    ADDR x1, opt_s_flush
    bl SYM(c_equal)
    cbz x0, 3f
    orr x22, x22, #1
    b 5f
3:  ldr x0, [x20, x21, lsl #3]
    ADDR x1, opt_s_import
    bl SYM(c_equal)
    cbz x0, 31f
    orr x22, x22, #4
    b 5f
31: ldr x0, [x20, x21, lsl #3]
    ADDR x1, opt_s_rename_pfx
    bl SYM(c_equal)
    cbz x0, 32f
    orr x22, x22, #8
    b 5f
32: ldr x0, [x20, x21, lsl #3]
    ADDR x1, opt_s_merge
    bl SYM(c_equal)
    cbnz x0, 4f
    ldr x0, [x20, x21, lsl #3]
    ADDR x1, opt_s_reconcile
    bl SYM(c_equal)
    cbnz x0, 4f
    ldr x0, [x20, x21, lsl #3]
    ADDR x1, opt_s_rec_add
    bl SYM(c_equal)
    cbnz x0, 4f
    ldr x0, [x20, x21, lsl #3]
    ADDR x1, opt_s_dry_run
    bl SYM(c_equal)
    cbnz x0, 4f
    ldr x0, [x20, x21, lsl #3]
    ADDR x1, opt_s_witness
    bl SYM(c_equal)
    cbnz x0, 4f
    ldr x0, [x20, x21, lsl #3]
    ADDR x1, opt_s_mig_src
    bl SYM(c_equal)
    cbnz x0, 4f
    ldr x0, [x20, x21, lsl #3]
    ADDR x1, opt_s_allow_ext
    bl SYM(c_equal)
    cbz x0, 5f
    orr x22, x22, #32
    b 5f
4:  orr x22, x22, #16
5:  add x21, x21, #1
    b 1b
6:  mov x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_sync_argv_mode(): 2 if --status alone, 1 if --flush-only alone, else 0 (no side effects on CTX_FLAGS)
s_sync_argv_mode:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl s_sync_argv_flags
    and x0, x0, #31                 // --allow-external-jsonl is no mode
    cmp x0, #1
    b.eq 7f
    cmp x0, #2
    b.eq 7f
    mov x0, #0
7:  ldp x29, x30, [sp], #16
    ret

// s_beside_dir(x0 = folder_path, x1 = db_file_p, x2 = db_file_n, w3 = db_mode, w4 = db_gid, w5 = check_locks):
#if !defined(OS_MAC) && !defined(OS_WIN)
#define SB_O_PATH 0x200000          // Linux: a folder that can be entered, but not listed
#define SB_NAMES_DB 9
#define SB_NAMES 11
    RODATA
sb_names:                           // behind the database's name
    .byte 0
    .asciz "-wal"
    .asciz "-shm"
    .asciz "-wal-cert"
    .asciz "-wal-cert-head"
    .asciz "-fsqlite-ns-gate"
    .asciz "-fsqlite-ns-use"
    .asciz "-journal"
    .asciz ".fsqlite-migration-state"
sb_names_alone:
    .asciz ".write.lock"
    .asciz ".br_recovery"
    TEXT
#endif

// Checks locks/recovery (if check_locks!=0) and known db_file sidecars (if db_file_n!=0) in folder_path.
// check_locks bits:
//   bit 0 (1):  .br-* (excl db-write/openers) + indicates write/mutating sidecar rules when db exists
//   bit 1 (2):  .write.lock + .br-db-write-*
//   bit 2 (4):  .br_recovery dir (only when recovery/quarantine may run: missing DB + JSONL, or aged DB)
//   bit 3 (8):  .br-db-openers-*.lock (non-transition)
//   bit 4 (16): .br-db-openers-*.transition.lock (only when !SU_HAS_DB && SU_HAS_JSONL, or aged DB)
//   bit 5 (32): there is an issues.jsonl. bit 6 (64): without a database, what an old one has left may lie there
//   bit 7 (128): the command only reads. bit 9 (512): it writes, beside a database of version 19
// Returns 0 ok, NOT_MINE if anything could stop br.
s_beside_dir:
    sub sp, sp, #(144 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]: check_locks (u32), [sp, #104]: mode (u32), [sp, #108]: size (u32)
    // [sp, #112..127]: folder STR, [sp, #128..143]: joined path STR, [sp, #144..]: STAT_STRUCT
    mov x19, x1                     // db_file_p
    mov x28, x2                     // db_file_n
    mov w26, w3                     // db_mode
    mov w27, w4                     // db_gid
    str w5, [sp, #96]               // check_locks
    str x0, [sp, #112]              // folder_path ptr
    bl s_c_len
    str x0, [sp, #120]              // folder_path len
    ldr x0, [sp, #112]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_DIRECTORY)
    mov x2, #0
    bl SYM(sys_open)
#ifdef SB_O_PATH
    cmn x0, #E_ACCES
    b.eq .Lsb_unlisted
#endif
    tbnz x0, #63, 9f
    mov x20, x0                     // dir_fd
    mov x0, #SB_BUF
    bl SYM(arena_alloc)
    mov x21, x0                     // buf
    bl SYM(sys_geteuid)
    mov x24, x0                     // euid

1:  ldr w9, [sp, #96]
    tbnz w9, #30, 7f                // the list was made by asking for each name
    mov x0, x20
    mov x1, x21
    mov x2, #SB_BUF
    bl SYM(sys_entries)
    tbnz x0, #63, 8f
    cbz x0, 7f
    mov x22, x21
    add x23, x21, x0
2:  cmp x22, x23
    b.hs 1b
    add x25, x22, #DE_NAME          // entry C name
    cbz x28, 3f                     // skip db prefix check if db_file_n == 0
    // Check if entry starts with db_file[0..db_file_n)
    mov x0, x25
    bl s_c_len
    cmp x0, x28
    b.lo 3f
    mov x0, x25
    mov x1, x28
    mov x2, x19
    mov x3, x28
    bl s_memeq
    cbz x0, 3f
    // Entry starts with db_file: classify exact suffix (skip unrelated files like beads.db-other / beads.db-full!)
    add x0, x25, x28                // suf cstr
    ldrb w9, [x0]
    cbz w9, 201f                    // exact db_file itself
    ADDR x1, name_wal
    bl SYM(c_equal)
    cbnz x0, 200f
    add x0, x25, x28
    ADDR x1, name_shm
    bl SYM(c_equal)
    cbnz x0, 20f
    add x0, x25, x28
    ADDR x1, name_wal_cert
    bl SYM(c_equal)
    cbnz x0, 25f
    add x0, x25, x28
    ADDR x1, name_ns_gate
    bl SYM(c_equal)
    cbnz x0, 22f
    add x0, x25, x28
    ADDR x1, name_ns_use
    bl SYM(c_equal)
    cbnz x0, 225f
    add x0, x25, x28
    ADDR x1, name_journal
    bl SYM(c_equal)
    cbnz x0, 24f
    add x0, x25, x28
    ADDR x1, name_wal_cert_head
    bl SYM(c_equal)
    cbnz x0, 26f
    add x0, x25, x28
    ADDR x1, name_mig_state
    bl SYM(c_equal)
    cbz x0, 5f                      // unrelated beads.db* file (e.g. beads.db-other, beads.db-full): ignore!
    // .fsqlite-migration-state: when DB exists always OK; when DB absent check orphan rules (283f)
    cbz w26, 283f
    b 5f

200: // -wal: when DB absent check orphan -wal rules (280f); on observational_startup fast-open (bit 8) follow symlink to readable reg or dangling; else fall through to 201f
    cbz w26, 280f
    ldr w9, [sp, #96]
    tbz w9, #8, 201f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFLNK
    b.ne 201f
    mov x0, x25
    bl s_c_len
    mov x3, x0
    ldp x0, x1, [sp, #112]
    mov x2, x25
    add x4, sp, #128
    bl s_path_join
    ldr x0, [sp, #128]
    add x1, sp, #144
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 5f                         // dangling -wal symlink under observational_startup: open sees ENOENT (absent WAL)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 8f
    tst w10, #0400
    b.eq 8f
    b 5f
201: // Main DB and -wal: owned regular nlink==1, mode 0400 if bit 7 (is_read_only) else 0600
    cbz w26, 282f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    ldr w3, [sp, #96]
    ubfx w3, w3, #7, #1
    orr w3, w3, #2
    bl s_is_ours_ro
    cbz x0, 8f
    cmp x0, #2
    b.eq 5f
    cmp w11, #1
    b.eq 5f
    // it has other names. br reads such a WAL, and never writes beside one
    ldr w9, [sp, #96]
    ldrb w10, [x25, x28]
    cbz w10, 2011f
    tbz w9, #7, 8f
    b 5f
2011: // the database: br reads it unless the engine's own files name another one. It writes it only if there is no such record, and then under both names:
    // the port would put a new file in the place of one of them
    tbz w9, #7, 8f
    mov x0, x25
    bl s_c_len
    mov x3, x0
    ldp x0, x1, [sp, #112]
    mov x2, x25
    add x4, sp, #128
    bl s_path_join
    ldp x0, x1, [sp, #128]
    bl SYM(recover_ours)
    cbz x0, 8f
    b 5f

20: // -shm: must be owned regular nlink==1 mode 0600 (or orphan when db_mode == 0). br reads one with other names, and never writes beside it
    cbz w26, 285f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    ldr w3, [sp, #96]
    ubfx w3, w3, #7, #1
    lsl w3, w3, #1
    bl s_is_ours_ro
    cbz x0, 8f
    b 5f

22: // -fsqlite-ns-gate: owned regular nlink==1 mode 0600 (heal.S and wal.S look after one that is looser than the database)
    cbz w26, 282f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl s_is_ours
    cbz x0, 8f
    b 5f

225: // -fsqlite-ns-use: the same, and size <= 40
    cbz w26, 282f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl s_is_ours
    cbz x0, 8f
    cmp x0, #2
    b.eq 5f
    cmp x10, #40
    b.hi 8f
    b 5f

24: // -journal: orphan if db_mode==0 (281f); else FIFO ok, dangling symlink ok, or (via symlink/direct) 0-byte 0600 (0400 if read-only) regular file
    cbz w26, 281f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFIFO
    b.eq 5f                         // FIFO journal -> br treats as size 0, succeeds
    cmp w11, #S_IFLNK
    b.eq 241f
    cmp w11, #S_IFREG
    b.ne 8f                         // dir / special -> fail
    ldr x12, [x9, #STAT_SIZE_OFF]
    cbnz x12, 8f                    // non-empty journal -> fail
    ldr w12, [sp, #96]
    mov w13, #0600
    tbz w12, #7, 240f
    mov w13, #0400                  // read-only open accepts 0400 0-byte -journal
240: and w11, w10, w13
    cmp w11, w13
    b.ne 8f                         // read-only / mode-0000 -> fail (let file_setup_fault handle)
    b 5f
241: // Symlink -journal: follow via sys_stat(<folder>/<entry>)
    mov x0, x25
    bl s_c_len
    mov x3, x0
    ldp x0, x1, [sp, #112]
    mov x2, x25
    add x4, sp, #128
    bl s_path_join
    ldr x0, [sp, #128]
    add x1, sp, #144
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 5f                         // dangling symlink -journal -> br ignores
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 8f
    ldr x12, [x9, #STAT_SIZE_OFF]
    cbnz x12, 8f                    // symlink to non-empty file -> fail
    ldr w12, [sp, #96]
    mov w13, #0600
    tbz w12, #7, 242f
    mov w13, #0400
242: and w11, w10, w13
    cmp w11, w13
    b.ne 8f
    b 5f

25: // -wal-cert:
    //   db_mode == 0 (orphan): with JSONL (bit 2), allow all except mode-0000 reg; without JSONL, allow readable reg + symlinks (dir/fifo/0000 -> file_setup_fault)
    //   db_mode != 0 (DB exists): pure reads ignore; writes follow symlinks (dangling, dir, or 0600 reg ok; FIFO/0000/0444 -> file_setup_fault)
    cbnz w26, 255f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 251f
    tst w10, #0400
    b.eq 8f                         // mode 0000 regular orphan -> file_setup_fault
    b 5f
251: ldr w9, [sp, #96]
    tbnz w9, #2, 5f                 // has JSONL: br quarantines orphan link/dead/fifo/dir into .br_recovery
    cmp w11, #S_IFLNK
    b.eq 5f                         // no JSONL: -wal-cert symlink (live or dead) succeeds
    b 8f                            // no JSONL: dir / FIFO -> file_setup_fault
255: ldr w9, [sp, #96]
    tbnz w9, #0, 256f
    tbz w9, #9, 5f                  // a read: br never opens -wal-cert unless it imports (wal.S, write.S and file.S look at it then)
256:
    mov x0, x25
    bl s_c_len
    mov x3, x0
    ldp x0, x1, [sp, #112]
    mov x2, x25
    add x4, sp, #128
    bl s_path_join
    ldr x0, [sp, #128]
    add x1, sp, #144
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 5f                         // dangling symlink -wal-cert: write.S/cmd_sync.S checks target parent
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFDIR
    b.eq 5f                         // directory -wal-cert: wal.S::w_check_certs_on_ok handles active-WAL & settled auto-import errors
    cmp w11, #S_IFREG
    b.ne 8f                         // FIFO / special on write -> refuse safely
    and w11, w10, #0600
    cmp w11, #0600
    b.ne 8f                         // mode 0000 / 0444 -> let file_setup_fault emit DATABASE_ERROR
    b 5f

26: // -wal-cert-head:
    //   db_mode == 0 (orphan): with JSONL (bit 2), allow all except mode-0000 reg; without JSONL, allow readable reg + dangling symlink (live link/dir/fifo/0000 -> file_setup_fault)
    //   db_mode != 0 (DB exists): clean reads & active-WAL writes ignore it, settled writes check in wal.S/write.S
    cbnz w26, 5f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 261f
    tst w10, #0400
    b.eq 8f                         // mode 0000 regular orphan -> file_setup_fault
    b 5f
261: ldr w9, [sp, #96]
    tbnz w9, #2, 5f                 // has JSONL: br quarantines orphan link/dead/fifo/dir into .br_recovery
    cmp w11, #S_IFLNK
    b.ne 8f                         // no JSONL: dir / FIFO -> file_setup_fault
    mov x0, x25
    bl s_c_len
    mov x3, x0
    ldp x0, x1, [sp, #112]
    mov x2, x25
    add x4, sp, #128
    bl s_path_join
    ldr x0, [sp, #128]
    add x1, sp, #144
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 5f                         // no JSONL: dangling symlink -wal-cert-head succeeds
    b 8f                            // no JSONL: symlink to existing file/dir/fifo -> file_setup_fault

// Missing-DB orphan sidecar rules (bit 6 = allow_orphans, bit 5 = has_jsonl):
280: // Orphan -wal: must be S_IFREG, nlink==1, size<=32, and O_RDONLY readable
    ldr w9, [sp, #96]
    tbz w9, #6, 8f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 8f
#ifdef OS_MAC
    ldrh w11, [x9, #STAT_LINKS_OFF]
#else
    ldr w11, [x9, #STAT_LINKS_OFF]
#endif
    cmp w11, #1
    b.ne 8f
    ldr x12, [x9, #STAT_SIZE_OFF]
    cmp x12, #32
    b.hi 8f
    b 284f
281: // Orphan -journal: must be S_IFREG, size==0, and O_RDONLY readable (hard links ok)
    ldr w9, [sp, #96]
    tbz w9, #6, 8f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 8f
    ldr x12, [x9, #STAT_SIZE_OFF]
    cbnz x12, 8f
    b 284f
283: // Orphan .fsqlite-migration-state: always OK without JSONL; with JSONL regular must be readable
    ldr w9, [sp, #96]
    tbz w9, #6, 8f
    tbz w9, #5, 5f
285: // Orphan -shm: regular must be readable; with JSONL non-regular moves to .br_recovery; without JSONL dead or writable-reg symlink allowed (store.rt::is_unmakeable)
    ldr w9, [sp, #96]
    tbz w9, #6, 8f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.eq 284f
    ldr w9, [sp, #96]
    tbnz w9, #5, 5f
    cmp w11, #S_IFLNK
    b.ne 8f
    mov x0, x25
    bl s_c_len
    mov x3, x0
    ldp x0, x1, [sp, #112]
    mov x2, x25
    add x4, sp, #128
    bl s_path_join
    ldr x0, [sp, #128]
    add x1, sp, #144
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 5f
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 8f
    and w11, w10, #0600
    cmp w11, #0600
    b.ne 8f
    b 5f
282: // Orphan -fsqlite-ns-gate / -fsqlite-ns-use (or .fsqlite-migration-state with JSONL)
    ldr w9, [sp, #96]
    tbz w9, #6, 8f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.eq 284f
    ldr w9, [sp, #96]
    tbnz w9, #5, 5f                 // non-regular moved to .br_recovery/*.bak when has_jsonl
    b 8f
284: // Verify regular orphan is O_RDONLY readable (else stopped-recovery / EACCES fault)
    mov x0, x25
    bl s_c_len
    mov x3, x0
    ldp x0, x1, [sp, #112]
    mov x2, x25
    add x4, sp, #128
    bl s_path_join
    ldr x0, [sp, #128]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    bl SYM(sys_close)
    b 5f

3:  ldr w9, [sp, #96]               // check_flags: bit0=.br-*, bit1=write/db-write, bit2=.br_recovery, bit3=openers, bit4=transition
    cbz w9, 5f
    tbz w9, #2, 31f
    mov x0, x25
    ADDR x1, name_recovery
    bl s_starts
    cbz x0, 31f
    ldrb w9, [x22, #DE_TYPE]
    cmp w9, #DT_DIR
    b.ne 8f
    cbnz w26, 5f
    // Missing-DB JSONL rebuild needs writable .br_recovery/
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    tst w10, #S_IWUSR
    b.eq 8f
    b 5f
31: ldr w9, [sp, #96]
    tbz w9, #1, 33f
    mov x0, x25
    ADDR x1, name_write_lock
    bl s_starts
    cbnz x0, 4f
    mov x0, x25
    ADDR x1, name_br_db_write
    bl s_starts
    cbnz x0, 4f
33: ldr w9, [sp, #96]
    tbz w9, #3, 34f
    mov x0, x25
    ADDR x1, name_br_openers
    bl s_starts
    cbz x0, 34f
    // Distinguish .transition.lock (only check if bit 4 set) from .lock
    mov x0, x25
    ADDR x1, name_trans_suf
    bl s_ends_with_c
    cbz x0, 4f
    ldr w9, [sp, #96]
    tbnz w9, #4, 4f
    b 5f
34: ldr w9, [sp, #96]
    tbz w9, #0, 5f
    mov x0, x25
    ADDR x1, name_br
    bl s_starts
    cbz x0, 5f
    mov x0, x25
    ADDR x1, name_br_db_write
    bl s_starts
    cbnz x0, 5f
    mov x0, x25
    ADDR x1, name_br_openers
    bl s_starts
    cbnz x0, 5f
4:  mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl s_lock_is_ours
    cbz x0, 8f
5:  ldrh w9, [x22, #DE_LENGTH]
    cbz w9, 8f
    add x22, x22, x9
    b 2b

#ifdef SB_O_PATH
.Lsb_unlisted:                      // nobody may list the folder, but its files can be opened, and `br` never lists it: each name that counts is asked for
    ldr x0, [sp, #112]
    NUMBER w1, (SB_O_PATH | O_DIRECTORY)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    mov x20, x0
    mov x0, #SB_BUF
    bl SYM(arena_alloc)
    mov x21, x0
    bl SYM(sys_geteuid)
    mov x24, x0
    ldr w9, [sp, #96]
    mov w10, #0x40000000
    orr w9, w9, w10
    str w9, [sp, #96]
    mov x22, x21
    ADDR x23, sb_names
    mov x25, #0
    cbnz x28, 71f
    mov x25, #SB_NAMES_DB           // no database's name was given: only what stands alone
    ADDR x23, sb_names_alone
71: cmp x25, #SB_NAMES
    b.hs 76f
    add x10, x22, #DE_NAME
    cmp x25, #SB_NAMES_DB
    b.hs 73f
    mov x11, #0
72: cmp x11, x28
    b.hs 73f
    ldrb w12, [x19, x11]
    strb w12, [x10], #1
    add x11, x11, #1
    b 72b
73: ldrb w12, [x23], #1
    strb w12, [x10], #1
    cbnz w12, 73b
    sub x10, x10, x22
    add x10, x10, #7
    and x10, x10, #-8
    strh w10, [x22, #DE_LENGTH]
    add x25, x25, #1
    mov x0, x20
    add x1, x22, #DE_NAME
    add x2, sp, #144
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq 71b
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    ubfx w10, w10, #12, #4
    strb w10, [x22, #DE_TYPE]
    ldrh w10, [x22, #DE_LENGTH]
    add x22, x22, x10
    b 71b
76: mov x23, x22
    mov x22, x21
    b 2b
#endif

7:  mov x0, x20
    bl SYM(sys_close)
    mov x0, #0
    b 10f
8:  mov x0, x20
    bl SYM(sys_close)
9:  mov x0, #NOT_MINE
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(144 + STAT_STRUCT)
    ret

// ============================================================================
// Component 6: Command Classification Helpers & setup_open
// ============================================================================

RODATA
s_routed:
    .byte CMD_SHOW, CMD_COMMENTS, CMD_COMMENTS_LIST, CMD_COMMENTS_ADD, CMD_UPDATE, CMD_CLOSE, CMD_REOPEN, CMD_DELETE, CMD_DEFER, CMD_UNDEFER, CMD_GRAPH
    .byte CMD_LABEL_LIST, CMD_LABEL_ADD, CMD_LABEL_REMOVE, CMD_DEP_ADD, CMD_DEP_REMOVE, CMD_DEP_LIST, CMD_DEP_TREE, CMD_AUDIT_LOG, CMD_LINT, 255
TEXT

// int64_t setup_cmd_is_routed(int64_t cmd_id): 1 if routes.jsonl says in which tracker this command looks for the ids of its line, else 0
FN(setup_cmd_is_routed)
s_cmd_is_routed:
    ADDR x9, s_routed
1:  ldrb w10, [x9], #1
    cmp w10, #255
    b.eq 2f
    cmp x10, x0
    b.ne 1b
    mov x0, #1
    ret
2:  mov x0, #0
    ret
END(setup_cmd_is_routed)

// int64_t setup_follow_redirects(const char *path, uint64_t path_n, STR *out): 1 ok, 0 err
FN(setup_follow_redirects)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    add x3, sp, #16                 // dev
    add x4, sp, #24                 // ino
    add x5, sp, #32                 // mode
    bl s_follow_redirects
    cmp x0, #1
    cset x0, eq
    ldp x29, x30, [sp], #48
    ret
END(setup_follow_redirects)

// int64_t setup_cmd_opens_storage(int64_t cmd_id): 1 if command opens storage in setup_open (write_makes_db), else 0
FN(setup_cmd_opens_storage)
    tbnz x0, #63, 8f
    ADDR x9, s_opens_storage
1:  ldrb w10, [x9], #1
    cmp w10, #0xff
    b.eq 8f
    cmp x10, x0
    b.ne 1b
    mov x0, #1
    ret
8:  mov x0, #0
    ret
END(setup_cmd_opens_storage)

// int64_t setup_cmd_is_write(int64_t cmd_id): 1 if command is a mutating write command, else 0
// uint64_t setup_only_reads(void): 1 if this command changes no issue, so that `br` doesn't check them again, and keeps no copy of the file.
// sync is asked for itself where it matters, and counts as a write here
FN(setup_only_reads)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(line_cmd_id)
    cmp x0, #CMD_SYNC
    b.eq 1f
    bl SYM(setup_cmd_is_write)
    cmp x0, #0
    cset x0, eq
    b 2f
1:  mov x0, #0
2:  ldp x29, x30, [sp], #16
    ret
END(setup_only_reads)

FN(setup_cmd_is_write)
    tbnz x0, #63, 8f
    cmp x0, #CMD_ORPHANS
    b.eq 5f
    ADDR x9, s_write_cmds
1:  ldrb w10, [x9], #1
    cmp w10, #0xff
    b.eq 8f
    cmp x10, x0
    b.ne 1b
    mov x0, #1
    ret
5:  stp x29, x30, [sp, #-64]!       // orphans is one with --fix
    mov x29, sp
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    str x10, [sp, #16]              // line_command sets them back to those of the line alone
    add x1, sp, #32                 // LINE
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    ldr x10, [sp, #16]
    str x10, [x9, #CTX_FLAGS]
    cbnz x0, 6f
    add x0, sp, #32
    mov w1, #OPT_FIX
    bl SYM(line_flag)
    cmp x0, #0
    cset x0, ne
    ldp x29, x30, [sp], #64
    ret
6:  ldp x29, x30, [sp], #64
8:  mov x0, #0
    ret
END(setup_cmd_is_write)

// s_loads_config(x0 = cmd_id or -1, x1 = ctx_flags) -> 1 if `br` loads its merged configuration for this line in any case, beside a database that has
// taken the file in. That is where it asks for the file's place and for the prefix. For the others it does so if it has to import (rows.S), or if other
// projects are asked (config_refused)
//   x19 the command  x20 flags  [sp, #32] LINE
s_loads_config:
    stp x29, x30, [sp, #-(32 + L_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x9, SYM(g_su_config)
    ldr x9, [x9]
    cbnz x9, 7f                     // it does so now
    tbnz x19, #63, 8f
    // CMD_SYNC ignores empty issue_prefix beside an existing DB unless --rename-prefix (or reconcile/other)
    cmp x19, #CMD_SYNC
    b.ne 1f
    bl s_sync_argv_flags
    and x0, x0, #31
    cmp x0, #1                      // --flush-only alone
    b.eq 8f
    cmp x0, #2                      // --status alone
    b.eq 8f
    cmp x0, #4                      // --import-only alone (no --rename-prefix)
    b.eq 8f
    b 7f
1:  ADDR x9, s_loads_never
2:  ldrb w10, [x9], #1
    cmp w10, w19
    b.eq 8f
    cmp w10, #255
    b.ne 2b
    ADDR x9, s_loads_for_text
3:  ldrb w10, [x9], #1
    cmp w10, w19
    b.eq 5f
    cmp w10, #255
    b.ne 3b
    cmp x19, #CMD_BLOCKED
    b.ne 4f
    mov w9, #(F_JSON | F_TOON)
    tst x20, x9
    b.eq 7f
    b 8f
4:  cmp x19, #CMD_READY
    b.eq 5f
    cmp x19, #CMD_LINT              // these for the ids that they are given
    b.eq 55f
    cmp x19, #CMD_CAPACITY_EXEMPTIONS
    b.eq 55f
    cmp x19, #CMD_LABEL_LIST
    b.eq 55f
    b 7f
5:  mov w9, #(F_JSON | F_TOON | F_CSV | F_QUIET)
    tst x20, x9
    b.eq 7f
    cmp x19, #CMD_READY
    b.ne 8f
55: ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_FLAGS]
    mov x0, x19
    add x1, sp, #32
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x20, [x9, #CTX_FLAGS]       // line_command sets them back to those of the line alone
    cbnz x0, 7f
    cmp x19, #CMD_READY
    b.eq 6f
    ldr w9, [sp, #(32 + L_NWORDS)]
    cbnz w9, 7f
    cmp x19, #CMD_LABEL_LIST
    b.ne 8f
    bl SYM(setup_no_auto_import)
    cbnz x0, 7f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbnz x0, 7f
    b 8f
6:  add x0, sp, #32
    mov w1, #OPT_PARENT
    bl SYM(line_value)
    cbnz x0, 7f
    add x0, sp, #32
    mov w1, #OPT_EPIC
    bl SYM(line_value)
    cbnz x0, 7f
    add x0, sp, #32
    mov w1, #OPT_ASSIGNEE
    bl SYM(line_value)
    cbz x0, 8f
    ldrb w9, [x0]
    cbz w9, 7f                      // an empty one: who is it
8:  mov x0, #0
    b 9f
7:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(32 + L_SIZE)
    ret

RODATA
s_loads_never:
    .byte CMD_COUNT, CMD_STALE, CMD_CHANGELOG, CMD_COORDINATION, CMD_COORDINATION_STATUS, CMD_LABEL_LIST_ALL, CMD_QUERY_LIST, CMD_QUERY_RUN, CMD_QUERY_SAVE
    .byte CMD_QUERY_DELETE, CMD_DEP_CYCLES, CMD_SCHEDULER, CMD_WHERE, CMD_INFO, CMD_CONFIG, CMD_CONFIG_LIST, CMD_CONFIG_GET, CMD_CONFIG_SET, CMD_CONFIG_DELETE
    .byte CMD_CONFIG_EDIT, CMD_CONFIG_PATH, 255
s_loads_for_text:
    .byte CMD_LIST, CMD_SEARCH, CMD_STATS, CMD_STATUS, 255
TEXT

// s_outside_faults(x19 = SETUP, x21 = cmd_id, x22 = ctx_flags) -> the same for a file outside of .beads. `br` looks at its place also to know whether there is
// something to import, so only without that a command can pass
// s_warn_dir_shut(x19 SETUP *): br's warning that it can't look for an unfinished merge, as the tracker's folder may not be searched. -> 0, or NOT_MINE
s_warn_dir_shut:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    // [sp, #16] STR of the folder, then what is said; [sp, #32] STR of the name; [sp, #48] STR
    ldp x0, x1, [x19, #SU_DB]
    add x2, sp, #48
    add x3, sp, #32
    bl s_split_parent_file
    cbz x0, 8f
    ldr x0, [x19, #SU_DIR]
    add x1, sp, #16
    bl SYM(path_real)
    cbnz x0, 8f
    ldp x0, x1, [sp, #16]
    ldp x2, x3, [sp, #32]
    add x4, sp, #48
    bl s_path_join
    ADDR x0, su_look_1
    mov x1, #su_look_1_len
    ldp x2, x3, [sp, #48]
    add x4, sp, #16
    bl s_cat2
    ldp x0, x1, [sp, #16]
    ADDR x2, su_look_2
    mov x3, #su_look_2_len
    add x4, sp, #16
    bl s_cat2
    mov x0, #-E_ACCES
    add x1, sp, #48
    bl SYM(error_os)
    cbnz x0, 8f
    ldp x0, x1, [sp, #16]
    ldp x2, x3, [sp, #48]
    add x4, sp, #16
    bl s_cat2
    mov x0, x19
    mov x1, #(8 | 256)              // REFUSE_WARN_ONLY | REFUSE_PLAIN
    add x2, sp, #16
    bl SYM(open_refused)
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x29, x30, [sp], #64
    ret

RODATA
TEXT_LIT su_look_1, "Failed to inspect database path '"
TEXT_LIT su_look_2, "' before checking pending sync-merge state: "
TEXT_LIT su_no_jsonl, "JSONL file not found: "
TEXT_LIT su_newer_1, "Sync conflict: Pending sync-merge state is unknown because database '"
TEXT_LIT su_newer_2, "' does not have the current supported schema"
TEXT
s_outside_faults:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    tbnz x22, #1, 1f                // F_NO_DB
    bl SYM(setup_words_early)
    cbnz x0, 1f
    bl s_db_first
    eor x0, x0, #1
    b 9f
1:  bl s_faults_here
9:  ldp x29, x30, [sp], #16
    ret

// s_db_first(x19 = SETUP, x21 = cmd_id, x22 = ctx_flags) -> 1 if beads.db is there and can't be opened, and the command opens it before `br` loads its merged
// configuration: then that is what stops it, and nothing in the settings is told of
s_db_first:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    tbnz x22, #1, 8f                // F_NO_DB
    ldrb w9, [x20, #SC_DB_BAD]
    ldr w10, [x19, #SU_HAS_DB]
    orr w9, w9, w10
    cbz w9, 8f
    cmp x21, #CMD_CAPACITY_EXEMPT
    b.eq 1f
    cmp x21, #CMD_CAPACITY_RENEW
    b.eq 1f
    cmp x21, #CMD_CAPACITY_REVOKE
    b.eq 1f
    cmp x21, #CMD_SYNC              // its modes have their own order
    b.eq 8f
    cmp x21, #CMD_AUDIT             // these load the configuration first
    b.eq 8f
    cmp x21, #CMD_AUDIT_LOG
    b.eq 8f
    cmp x21, #CMD_AUDIT_SUMMARY
    b.eq 8f
    mov x0, x21
    bl SYM(setup_cmd_opens_storage)
    cbz x0, 9f
1:  ldrb w9, [x20, #SC_DB_BAD]
    cbnz w9, 7f
    bl s_db_opens
    cbz x0, 7f
    bl s_says_writes                // one that changes something opens it to write
    cbz x0, 9f
    mov x0, x19
    add x1, sp, #16
    bl SYM(file_db_shut)
    b 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #32
    ret

// s_db_opens(x19 = SETUP) -> the DB *, or 0 if it can't be opened
s_db_opens:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    str x0, [sp, #16]
    mov x1, x0
    ldr x0, [x19, #SU_DB]
    bl SYM(db_open)
    ldr x9, [sp, #16]
    cmp x0, #0
    csel x0, x9, xzr, eq
    ldp x29, x30, [sp], #32
    ret

// uint64_t setup_db_stops(const SETUP *): 1 if beads.db is there, and can't be opened
FN(setup_db_stops)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl SYM(setup_no_db)
    cbnz x0, 8f
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 8f
    bl s_db_opens
    cmp x0, #0
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(setup_db_stops)

// s_warn_first(x19 = SETUP, x22 = ctx_flags) -> 0: before an error of the settings, a command that only reads has said what stands in the way of a look for a
// pending merge. Not 0: not ported
s_warn_first:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    // [sp, #16] STR what, [sp, #32] STR path or the DB *
    tbnz x22, #1, 8f                // F_NO_DB: nobody looks
    ldrb w9, [x20, #SC_DB_BAD]
    ldr w10, [x19, #SU_HAS_DB]
    orr w9, w9, w10
    cbz w9, 8f
    bl SYM(part_is_abroad)
    cbnz x0, 8f
    bl SYM(open_refused_disposition)
    cmp x0, #2
    b.ne 8f
    ldrb w9, [x20, #SC_DB_BAD]
    cbz w9, 1f
    mov x0, x19
    add x1, sp, #16
    bl SYM(file_odd_db_says)
    cbnz x0, 3f
    mov x0, x19
    add x1, sp, #16
    bl SYM(file_db_unreadable)
    cbnz x0, 3f
    b 7f
1:  bl s_db_opens
    cbz x0, 2f
    bl SYM(heal_emit_pending_merge_ro)
    tbz x0, #63, 8f
    b 9f
2:  ldr x0, [x19, #SU_DB]
    bl SYM(heal_emit_pm_unknown_for_db)
    cbz x0, 9f
    mov x0, #DB_SIZE                // a newer one, perhaps
    bl SYM(arena_alloc)
    str x0, [sp, #32]
    mov x1, x0
    ldr x0, [x19, #SU_DB]
    bl SYM(heal_open_any_schema)
    cbnz x0, 7f
    ldr x9, [sp, #32]
    ldr w9, [x9, #DB_USER_VERSION]
    cmp w9, #19
    b.ls 7f
    ldr x0, [x19, #SU_DB]
    add x1, sp, #32
    bl SYM(path_real)
    cbnz x0, 7f
    ADDR x0, su_newer_1
    mov x1, #su_newer_1_len
    ldp x2, x3, [sp, #32]
    add x4, sp, #16
    bl s_cat2
    ldp x0, x1, [sp, #16]
    ADDR x2, su_newer_2
    mov x3, #su_newer_2_len
    add x4, sp, #16
    bl s_cat2
3:  mov x0, x19
    mov x1, #(1 | 8)                // REFUSE_KIND_CONFLICT | REFUSE_WARN_ONLY
    add x2, sp, #16
    bl SYM(open_refused)
    b 9f
7:  mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #48
    ret

// s_faults_here(x19 = SETUP, x21 = cmd_id, x22 = ctx_flags) -> 1 if what stops the loading of the merged configuration stops this command now
s_faults_here:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_su_config)
    ldr x9, [x9]
    cbnz x9, 3f
    ldrb w9, [x20, #SC_DB_BAD]
    ldr w10, [x19, #SU_HAS_DB]
    orr w9, w9, w10
    cbnz w9, 1f
    bl SYM(setup_words_early)       // without a database the import comes first, if nobody has declined it
    cbz x0, 3f
    b 2f
1:  tbnz x22, #1, 2f
    mov x0, #0                      // these ask for themselves (config_refused), behind their own words, and `list` behind its note, too
    cmp x21, #CMD_LIST
    b.eq 9f
    cmp x21, #CMD_SEARCH
    b.eq 9f
    cmp x21, #CMD_READY
    b.eq 9f
2:  mov x0, x19
    bl SYM(setup_words_wrong)
    cmp x0, #0
    mov x0, #0
    b.ne 9f
3:  mov x0, #1
    tbnz x22, #1, 9f                // F_NO_DB: the storage opens with it
    ldrb w9, [x20, #SC_DB_BAD]
    ldr w10, [x19, #SU_HAS_DB]
    orr w9, w9, w10
    cbz w9, 9f
    bl s_db_first
    eor x0, x0, #1
    cbz x0, 9f
    mov x0, x21
    mov x1, x22
    bl s_loads_config
9:  ldp x29, x30, [sp], #16
    ret

// ---- A command's own words, and what comes first: their fault, or that of the settings, the policy or the place of issues.jsonl ----
// `br` finds the first before it opens the tracker for the command. Only an import asks for the others earlier than that.
BSS_SYM(g_su_words, 24, 3)          // the function, its argument, and 1 once it has found something
TEXT

// void setup_words(int64_t (*words)(SETUP *, void *ctx), void *ctx): before the opening: who knows whether the line's own words are wrong. It answers 0 if they
// aren't, a status with `br`'s error said, NOT_MINE (that counts as 0), or -2: well done, and no need of the tracker
FN(setup_words)
    ADDR x9, SYM(g_su_words)
    stp x0, x1, [x9]
    ret
END(setup_words)

// uint64_t setup_words_early(void): 1 if they come before everything that `br` reads of the tracker, as nothing is imported first
FN(setup_words_early)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    mov x0, #1
    tbnz x9, #1, 9f                 // F_NO_DB
    bl SYM(setup_no_auto_import)
    cbnz x0, 9f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_ORPHANS            // `orphans --fix` leaves the import to the command
    mov x0, #1
    b.eq 9f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cmp x0, #0
    cset x0, ne
9:  ldp x29, x30, [sp], #16
    ret
END(setup_words_early)

// uint64_t setup_words_opens(const SETUP *): 1 if `br` has opened the tracker's database by the time it finds the words wrong. For a command that will write
// issues.jsonl behind itself it does, and forgets why it couldn't, if there is nothing to import. An unusable prefix, or a file in the wrong place, stop only
// the making of a new one
FN(setup_words_opens)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbnz x9, #1, 8f                 // F_NO_DB
    bl SYM(setup_words_early)
    cbz x0, 7f                      // the import wanted it
    bl SYM(setup_no_auto_flush)
    cbnz x0, 8f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_GATE_REPORT        // these write nothing there
    b.eq 8f
    cmp x0, #CMD_QUERY_SAVE
    b.eq 8f
    cmp x0, #CMD_QUERY_DELETE
    b.eq 8f
    bl SYM(setup_cmd_is_write)
    cbz x0, 8f
    ldr w9, [x19, #SU_HAS_DB]
    cbnz w9, 7f
    bl SYM(setup_config_stops)
    cbnz x0, 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(setup_words_opens)

// uint64_t setup_words_wrong(SETUP *): 1 if they are. Nothing of what was said about it stays: the command says it, once it gets there
//   x19 g_su_words  x20 g_ctx  [sp, #32] note  [sp, #48] length of the output, flags
FN(setup_words_wrong)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x19, SYM(g_su_words)
    ADDR x20, SYM(g_ctx)
    ldp x9, x1, [x19]
    ldr x10, [x19, #16]
    cbnz x10, 8f
    cbz x9, 7f
    ADDR x10, SYM(g_setup_cfg)
    ldr x10, [x10, #SC_OVERRIDE_DIR]        // another tracker: the line's own has had its look
    cbnz x10, 7f
    ldp x10, x11, [x20, #CTX_NOTE]
    stp x10, x11, [sp, #32]
    ldr x10, [x20, #CTX_OUT_LEN]
    ldr x11, [x20, #CTX_FLAGS]
    stp x10, x11, [sp, #48]
    blr x9
    ldp x10, x11, [sp, #32]
    stp x10, x11, [x20, #CTX_NOTE]
    ldp x10, x11, [sp, #48]
    str x10, [x20, #CTX_OUT_LEN]
    str x11, [x20, #CTX_FLAGS]
    cbz x0, 7f
    cmn x0, #1
    b.eq 7f
8:  mov x0, #1
    str x0, [x19, #16]
    b 9f
7:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(setup_words_wrong)

// uint64_t setup_words_found(void): 1 if setup_words_wrong has said so
FN(setup_words_found)
    ADDR x1, SYM(g_su_words)
    ldr x0, [x1, #16]
    ret
END(setup_words_found)

// int64_t setup_config_fault(uint64_t at_import): `br` loads its merged configuration now. 0 if nothing in the settings stops that, else NOT_MINE with its
// error kept. at_import: for an import, and so with the locks for one
//   [sp, #16] SETUP
FN(setup_config_fault)
    cbnz x0, 05f
    ADDR x9, SYM(g_su_words)
    ldr x9, [x9, #16]
    cbnz x9, 06f                    // the command has something else to say before that
05: ADDR x9, SYM(g_setup_cfg)
    ldrb w10, [x9, #SC_PREFIX_UNUSABLE]
    ldrb w11, [x9, #SC_JSONL_OUTSIDE]
    orr w10, w10, w11
    ldrb w11, [x9, #SC_JSONL_NAME]
    and w11, w11, #JN_THERE
    orr w10, w10, w11
    cbnz w10, 1f
06: mov x0, #0
    ret
1:  stp x29, x30, [sp, #-(16 + SU_SIZE)]!
    mov x29, sp
    ldr x2, [x9, #SC_OVERRIDE_DIR]
    cmp x0, #0
    mov x10, #1
    mov x11, #2
    csel x10, x10, x11, ne
    ADDR x9, SYM(g_su_config)
    str x10, [x9]
    add x0, sp, #16
    mov x1, #1
    bl s_setup_open_impl
    ADDR x9, SYM(g_su_config)
    str xzr, [x9]
    mov x0, #NOT_MINE
    ldp x29, x30, [sp], #(16 + SU_SIZE)
    ret
END(setup_config_fault)

// int64_t setup_jsonl_outside(void): not 0 if the file is outside of .beads, and nobody has allowed that, or if `br` doesn't take a file of its name
FN(setup_jsonl_outside)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_JSONL_OUTSIDE]
    ldrb w1, [x1, #SC_JSONL_NAME]
    and w1, w1, #JN_THERE
    orr w0, w0, w1
    ret
END(setup_jsonl_outside)

RODATA
// what a name may end with: 1 if it has to be the whole name, the length, the text
s_name_ends:
    .byte 0, 6
    .ascii ".jsonl"
    .byte 0, 10
    .ascii ".jsonl.tmp"
    .byte 0, 3
    .ascii ".db"
    .byte 0, 7
    .ascii ".db-wal"
    .byte 0, 12
    .ascii ".db-wal-cert"
    .byte 0, 17
    .ascii ".db-wal-cert-head"
    .byte 0, 7
    .ascii ".db-shm"
    .byte 0, 11
    .ascii ".db-journal"
    .byte 0, 19
    .ascii ".db-fsqlite-ns-gate"
    .byte 0, 18
    .ascii ".db-fsqlite-ns-use"
    .byte 1, 13
    .ascii "metadata.json"
    .byte 1, 14
    .ascii ".manifest.json"
    .byte 0, 0
TEXT_LIT su_name_path, "Path '"
TEXT_LIT su_name_bad, "' has disallowed extension '"
TEXT_LIT su_name_none, "none"
TEXT_LIT su_name_all, "' (allowed: [\"db\", \"db-wal\", \"db-wal-cert\", \"db-wal-cert-head\", \"db-shm\", \"db-journal\", \"db-fsqlite-ns-gate\", \"db-fsqlite-ns-use\", \"jsonl\", \"jsonl.tmp\"], plus pid-scoped '*.jsonl.<pid>.tmp')"
TEXT_LIT su_name_sync, "JSONL path must end with .jsonl: "
TEXT_LIT su_xj_reg, " must be a regular file"
TEXT_LIT su_xj_link, " must not be a symlink"
TEXT_LIT su_xj_gone, "Cannot reconcile: JSONL file not found at "
TEXT_LIT su_xj_git, "' targets git internals - sync never accesses .git/ (safety invariant NGI-3)"
TEXT_LIT su_name_dots, "' contains traversal sequences"
TEXT_LIT su_cfg_error, "Configuration error: "
TEXT

// s_sync_ext(x0, x1 = path of a file outside the tracker's folder, x2, x3 = its folder; x20 the settings) -> why `sync` doesn't take it (XJ_*), in the order in which
// `br` asks; 0 if it does; or -1 where that isn't known
s_sync_ext:
    sub sp, sp, #(80 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    stp x0, x1, [sp, #32]
    stp x2, x3, [sp, #48]
    bl s_has_git_comp
    mov x19, #XJ_GIT
    cbnz x0, 9f
    ldp x0, x1, [sp, #32]
    bl s_jsonl_name_kind
    mov x19, #-1
    tbnz w0, #2, 9f                 // JN_ODD
    mov x19, #XJ_NAME
    tbnz w0, #1, 9f                 // JN_SYNC
    mov x19, #-1
    cbnz w0, 9f
    bl s_sync_argv_flags
    mov x19, #XJ_OUTSIDE
    tbz x0, #5, 9f                  // --allow-external-jsonl
    ldp x0, x1, [sp, #32]
    bl s_dup_z
    mov x1, x0
    mov x0, #AT_FDCWD
    add x2, sp, #80
    bl SYM(sys_statat)
    tbnz x0, #63, 2f
    add x9, sp, #80
    LOAD_MODE w9, x9
    and w9, w9, #S_IFMT
    mov x19, #0
    cmp w9, #S_IFREG
    b.eq 9f
    mov x19, #XJ_LINK
    cmp w9, #S_IFLNK
    b.eq 9f
    mov x19, #XJ_NONREG
    b 9f
2:  mov x19, #-1
    cmn x0, #AT_ENOENT
    b.ne 9f
    ldp x0, x1, [sp, #48]
    bl s_dup_z
    add x1, sp, #80
    bl SYM(sys_stat)
    mov x19, #0
    cbz x0, 9f
    mov x19, #XJ_NODIR
    cmn x0, #AT_ENOENT
    b.eq 9f
    mov x19, #-1
9:  mov x0, x19
    ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT)
    ret

// s_ext_words(x0, x1 = the whole path, x2, x3 = as it is spelled, x4 = the flags, x5 = STR *out; x20 the settings): br's words, behind "Configuration error: ", for
// SC_JSONL_EXT. 0, or NOT_MINE
s_ext_words:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x21, [sp, #16]
    stp x0, x1, [sp, #32]
    stp x2, x3, [sp, #48]
    // [sp, #64], [sp, #80]: STRs
    mov x19, x5
    mov x21, x4
    ldrb w9, [x20, #SC_JSONL_EXT]
    cmp w9, #XJ_GIT
    b.eq 1f
    cmp w9, #XJ_NAME
    b.eq 2f
    cmp w9, #XJ_NODIR
    b.eq 4f
    ADDR x2, s_role_ext_path
    add x3, sp, #64
    bl s_desc_path
    ldrb w9, [x20, #SC_JSONL_EXT]
    ADDR x2, su_xj_reg
    mov x3, #su_xj_reg_len
    cmp w9, #XJ_NONREG
    b.eq 3f
    ADDR x2, su_xj_link
    mov x3, #su_xj_link_len
3:  ldp x0, x1, [sp, #64]
    mov x4, x19
    bl s_cat2
    b 8f
1:  ADDR x0, su_name_path
    mov x1, #su_name_path_len
    ldp x2, x3, [sp, #48]
    add x4, sp, #64
    bl s_cat2
    ADDR x2, su_xj_git
    mov x3, #su_xj_git_len
    b 3b
2:  ADDR x0, su_name_sync
    mov x1, #su_name_sync_len
    ldp x2, x3, [sp, #32]
    mov x4, x19
    bl s_cat2
    b 8f
4:  bl s_sync_kind
    ADDR x9, su_no_jsonl
    mov x10, #su_no_jsonl_len
    cmp x0, #SK_WITNESS
    b.eq 41f
    tbnz x21, #1, 5f                // F_NO_DB
    ADDR x9, su_xj_gone
    mov x10, #su_xj_gone_len
    cmp x0, #SK_RECONCILE
    b.eq 41f
    cmp x0, #SK_PLAN
    b.eq 41f
    ldp x0, x1, [sp, #32]
    mov x2, x19
    bl s_db_gone_words
    b 9f
41: mov x0, x9
    mov x1, x10
    ldp x2, x3, [sp, #32]
    mov x4, x19
    bl s_cat2
    b 8f
5:  ldp x0, x1, [sp, #48]
    ADDR x2, s_role_ext_path
    add x3, sp, #64
    bl s_desc_path
    ADDR x0, err_jsonl_trav_pre
    mov x1, #err_jsonl_trav_pre_len
    ldp x2, x3, [sp, #64]
    add x4, sp, #80
    bl s_cat2
    ldp x0, x1, [sp, #80]
    ADDR x2, err_colon_sp
    mov x3, #err_colon_sp_len
    add x4, sp, #64
    bl s_cat2
    mov x0, #-AT_ENOENT
    add x1, sp, #80
    bl SYM(error_os)
    cbnz x0, 7f
    ldp x0, x1, [sp, #64]
    ldp x2, x3, [sp, #80]
    mov x4, x19
    bl s_cat2
8:  mov x0, #0
    b 9f
7:  mov x0, #NOT_MINE
9:  ldp x19, x21, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// s_jsonl_name_kind(x0 = path, x1 = length) -> JN_* bits: 0 for NAME.jsonl that isn't in a git folder
s_jsonl_name_kind:
    mov x15, x30
    mov x10, x0
    mov x11, x1
    bl s_has_git_comp
    mov x30, x15
    cbnz x0, 65f
    mov x0, x10
    mov x1, x11
    add x2, x0, x1                  // its end
    mov x3, x2                      // where the last component begins
1:  cmp x3, x0
    b.eq 2f
    sub x4, x3, #1
    ldrb w9, [x4]
    CMP_SEP w9
    b.eq 2f
    mov x3, x4
    b 1b
2:  sub x1, x2, x3
    cbz x1, 8f
    ADDR x5, s_name_ends
3:  ldrb w6, [x5, #1]
    cbz w6, 5f
    ldrb w7, [x5]
    add x5, x5, #2
    cmp x1, x6
    b.lo 45f
    b.eq 35f
    cbnz w7, 45f
35: sub x8, x2, x6
    mov x10, #0
4:  ldrb w9, [x8, x10]
    ldrb w11, [x5, x10]
    cmp w9, w11
    b.ne 45f
    add x10, x10, #1
    cmp x10, x6
    b.lo 4b
    cmp x6, #6
    b.ne 7f
    cmp x1, #6                      // ".jsonl" alone is a name without an extension
    b.eq 7f
    mov x0, #0
    ret
45: add x5, x5, x6
    b 3b
5:  cmp x1, #4
    b.lo 65f
    sub x8, x2, #4
    ldr w9, [x8]
    NUMBER w10, 0x706d742e          // .tmp: `br` lets some of these through
    cmp w9, w10
    b.eq 8f
    cmp x1, #7
    b.lo 65f
    sub x8, x2, #6
    ADDR x5, s_name_ends
    add x5, x5, #2
    mov x10, #0
6:  ldrb w9, [x8, x10]              // .JSONL
    ldrb w11, [x5, x10]
    orr w9, w9, #0x20
    cmp w9, w11
    b.ne 65f
    add x10, x10, #1
    cmp x10, #6
    b.lo 6b
    mov x0, #(JN_BAD | JN_ODD)
    ret
65: mov x0, #(JN_BAD | JN_SYNC)
    ret
7:  mov x0, #JN_SYNC
    ret
8:  mov x0, #(JN_ODD | JN_ODD_ALL)
    ret

// s_name_words(x0 = path, x1 = length, x2 = 1 for `sync`, x3 = STR *out): br's words for a name that isn't one of the tracker's files.
// 0, or 1 if it isn't sure how `br` spells the path there
//   [sp, #48] text, [sp, #64] the extension
s_name_words:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    cbz x1, 8f
    bl SYM(k_utf8)
    cbz x0, 8f
    mov x0, x19
    add x2, x19, x20
    ldrb w9, [x0]
    CMP_SEP w9
    b.ne 1f
    add x0, x0, #1                  // the root
1:  mov x3, #0                      // the component's length, and how many points are in it
    mov x4, #0
2:  mov x10, #0
    cmp x0, x2
    b.hs 3f
    ldrb w9, [x0]
    add x0, x0, #1
    CMP_SEP w9
    cset x10, eq
    cbnz x10, 3f
    add x3, x3, #1
    cmp w9, #'.'
    b.ne 2b
    add x4, x4, #1
    b 2b
3:  cbz x3, 8f                      // `br` takes an empty one and "." out
    cmp x3, x4
    b.eq 8f
    cbnz x10, 1b
    cbz x21, 4f
    ldrb w9, [x19]
    CMP_ABS x19, w9
    b.ne 8f
    ADDR x0, su_name_sync
    mov x1, #su_name_sync_len
    mov x2, x19
    mov x3, x20
    mov x4, x22
    bl s_cat2
    b 7f
4:  add x2, x19, x20                // the extension: behind the last point, if there is something before that
    mov x0, x2
5:  cmp x0, x19
    b.eq 55f
    sub x0, x0, #1
    ldrb w9, [x0]
    CMP_SEP w9
    b.eq 55f
    cmp w9, #'.'
    b.ne 5b
    cmp x0, x19
    b.eq 55f
    sub x3, x0, #1
    ldrb w9, [x3]
    CMP_SEP w9
    b.eq 55f
    add x0, x0, #1
    sub x1, x2, x0
    b 6f
55: ADDR x0, su_name_none
    mov x1, #su_name_none_len
6:  stp x0, x1, [sp, #64]
    ADDR x0, su_name_path
    mov x1, #su_name_path_len
    mov x2, x19
    mov x3, x20
    add x4, sp, #48
    bl s_cat2
    ldp x0, x1, [sp, #48]
    ADDR x2, su_name_bad
    mov x3, #su_name_bad_len
    add x4, sp, #48
    bl s_cat2
    ldp x0, x1, [sp, #48]
    ldp x2, x3, [sp, #64]
    add x4, sp, #48
    bl s_cat2
    ldp x0, x1, [sp, #48]
    ADDR x2, su_name_all
    mov x3, #su_name_all_len
    mov x4, x22
    bl s_cat2
7:  mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x21, x22, [sp, #32]
    ldp x29, x30, [sp], #80
    ret

// s_is_fixed_ro(): 1 iff CLI flags --no-auto-import AND --no-auto-flush are both given (not --allow-stale)
s_is_fixed_ro:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov w0, #OPT_NO_AUTO_IMPORT
    bl SYM(line_global)
    cbz x0, 1f
    mov w0, #OPT_NO_AUTO_FLUSH
    bl SYM(line_global)
    cmp x0, #0
    cset x0, ne
1:  ldp x29, x30, [sp], #16
    ret

RODATA
// those that open the database at the start and never ask for the file's name again
s_unread:
    .byte CMD_LIST, CMD_READY, CMD_BLOCKED, CMD_STALE, CMD_STATS, CMD_STATUS, CMD_COORDINATION, CMD_COORDINATION_STATUS, CMD_SCHEDULER
    .byte CMD_DEP_CYCLES, CMD_COUNT, CMD_SEARCH, CMD_LINT, CMD_LABEL_LIST_ALL, CMD_QUERY_LIST, CMD_QUERY_RUN, CMD_CHANGELOG, 255
// of these, those that ask the settings for colors before they print text, and with them for the file
s_unread_loud:
    .byte CMD_LIST, CMD_READY, CMD_BLOCKED, CMD_STATS, CMD_STATUS, CMD_SEARCH, 255
s_unread_csv: .asciz "csv"
// those that look for it, but take a folder as no file
s_unread_folder:
    .byte CMD_SHOW, CMD_GRAPH, CMD_COMMENTS, CMD_COMMENTS_LIST, CMD_EPIC_STATUS, CMD_DEP_LIST, CMD_DEP_TREE, CMD_LABEL_LIST, CMD_GATE_LIST, CMD_AUDIT_LOG
    .byte CMD_AUDIT_SUMMARY, CMD_ORPHANS, 255
TEXT

RODATA
// `br` never reads issues.jsonl while these start
s_never_reads:
    .byte CMD_INFO, CMD_WHERE, CMD_CONFIG_PATH, CMD_CONFIG_LIST, CMD_CONFIG_GET, CMD_CONFIG_SET, CMD_CONFIG_EDIT, CMD_HISTORY_LIST, CMD_HISTORY_DIFF, CMD_HISTORY_PRUNE, CMD_HISTORY_RESTORE, 255
// .. and for these a folder of that name is no file
s_no_file:
    .byte CMD_AUDIT_SUMMARY, CMD_AUDIT_RECORD, CMD_AUDIT_LABEL, CMD_AUDIT_COORDINATION, CMD_CONFIG_DELETE, 255
// .. and these have no eye for beads.db either
s_no_db_asked:
    .byte CMD_CONFIG_PATH, CMD_HISTORY_LIST, CMD_HISTORY_DIFF, 255
// .. nor these with --no-db
s_no_db_read:
    .byte CMD_INFO, CMD_WHERE, CMD_CONFIG_LIST, CMD_CONFIG_GET, CMD_AUDIT_SUMMARY, CMD_AUDIT_LOG, CMD_GATE_LIST, CMD_LABEL_LIST, CMD_ORPHANS, CMD_STATS, CMD_STATUS, 255
// these open beads.db to write, with --no-db, too
s_locks_to_change:
    .byte CMD_AUDIT_RECORD, CMD_AUDIT_LABEL, CMD_AUDIT_COORDINATION, CMD_CONFIG_SET, CMD_CONFIG_EDIT, CMD_CONFIG_DELETE, CMD_HISTORY_PRUNE, CMD_HISTORY_RESTORE, CMD_EPIC_CLOSE_ELIGIBLE
    .byte CMD_GATE_REPORT, CMD_CAPACITY_EXEMPT, CMD_CAPACITY_RENEW, CMD_CAPACITY_REVOKE, 255
// .. and these only without it, though they change nothing
s_look_first: .byte CMD_WHERE, CMD_INFO, CMD_CONFIG_GET, CMD_CONFIG_LIST, 255
s_look_and_lock: .byte CMD_AUDIT_LOG, CMD_AUDIT_SUMMARY, CMD_ORPHANS, CMD_STATS, CMD_STATUS, 255
s_locks_to_read:
    .byte CMD_AUDIT_LOG, CMD_AUDIT_SUMMARY, CMD_GATE_LIST, CMD_LABEL_LIST, CMD_ORPHANS, CMD_STATS, CMD_STATUS, CMD_INFO, CMD_WHERE, 255
// these load the settings by themselves, before they change something
s_config_first:
    .byte CMD_AUDIT_RECORD, CMD_AUDIT_LABEL, CMD_AUDIT_COORDINATION, CMD_CAPACITY_EXEMPT, CMD_CAPACITY_RENEW, CMD_CAPACITY_REVOKE, 255
// a prefix that can't be used stops these with --no-db under the two locks, before the one of issues.jsonl
s_prefix_two_locks:
    .byte CMD_QUERY_SAVE, CMD_QUERY_DELETE, CMD_EPIC_CLOSE_ELIGIBLE, CMD_GATE_REPORT, CMD_AUDIT_RECORD, CMD_AUDIT_LABEL, CMD_AUDIT_COORDINATION
    .byte CMD_CAPACITY_EXEMPT, CMD_CAPACITY_RENEW, CMD_CAPACITY_REVOKE, 255
// these change something without opening the tracker as the others do
s_quiet_writes:
    .byte CMD_AUDIT_RECORD, CMD_AUDIT_LABEL, CMD_AUDIT_COORDINATION, CMD_CONFIG_SET, CMD_CONFIG_EDIT, CMD_CONFIG_DELETE, CMD_HISTORY_PRUNE, CMD_HISTORY_RESTORE, 255
s_sync_modes:                       // in the order of the SK_ numbers
    .asciz "--status"
    .asciz "--witness"
    .asciz "--flush-only"
    .asciz "--import-only"
    .asciz "--merge"
    .asciz "--reconcile"
    .asciz "--reconcile-additive"
    .asciz "--migrate-source-repo-path"
    .byte 0
TEXT

// s_argv_has(x0 = the text of an option) -> 1 if it stands in the command line, before a "--"; else 0
s_argv_has:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x22, x0
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_ARGC]
    ldr x20, [x9, #CTX_ARGV]
    mov x21, #1
1:  cmp x21, x19
    b.hs 8f
    ldr x0, [x20, x21, lsl #3]
    cbz x0, 8f
    ldrb w9, [x0]
    cmp w9, #'-'
    b.ne 3f
    ldrb w9, [x0, #1]
    cmp w9, #'-'
    b.ne 3f
    ldrb w9, [x0, #2]
    cbz w9, 8f
    mov x1, x22
    bl SYM(c_equal)
    cbnz x0, 9f
3:  add x21, x21, #1
    b 1b
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_sync_named_look(x20 the settings, x21 the command) -> 1 for `sync --witness`, and for `--reconcile-additive` without --apply, if a setting names the file:
// they change and lock nothing, and merge.S looks at the database itself
s_sync_named_look:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cmp x21, #CMD_SYNC
    b.ne 8f
    ldrb w9, [x20, #SC_JSONL_NAMED]
    cbz w9, 8f
    bl s_sync_kind
    cmp x0, #SK_WITNESS
    b.eq 7f
    ADDR x0, opt_s_additive
    bl s_argv_has
    cbz x0, 8f
    ADDR x0, opt_s_apply
    bl s_argv_has
    cbnz x0, 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret

// s_sync_kind() -> what `sync` is asked for (SK_*); 0 for another mode, for none and for several
s_sync_kind:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ADDR x19, s_sync_modes
    mov x20, #0                     // the number of the text
    mov x21, #0                     // the one that is there
    mov x22, #0                     // how many
1:  ldrb w9, [x19]
    cbz w9, 4f
    add x20, x20, #1
    mov x0, x19
    bl s_argv_has
    cbz x0, 2f
    mov x21, x20
    add x22, x22, #1
2:  ldrb w9, [x19], #1
    cbnz w9, 2b
    b 1b
4:  cmp x22, #1
    b.ne 8f
    cmp x21, #SK_RECONCILE
    b.hi 8f
    ADDR x0, opt_s_dry_run
    bl s_argv_has
    cbz x0, 9f
    cmp x21, #SK_RECONCILE
    b.ne 8f
    mov x21, #SK_PLAN
    b 9f
8:  mov x21, #0
9:  mov x0, x21
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// uint64_t sync_defers(void): 1 if this `sync` says itself how the file is taken over. Beside a database that can't be read br sets that one aside then,
// and doesn't make it anew by itself
FN(sync_defers)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(line_cmd_id)
    cmp x0, #CMD_SYNC
    b.ne 8f
    ADDR x0, opt_s_rename_pfx
    bl s_argv_has
    cbnz x0, 7f
    ADDR x0, opt_s_skip
    bl s_argv_has
    cbnz x0, 7f
    ADDR x0, opt_s_mig_src
    bl s_argv_has
    cbnz x0, 7f
    ADDR x0, opt_s_additive
    bl s_argv_has
    cbnz x0, 7f
8:  mov x0, #0
    b 9f
7:  mov x0, #1
9:  ldp x29, x30, [sp], #16
    ret
END(sync_defers)

// s_jn_leads_back(x20 the settings) -> 1 if metadata.json's name has dots, and comes out in the tracker's folder with a good name
s_jn_leads_back:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldrb w9, [x20, #SC_JSONL_NAME]
    tbz w9, #7, 8f                  // JN_INSIDE
    ldp x0, x1, [x20, #SC_JSONL_RAW]
    bl s_has_git_comp
    cbnz x0, 8f
    ldp x0, x1, [x20, #SC_JSONL_RAW]
    bl s_jsonl_name_kind
    cmp x0, #0
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret

// s_jn_through_none(x19 SETUP, x20 the settings, x21 the command, x22 the flags) -> 1 if metadata.json's name leads through a folder that isn't there, and the command changes something or
// is a `sync`: br makes that folder on its way, or says what it lacks. In which order isn't known here. With --no-db it fails for all that opens the tracker
s_jn_through_none:
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    // [sp, #16], [sp, #32]: STR  [sp, #64]: STAT_STRUCT
    ldrb w9, [x20, #SC_JSONL_NAME]
    ldp x0, x1, [x20, #SC_JSONL_RAW]
    tbnz w9, #6, 2f                 // JN_DOTS
    tbz x22, #1, 8f                 // F_NO_DB: with a plain name only this one goes another way
    ldr x9, [x20, #SC_META_JSONL_P]
    cbz x9, 8f
    ldrb w9, [x20, #SC_JSONL_NAMED]
    cbnz w9, 8f
    ldrb w9, [x20, #SC_JSONL_BY_DB]
    cbnz w9, 8f
    ldp x0, x1, [x19, #SU_JSONL]
2:  add x2, sp, #16
    add x3, sp, #32
    bl s_split_parent_file
    cbz x0, 7f
    ldp x0, x1, [sp, #16]
    bl s_dup_z
    add x1, sp, #64
    bl SYM(sys_stat)
    cbz x0, 8f
    ldrb w9, [x20, #SC_JSONL_NAME]
    tbnz w9, #6, 3f                 // JN_DOTS
    cmp x21, #CMD_SYNC
    b.eq 7f
    bl s_says_opens
    b 9f
3:  cmp x21, #CMD_SYNC
    b.ne 1f
    bl s_sync_kind
    cmp x0, #SK_STATUS
    b.eq 8f
    b 7f
1:  bl s_changes
    b 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret

// s_jn_usual(x19 SETUP) -> 1 if there is a database, and SU_JSONL is the tracker's own issues.jsonl after all
s_jn_usual:
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x21, x22, [sp, #16]
    // [sp, #32]: STR  [sp, #64]: STAT_STRUCT
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 8f
    ldr x0, [x19, #SU_JSONL]
    add x1, sp, #64
    bl SYM(sys_stat)
    cbnz x0, 8f
    add x9, sp, #64
    LOAD_DEV_INO x21, x22, x9
    ldp x0, x1, [x19, #SU_DIR]
    ADDR x2, mval_issues_jsonl
    mov x3, #12
    add x4, sp, #32
    bl s_path_join
    ldr x0, [sp, #32]
    add x1, sp, #64
    bl SYM(sys_stat)
    cbnz x0, 8f
    add x9, sp, #64
    LOAD_DEV_INO x10, x11, x9
    cmp x10, x21
    b.ne 8f
    cmp x11, x22
    b.ne 8f
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret

// s_sync_looks() -> 1 if this `sync` changes nothing: br locks nothing for it
s_sync_looks:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl s_sync_kind
    cmp x0, #SK_STATUS
    b.eq 1f
    cmp x0, #SK_WITNESS
    b.eq 1f
    cmp x0, #SK_PLAN
    b.eq 1f
    mov x0, #0
    b 9f
1:  mov x0, #1
9:  ldp x29, x30, [sp], #16
    ret

// s_changes(x21 the command) -> 1 if it changes something, and so asks for a plain beads.db with --no-db, too
s_changes:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, s_quiet_writes
    bl s_in_list
    cbnz x9, 7f
    cmp x21, #CMD_SYNC
    b.ne 1f
    bl s_sync_kind
    cmp x0, #SK_RECONCILE
    b.eq 7f
    cmp x0, #SK_FLUSH
    b.lo 8f
    cmp x0, #SK_MERGE
    b.hi 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
    b 9f
1:  mov x0, x21
    bl SYM(setup_cmd_is_write)
9:  ldp x29, x30, [sp], #16
    ret

// s_show_lacks_ids(x19 SETUP *) -> 1 if `show` is asked without an id, and there is no last-touched one: br says so before it opens anything. Else 0; -1 not ported
s_show_lacks_ids:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    // [sp, #32]: LINE *  [sp, #48]: STR
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_FLAGS]
    mov x0, #L_SIZE
    bl SYM(arena_alloc)
    str x0, [sp, #32]
    mov x1, x0
    mov x0, #CMD_SHOW
    bl SYM(line_command)
    str x21, [x20, #CTX_FLAGS]
    cbnz x0, 7f
    ldr x9, [sp, #32]
    ldr w9, [x9, #L_NWORDS]
    cbnz w9, 8f
    mov x0, x19
    add x1, sp, #48
    bl SYM(touched_id)
    tbnz x0, #63, 7f
    cmp x0, #0
    cset x0, eq
    b 9f
7:  mov x0, #-1
    b 9f
8:  mov x0, #0
9:  ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// s_warn_odd_db(x19 SETUP *, x20 the settings, x22 the flags) -> 0. For a `sync` that only looks: br's warning that it can't look for a merge in something that isn't a
// file, which stands before whatever else is wrong. Not 0: not ported
s_warn_odd_db:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    tbnz x22, #1, 8f                // F_NO_DB: br doesn't look for a merge
    ldrb w9, [x20, #SC_DB_BAD]
    cbz w9, 8f
    bl s_sync_kind
    cmp x0, #SK_WITNESS             // it doesn't look for one
    b.eq 8f
    mov x0, x19
    add x1, sp, #16
    bl SYM(file_odd_db_says)
    cbnz x0, 1f
    mov x0, x19
    add x1, sp, #16
    bl SYM(file_db_unreadable)
    cbz x0, 8f
1:  mov x0, x19
    mov x1, #(1 | 8)                // REFUSE_KIND_CONFLICT | REFUSE_WARN_ONLY
    add x2, sp, #16
    bl SYM(open_refused)
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #32
    ret

// s_says_opens(x21 the command) -> x0 = 1 if `br` loads its merged configuration for it, with the errors of that
s_says_opens:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, s_config_first
    bl s_in_list
    mov x0, x9
    cbnz x0, 9f
    mov x0, x21
    bl SYM(setup_cmd_opens_storage)
9:  ldp x29, x30, [sp], #16
    ret

// s_says_opens_of(x0 = command) -> the same
s_says_opens_of:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x21, [sp, #16]
    mov x21, x0
    bl s_says_opens
    ldr x21, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// s_says_writes(x21 the command) -> x0 = 1 if it holds the locks of one that changes something by then
s_says_writes:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, s_config_first
    bl s_in_list
    mov x0, x9
    cbnz x0, 9f
    cmp x21, #CMD_EPIC_CLOSE_ELIGIBLE
    b.ne 1f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    mov x0, #1
    tbz x9, #1, 9f                  // F_NO_DB
    ADDR x0, opt_s_dry_run          // without a database that locks nothing
    bl s_argv_has
    cmp x0, #0
    cset x0, eq
    b 9f
1:  mov x0, x21
    bl SYM(setup_cmd_is_write)
9:  ldp x29, x30, [sp], #16
    ret

// s_policy_first(x19 SETUP, x20 g_setup_cfg, x21 command, x22 flags) -> 0 if the errors of the settings are next. Beside a database `br` reads the policy
// before them: 1 if that stops it (its error is kept), or if nobody knows
s_policy_first:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    tbnz x22, #1, 8f                // F_NO_DB
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 8f
    ADDR x9, SYM(g_su_config)
    ldr x9, [x9]
    cbnz x9, 8f                     // the command has read it
    cmp x21, #CMD_SYNC
    b.eq 8f
    sub w9, w21, #CMD_AUDIT_RECORD  // `audit` with every command below it loads the settings before it opens anything
    cmp w9, #(CMD_AUDIT_SUMMARY - CMD_AUDIT_RECORD)
    b.ls 8f
    str xzr, [sp, #16]
    mov x0, x19
    add x1, sp, #16
    bl SYM(policy_load_quiet)
    cbnz x0, 1f
    ldr x0, [sp, #16]
    cbz x0, 8f
    bl SYM(policy_warn_unknown)
    b 8f
1:  cmp x0, #1
    b.ne 7f
    mov x0, x19
    bl SYM(policy_setup_compat)
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #32
    ret

// int64_t setup_prefix_error(void): the status of `br`'s error about the prefix of the settings, which can't be used. 0 or less if there is none to say
FN(setup_prefix_error)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    ADDR x9, SYM(g_setup_cfg)
    ldrb w10, [x9, #SC_PREFIX_UNUSABLE]
    cmp w10, #1
    mov x0, #NOT_MINE
    b.ne 9f
    ldp x0, x1, [x9, #SC_ISSUE_PFX_P]
    add x2, sp, #16
    bl SYM(err_debug_quote)
    ADDR x0, err_pfx_pre
    mov x1, #err_pfx_pre_len
    ldp x2, x3, [sp, #16]
    add x4, sp, #32
    bl s_cat2
    ldp x0, x1, [sp, #32]
    ADDR x2, err_pfx_suf
    mov x3, #err_pfx_suf_len
    add x4, sp, #48
    bl s_cat2
    ldp x0, x1, [sp, #48]
    bl SYM(error_config)
9:  ldp x29, x30, [sp], #64
    ret
END(setup_prefix_error)

// int64_t setup_config_said(SETUP *): behind a quiet opening that failed, or gave a prefix that can't be used: NOT_MINE, with `br`'s error kept if it is what
// the settings say that stops the command
FN(setup_config_said)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    bl SYM(setup_config_stops)
    cbz x0, 1f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, 1f
    ldr x0, [sp, #16]
    bl SYM(setup_open_fault)
1:  mov x0, #NOT_MINE
    ldp x29, x30, [sp], #32
    ret
END(setup_config_said)

// uint64_t setup_config_stops(void): not 0 if the settings, or the place or the name of issues.jsonl, are what stops the command
FN(setup_config_stops)
    ADDR x9, SYM(g_setup_cfg)
    ldrb w0, [x9, #SC_PREFIX_UNUSABLE]
    ldrb w11, [x9, #SC_JSONL_OUTSIDE]
    orr w0, w0, w11
    ldrb w11, [x9, #SC_JSONL_NAME]
    and w11, w11, #JN_THERE
    orr w0, w0, w11
    ret
END(setup_config_stops)

// s_in_list(x9 = commands, 255 at the end; x21 the command) -> x9 = 1 if it is one of them (leaf; uses x10)
s_in_list:
    ldrb w10, [x9], #1
    cmp w10, #255
    b.eq 1f
    cmp w10, w21
    b.ne s_in_list
    mov x9, #1
    ret
1:  mov x9, #0
    ret

// s_follow_link(x0 = STR *path, with a NUL behind it): --db and the settings may name a link that leads to a file. `br` goes on with that file's place
//   x19 path
s_follow_link:
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32]: STR of the place. [sp, #48]: what the path itself is
    mov x19, x0
    mov x0, #AT_FDCWD
    ldr x1, [x19]
    add x2, sp, #48
    bl SYM(sys_statat)
    cbnz x0, 9f
    add x9, sp, #48
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFLNK
    b.ne 9f
    ldr x0, [x19]
    add x1, sp, #32
    bl SYM(path_real)
    cbnz x0, 9f                     // a link to nothing stays
    ldp x9, x10, [sp, #32]
    stp x9, x10, [x19]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret

// s_db_shut(x0 = STR *out; x19 SETUP *, x20 the settings, x21 the command, x22 the flags) -> 1 with br's words if this command takes the locks, and beads.db
// can't be opened to be written. The commands that aren't in the lists are asked in file_setup_fault
s_db_shut:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    ldr x9, [x20, #SC_OVERRIDE_DIR] // `br` asks this when it starts, for the command's own tracker only
    cbnz x9, 8f
    ldrb w9, [x20, #SC_DB_EXISTS]
    cbz w9, 8f
    cmp x21, #CMD_SYNC
    b.ne 2f
    bl s_sync_kind
    cmp x0, #SK_MERGE
    b.eq 5f
    cmp x0, #SK_RECONCILE
    b.eq 5f
    b 8f
2:  ADDR x9, s_locks_to_change
    bl s_in_list
    cbnz x9, 5f
    tbnz x22, #1, 8f                // F_NO_DB
    ldrb w9, [x20, #SC_DB_BAD]      // one that can't even be read is gone around, with a warning
    cbnz w9, 8f
    ADDR x9, s_locks_to_read
    bl s_in_list
    cbz x9, 8f
    mov x0, x21
    bl s_cmd_is_pure_read
    cbnz x0, 8f
5:  cmp x21, #CMD_WHERE
    b.eq 6f
    cmp x21, #CMD_INFO
    b.ne 7f
6:  mov x0, x19                     // these two don't come as far as this lock
    bl SYM(file_look_goes_on)
    cbnz x0, 8f
7:  mov x0, x19
    ldr x1, [sp, #16]
    bl SYM(file_db_shut)
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #32
    ret

// s_db_unasked(x19 SETUP *, x21 the command, x22 the flags) -> x9 = 1 if it doesn't matter to this command what stands in the place of beads.db
s_db_unasked:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    ADDR x9, s_no_db_asked
    bl s_in_list
    cbnz x9, 9f
    cmp x21, #CMD_SYNC
    b.ne 1f
    bl s_sync_kind
    cmp x0, #SK_WITNESS
    b.eq 2f
    b 8f
1:  tbnz x22, #1, 15f               // F_NO_DB
    cmp x21, #CMD_INFO              // these two warn, and go on without one that may not be read
    b.eq 11f
    cmp x21, #CMD_WHERE
    b.ne 8f
11: mov x0, x19
    mov x1, #0
    bl SYM(file_db_unreadable)
    mov x9, x0
    b 9f
15: ADDR x9, s_no_db_read
    bl s_in_list
    cbz x9, 9f
    ldr x0, [x19, #SU_DB]           // one that nobody may read is ignored, too
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    mov x9, #1
    cmn x0, #E_ACCES
    b.eq 9f
    tbnz x0, #63, 2f
    bl SYM(sys_close)
2:  mov x0, x19                     // a plain file that is shut is another matter
    add x1, sp, #16
    bl SYM(file_check_db_leaf_err)
    mov x9, x0
    b 9f
8:  mov x9, #0
9:  ldp x29, x30, [sp], #32
    ret

// s_jsonl_unasked(x0 = 1 for a folder; x20 the settings, x21 the command, x22 the flags) -> x9 = 1 if it doesn't matter what stands in its place
s_jsonl_unasked:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, s_never_reads
    bl s_in_list
    cbnz x9, 9f
    cbz x0, 1f
    ADDR x9, s_no_file
    bl s_in_list
    tbz x22, #1, 9f
    cmp x21, #CMD_AUDIT_SUMMARY     // with --no-db it is all there is
    b.ne 9f
    mov x9, #0
    b 9f
1:  cmp x21, #CMD_CONFIG_DELETE     // a link: only the database matters, if there is one, and with --no-db nothing
    b.ne 9f
    ldrb w9, [x20, #SC_DB_EXISTS]
    tbz x22, #1, 9f
    mov x9, #1
9:  ldp x29, x30, [sp], #16
    ret

// s_jsonl_unread(x0 = 1 if issues.jsonl is a folder; x19 SETUP *, x20 the settings, x21 the command, x22 the flags) -> 1 if this command answers from
// the database and doesn't care, -1 beside a database of an older schema: br looks at that first, and says so in words that aren't ported.
// A frame of its own, and only reads its caller's registers
s_jsonl_unread:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    str x23, [sp, #16]
    // [sp, #32]: LINE, [sp, #64]: the database's first 64 bytes, [sp, #128]: 1 for a folder
    str x0, [sp, #128]
    tbz x22, #1, 10f
    mov x0, x21                     // --no-db: a command that only reads has no eye for the database
    bl s_cmd_is_pure_read
    cbnz x0, 8f
10: ldrb w9, [x20, #SC_DB_EXISTS]
    cbz w9, 8f
    ldrb w9, [x20, #SC_DB_BAD]
    cbnz w9, 8f
    ldr x0, [x19, #SU_DB]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x23, x0
    add x1, sp, #64
    mov x2, #64
    bl SYM(sys_read)
    str x0, [sp, #136]
    mov x0, x23
    bl SYM(sys_close)
    ldr x9, [sp, #136]
    cmp x9, #64
    b.ne 13f
    ldr w9, [sp, #(64 + 60)]
    rev w9, w9
    cmp w9, #19
    b.hs 13f
    cbnz w9, 12f
    ldr x9, [sp, #64]               // 0 only counts in a file that begins as a database: "SQLite f"
    movz x10, #0x5153
    movk x10, #0x694c, lsl #16
    movk x10, #0x6574, lsl #32
    movk x10, #0x6620, lsl #48
    cmp x9, x10
    b.ne 13f
12: mov x0, #-1
    b 9f
13: ldr x23, [sp, #128]
    mov x0, x23
    bl s_jsonl_unasked
    cbnz x9, 7f
    tbnz x22, #1, 8f                // F_NO_DB
    ldrb w9, [x20, #SC_NO_AUTO_IMPORT]
    cbz w9, 8f
    ADDR x9, s_unread
1:  ldrb w10, [x9], #1
    cmp w10, #255
    b.eq 2f
    cmp w10, w21
    b.ne 1b
    cbnz x23, 7f
    ADDR x9, s_unread_loud
5:  ldrb w10, [x9], #1
    cmp w10, #255
    b.eq 7f
    cmp w10, w21
    b.ne 5b
    mov x9, #(F_JSON | F_TOON)
    cmp x21, #CMD_BLOCKED           // it asks even if it prints nothing
    b.eq 6f
    mov x9, #(F_JSON | F_TOON | F_QUIET)
6:  tst x22, x9
    b.ne 7f
    ADDR x9, SYM(g_ctx)
    ldr x23, [x9, #CTX_FLAGS]
    mov x0, x21
    add x1, sp, #32
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x23, [x9, #CTX_FLAGS]
    cbnz x0, 14f
    add x0, sp, #32
    mov w1, #OPT_FORMAT
    bl SYM(line_value)
    cbz x0, 8f
    ADDR x1, s_unread_csv
    bl SYM(c_equal)
    cbnz x0, 7f
    b 8f
14: mov x0, #-1
    b 9f
2:  cbz x23, 8f
    ADDR x9, s_unread_folder
3:  ldrb w10, [x9], #1
    cmp w10, #255
    b.eq 4f
    cmp w10, w21
    b.ne 3b
    cmp x21, #CMD_ORPHANS
    b.ne 7f
    mov x0, x21
    bl SYM(setup_cmd_is_write)
    cbz x0, 7f
4:  mov x0, x21                     // a change is made, and br warns that it can't write the file: not ported
    bl SYM(setup_cmd_is_write)
    cbz x0, 8f
    cmp x21, #CMD_SYNC
    b.eq 8f
    mov x0, #-1
    b 9f
7:  mov x0, #1
    b 9f
8:  ldr x0, [sp, #128]
    bl s_jsonl_unasked
    mov x0, x9
9:  ldr x23, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// s_cmd_is_pure_read(x0 = cmd_id or -1): 1 for read commands that use fast-open beside an existing DB
// (matches br main.rs supports_read_only_fast_open && (fixed_ro || supports_auto_import_read_only_probe))
s_cmd_is_pure_read:
    stp x29, x30, [sp, #-(32 + L_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    tbnz x19, #63, 8f
    cmp x19, #CMD_LIST
    b.eq 7f
    cmp x19, #CMD_READY
    b.eq 7f
    cmp x19, #CMD_BLOCKED
    b.eq 7f
    cmp x19, #CMD_SHOW
    b.eq 7f
    cmp x19, #CMD_SEARCH
    b.eq 7f
    cmp x19, #CMD_COUNT
    b.eq 7f
    cmp x19, #CMD_STALE
    b.eq 7f
    cmp x19, #CMD_COMMENTS
    b.eq 7f
    cmp x19, #CMD_COMMENTS_LIST
    b.eq 7f
    cmp x19, #CMD_DEP_LIST
    b.eq 7f
    cmp x19, #CMD_DEP_TREE
    b.eq 7f
    cmp x19, #CMD_DEP_CYCLES
    b.eq 7f
    cmp x19, #CMD_GRAPH
    b.eq 7f
    cmp x19, #CMD_CHANGELOG
    b.eq 7f
    cmp x19, #CMD_COORDINATION
    b.eq 7f
    cmp x19, #CMD_COORDINATION_STATUS
    b.eq 7f
    cmp x19, #CMD_SCHEDULER
    b.eq 7f
    cmp x19, #CMD_EPIC_STATUS
    b.eq 7f
    cmp x19, #CMD_LABEL_LIST_ALL
    b.eq 7f
    cmp x19, #CMD_QUERY_LIST
    b.eq 7f
    cmp x19, #CMD_QUERY_RUN
    b.eq 7f
    cmp x19, #CMD_LABEL_LIST
    b.eq 1f
    cmp x19, #CMD_LINT
    b.eq 2f
    cmp x19, #CMD_STATS
    b.eq 3f
    cmp x19, #CMD_STATUS
    b.eq 3f
    cmp x19, #CMD_ORPHANS
    b.eq 4f
    b 8f
1:  // CMD_LABEL_LIST: only with no issue arg (even with fixed_ro)
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_FLAGS]
    mov x0, x19
    add x1, sp, #32
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x20, [x9, #CTX_FLAGS]
    cbnz x0, 8f
    ldr w9, [sp, #(32 + L_NWORDS)]
    cbz w9, 7f
    b 8f
2:  // CMD_LINT: fixed_ro || no ids
    bl s_is_fixed_ro
    cbnz x0, 7f
    b 1b
3:  // CMD_STATS / CMD_STATUS: fixed_ro || --no-activity
    bl s_is_fixed_ro
    cbnz x0, 7f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_FLAGS]
    mov x0, x19
    add x1, sp, #32
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x20, [x9, #CTX_FLAGS]
    cbnz x0, 8f
    add x0, sp, #32
    mov w1, #OPT_NO_ACTIVITY
    bl SYM(line_flag)
    cbnz x0, 7f
    b 8f
4:  // CMD_ORPHANS: fixed_ro && !--fix
    bl s_is_fixed_ro
    cbz x0, 8f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_FLAGS]
    mov x0, x19
    add x1, sp, #32
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x20, [x9, #CTX_FLAGS]
    cbnz x0, 8f
    add x0, sp, #32
    mov w1, #OPT_FIX
    bl SYM(line_flag)
    cbz x0, 7f
8:  mov x0, #0
    b 9f
7:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(32 + L_SIZE)
    ret

// s_cmd_rejects_dead_jsonl(x0 = cmd_id or -1):
// 1 for the writing commands that fail beside a dangling issues.jsonl symlink, with a database.
s_cmd_rejects_dead_jsonl:
    tbnz x0, #63, 8f
    cmp x0, #CMD_CREATE
    b.eq 7f
    cmp x0, #CMD_Q
    b.eq 7f
    cmp x0, #CMD_UPDATE
    b.eq 7f
    cmp x0, #CMD_CLOSE
    b.eq 7f
    cmp x0, #CMD_REOPEN
    b.eq 7f
    cmp x0, #CMD_DELETE
    b.eq 7f
    cmp x0, #CMD_DEFER
    b.eq 7f
    cmp x0, #CMD_UNDEFER
    b.eq 7f
    cmp x0, #CMD_COMMENTS_ADD
    b.eq 7f
    cmp x0, #CMD_DEP_ADD
    b.eq 7f
    cmp x0, #CMD_DEP_REMOVE
    b.eq 7f
    cmp x0, #CMD_LABEL_ADD
    b.eq 7f
    cmp x0, #CMD_LABEL_REMOVE
    b.eq 7f
    cmp x0, #CMD_SYNC
    b.eq 7f
8:  mov x0, #0
    ret
7:  mov x0, #1
    ret

// s_env_format_kind(x0 = C string or 0):
// Returns 0 = unset/unknown, 1 = text/plain, 2 = json/toon/csv (non-plain format that changes output).
s_env_format_kind:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    cbz x0, 8f
    mov x19, x0
    bl s_c_len
    mov x1, x0
    mov x0, x19
    bl s_trim_uni_impl
    cbz x1, 8f
    cmp x1, #5
    b.hi 8f
    // Pack lowercased bytes into x3
    mov x3, #0
    mov x4, #0
1:  cmp x4, x1
    b.hs 2f
    ldrb w5, [x0, x4]
    tbnz w5, #7, 8f
    cmp w5, #'A'
    b.lo 11f
    cmp w5, #'Z'
    b.hi 11f
    add w5, w5, #32
11: lsl x6, x4, #3
    lsl x5, x5, x6
    orr x3, x3, x5
    add x4, x4, #1
    b 1b
2:  cmp x1, #3
    b.ne 3f
    movz w4, #0x7363                // "csv"
    movk w4, #0x76, lsl #16
    cmp x3, x4
    b.eq 7f
    b 8f
3:  cmp x1, #4
    b.ne 4f
    movz w4, #0x6574                // "text"
    movk w4, #0x7478, lsl #16
    cmp x3, x4
    b.eq 6f
    movz w4, #0x736A                // "json"
    movk w4, #0x6E6F, lsl #16
    cmp x3, x4
    b.eq 7f
    movz w4, #0x6F74                // "toon"
    movk w4, #0x6E6F, lsl #16
    cmp x3, x4
    b.eq 7f
    b 8f
4:  // len == 5: "plain" = 0x6E69616C70
    movz x4, #0x6C70
    movk x4, #0x6961, lsl #16
    movk x4, #0x6E, lsl #32
    cmp x3, x4
    b.eq 6f
8:  mov x0, #0
    b 9f
6:  mov x0, #1
    b 9f
7:  mov x0, #2
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_db_name_in_dir(x0 = dir_p, x1 = dir_n, x2 = STR *out_name):
// Reads dir/metadata.json "database" if valid non-blank string, else "beads.db".
// Used ONLY by worktree check (before main metadata parse).
s_db_name_in_dir:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x2                     // out
    ADDR x3, mval_beads_db
    mov x4, #8
    stp x3, x4, [x19]
    ADDR x2, str_metadata_json
    mov x3, #13
    add x4, sp, #32                 // path STR
    bl s_path_join
    ldr x0, [sp, #32]
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    add x2, sp, #48                 // file STR
    bl s_map_reg
    cbnz x0, 9f
    // Temporarily save g_setup_cfg meta fields, parse, read SC_META_DB, restore
    ADDR x20, SYM(g_setup_cfg)
    stp xzr, xzr, [x20, #SC_META_DB_P]
    stp xzr, xzr, [x20, #SC_META_JSONL_P]
    strb wzr, [x20, #SC_HAS_RETENTION]
    str xzr, [x20, #SC_RETENTION_DAYS]
    ldp x0, x1, [sp, #48]
    bl s_take_metadata
    cbnz x0, 8f
    ldp x0, x1, [x20, #SC_META_DB_P]
    cbz x0, 8f
    stp x0, x1, [x19]
8:  stp xzr, xzr, [x20, #SC_META_DB_P]
    stp xzr, xzr, [x20, #SC_META_JSONL_P]
    strb wzr, [x20, #SC_HAS_RETENTION]
    str xzr, [x20, #SC_RETENTION_DAYS]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// s_stat_is_reg_follow(x0 = path): 1 if sys_stat succeeds and S_IFREG, else 0
s_stat_is_reg_follow:
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    add x1, sp, #32
    bl SYM(sys_stat)
    tbnz x0, #63, 8f
    add x9, sp, #32
    LOAD_MODE w2, x9
    and w2, w2, #S_IFMT
    cmp w2, #S_IFREG
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret

// s_say_who(x0 = g_setup_cfg*, x1 = the database's path as it was given)
s_say_who:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    add x19, x0, #SC_WHO
    mov x20, x1
    mov x0, x20
    bl s_c_len
    mov x3, x0
    mov x2, x20
    ADDR x0, su_who_db
    mov x1, #su_who_db_len
    mov x4, x19
    bl s_cat2
    ldp x0, x1, [x19]
    ADDR x2, su_who_end
    mov x3, #1
    mov x4, x19
    bl s_cat2
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_env_db(x0 = g_setup_cfg*) -> the first of BD_DB, BD_DATABASE and BEADS_DB that isn't empty, or 0. Blanks count as a path (leaf)
s_env_db:
    mov x1, x0
    ldr x0, [x1, #SC_ENV_BD_DB]
    cbz x0, 1f
    ldrb w2, [x0]
    cbnz w2, 9f
1:  ldr x0, [x1, #SC_ENV_BD_DATABASE]
    cbz x0, 2f
    ldrb w2, [x0]
    cbnz w2, 9f
2:  ldr x0, [x1, #SC_ENV_BEADS_DB]
    cbz x0, 9f
    ldrb w2, [x0]
    cbnz w2, 9f
    mov x0, #0
9:  ret

// s_discover_env_beads_for_cli_db(x0 = g_setup_cfg*, x1 = STR *out_dir):
// Matches dbpath.rt::env_beads_dir_from_db + env_beads_dir.
// Returns 1 found (*out_dir, SC_DIR_DEV/INO/MODE filled), 0 none (fall through to walk), -1 error!
s_discover_env_beads_for_cli_db:
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // cfg
    mov x20, x1                     // out_dir
    // 1. First non-empty of BD_DB, BD_DATABASE, BEADS_DB
    mov x0, x19
    bl s_env_db
    cbz x0, 2f
    mov x21, x0
    bl s_c_len
    mov x1, x0
    mov x0, x21
    add x2, sp, #64                 // derived STR
    bl s_beads_dir_of
    cbz x0, 2f                      // no .beads/_beads component -> fall through to BEADS_DIR!
    // Must not be _beads, must not be symlink, must not have redirect, must be valid .beads
    mov x0, #AT_FDCWD
    ldr x1, [sp, #64]
    add x2, sp, #112
    bl SYM(sys_statat)
    tbnz x0, #63, 9f
    add x9, sp, #112
    LOAD_MODE w2, x9
    and w2, w2, #S_IFMT
    cmp w2, #S_IFDIR
    b.ne 9f
    ldp x0, x1, [sp, #64]
    ADDR x2, str_redirect
    mov x3, #8
    add x4, sp, #80
    bl s_path_join
    mov x0, #AT_FDCWD
    ldr x1, [sp, #80]
    add x2, sp, #112
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.ne 9f
    ldp x0, x1, [sp, #64]
    mov x2, x20
    add x3, x19, #SC_DIR_DEV
    add x4, x19, #SC_DIR_INO
    add x5, x19, #SC_DIR_MODE
    mov w6, #0                      // allow_under = 0
    bl s_check_beads_dir_valid
    cbz x0, 9f
    b 7f
    b 10f

2:  // 2. BEADS_DIR, if there is more in it than blanks. They belong to the path
    ldr x21, [x19, #SC_ENV_BEADS_DIR]
    cbz x21, 8f
    mov x0, x21
    bl s_c_len
    mov x1, x0
    mov x0, x21
    bl s_trim_uni_impl
    cbz x1, 8f
    mov x0, x21
    bl s_c_len
    mov x1, x0
    mov x0, x21
    bl s_dup_z
    stp x0, x1, [sp, #64]
    mov x0, #AT_FDCWD
    ldr x1, [sp, #64]
    add x2, sp, #112
    bl SYM(sys_statat)
    tbnz x0, #63, 9f
    add x9, sp, #112
    LOAD_MODE w2, x9
    and w2, w2, #S_IFMT
    cmp w2, #S_IFDIR
    b.ne 9f
    ldp x0, x1, [sp, #64]
    ADDR x2, str_redirect
    mov x3, #8
    add x4, sp, #80
    bl s_path_join
    mov x0, #AT_FDCWD
    ldr x1, [sp, #80]
    add x2, sp, #112
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.ne 9f
    ldp x0, x1, [sp, #64]
    mov x2, x20
    add x3, x19, #SC_DIR_DEV
    add x4, x19, #SC_DIR_INO
    add x5, x19, #SC_DIR_MODE
    mov w6, #0
    bl s_check_beads_dir_valid
    cbz x0, 9f
7:  ldp x0, x1, [sp, #64]
    stp x0, x1, [x19, #SC_SOURCE_P]
    mov w0, #1
    strb w0, [x19, #SC_SOURCE_NAMED]
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret

// The commands for which `br` opens the database before it looks at their words. (sync does it for itself. where, info, config, doctor, history,
// vcs-status, agents and schema don't.)
RODATA
s_opens_storage:
    .byte CMD_BLOCKED, CMD_CHANGELOG, CMD_CLOSE, CMD_COMMENTS, CMD_COUNT, CMD_CREATE, CMD_DEFER, CMD_DELETE, CMD_GRAPH, CMD_LINT, CMD_LIST
    .byte CMD_ORPHANS, CMD_Q, CMD_READY, CMD_REOPEN, CMD_SCHEDULER, CMD_SEARCH, CMD_SHOW, CMD_STALE, CMD_STATS, CMD_STATUS, CMD_UNDEFER
    .byte CMD_UPDATE, CMD_AUDIT_LOG, CMD_AUDIT_SUMMARY, CMD_CAPACITY_EXEMPTIONS, CMD_COMMENTS_ADD, CMD_COMMENTS_LIST, CMD_COORDINATION_STATUS
    .byte CMD_DEP_ADD, CMD_DEP_IMPORT, CMD_DEP_REMOVE, CMD_DEP_LIST, CMD_DEP_TREE, CMD_DEP_CYCLES, CMD_EPIC_STATUS, CMD_EPIC_CLOSE_ELIGIBLE
    .byte CMD_GATE_LIST, CMD_GATE_REPORT, CMD_LABEL_ADD, CMD_LABEL_REMOVE, CMD_LABEL_LIST, CMD_LABEL_LIST_ALL, CMD_LABEL_RENAME
    .byte CMD_QUERY_SAVE, CMD_QUERY_RUN, CMD_QUERY_LIST, CMD_QUERY_DELETE, 0xff
s_write_cmds:
    .byte CMD_CREATE, CMD_Q, CMD_UPDATE, CMD_CLOSE, CMD_REOPEN, CMD_DEFER, CMD_UNDEFER, CMD_DELETE
    .byte CMD_COMMENTS_ADD, CMD_DEP_ADD, CMD_DEP_REMOVE, CMD_DEP_IMPORT
    .byte CMD_LABEL_ADD, CMD_LABEL_REMOVE, CMD_LABEL_RENAME
    .byte CMD_EPIC_CLOSE_ELIGIBLE, CMD_GATE_REPORT, CMD_QUERY_SAVE, CMD_QUERY_DELETE, 0xff
TEXT

// void setup_opened_says(const STR *path, STR *out): what br says of a path that it opened to read and that is no file: "Opened fd for <external-path sha256=..> .."
FN(setup_opened_says)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32], [sp, #48]: STR
    mov x19, x1
    ldp x0, x1, [x0]
    ADDR x2, s_role_ext_path
    add x3, sp, #32
    bl s_desc_path
    ADDR x0, err_opened_pre
    mov x1, #err_opened_pre_len
    ldp x2, x3, [sp, #32]
    add x4, sp, #48
    bl s_cat2
    ldp x0, x1, [sp, #48]
    ADDR x2, err_opened_end
    mov x3, #err_opened_end_len
    mov x4, x19
    bl s_cat2
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(setup_opened_says)

// void setup_gone_says(const STR *path, STR *out): what br says of an issues.jsonl that it needs and that isn't there
FN(setup_gone_says)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32], [sp, #48]: STR
    mov x19, x1
    ldp x0, x1, [x0]
    ADDR x2, s_role_ext_path
    add x3, sp, #32
    bl s_desc_path
    ADDR x0, err_gone_pre
    mov x1, #err_gone_pre_len
    ldp x2, x3, [sp, #32]
    add x4, sp, #48
    bl s_cat2
    ldp x0, x1, [sp, #48]
    ADDR x2, err_gone_end
    mov x3, #err_gone_end_len
    mov x4, x19
    bl s_cat2
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(setup_gone_says)

TEXT_LIT err_gone_pre, "JSONL source "
TEXT_LIT err_gone_end, " does not exist"

// s_desc_path(x0 = p, x1 = n, x2 = role_cstr, x3 = STR *out): formats "<role sha256=HEX64>" into arena.
s_desc_path:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]: digest32, [sp, #80..143]: hex64
    mov x19, x2                     // role_cstr
    mov x20, x3                     // out STR*
    add x2, sp, #48
    bl SYM(sha256)
    add x0, sp, #48
    add x1, sp, #80
    bl SYM(hex32)
    mov x0, x19
    bl s_c_len
    mov x21, x0                     // role_len
    add x22, x21, #74               // '<' + role + " sha256=" (8) + 64 + '>'
    add x0, x22, #1
    bl SYM(arena_alloc)
    mov x9, x0                      // write cursor
    mov w10, #'<'
    strb w10, [x9], #1
    mov x11, #0
1:  cmp x11, x21
    b.hs 2f
    ldrb w10, [x19, x11]
    strb w10, [x9], #1
    add x11, x11, #1
    b 1b
2:  ADDR x12, s_desc_mid
    mov x11, #0
3:  mov x13, #s_desc_mid_len
    cmp x11, x13
    b.hs 4f
    ldrb w10, [x12, x11]
    strb w10, [x9], #1
    add x11, x11, #1
    b 3b
4:  add x12, sp, #80
    mov x11, #0
5:  cmp x11, #64
    b.hs 6f
    ldrb w10, [x12, x11]
    strb w10, [x9], #1
    add x11, x11, #1
    b 5b
6:  mov w10, #'>'
    strb w10, [x9], #1
    strb wzr, [x9]
    stp x0, x22, [x20]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// s_touch_hold(x0 = SETUP *su, x1 = uint64_t kind): acquires and releases lock set `kind` via file.S::hold_take/hold_drop.
// Returns 0 on success, non-zero on error.
s_touch_hold:
    sub sp, sp, #(32 + H_SIZE_LOCAL)
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    add x2, sp, #32                 // HOLD on stack (128B)
    bl SYM(hold_take)
    cbnz x0, 9f
    add x0, sp, #32
    bl SYM(hold_drop)
    mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + H_SIZE_LOCAL)
    ret

// s_db_header_ver(x0 = db_path_cstr): user_version (0..0xffffffff) if valid SQLite header, else -1.
s_db_header_ver:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..95]: 64-byte SQLite header buf
    cbz x0, 8f
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x19, x0                     // fd
    add x1, sp, #32
    mov x2, #64
    bl SYM(sys_read)
    mov x20, x0
    mov x0, x19
    bl SYM(sys_close)
    cmp x20, #64
    b.lt 8f
    add x0, sp, #32
    mov x1, #16
    ADDR x2, s_sqlite_magic
    mov x3, #16
    bl s_memeq
    cbz x0, 8f
    ldrb w9, [sp, #92]
    ldrb w10, [sp, #93]
    ldrb w11, [sp, #94]
    ldrb w12, [sp, #95]
    lsl w9, w9, #24
    orr w9, w9, w10, lsl #16
    orr w9, w9, w11, lsl #8
    orr w9, w9, w12
    mov w0, w9
    b 9f
8:  mov x0, #-1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// s_db_is_aged(x0 = db_path_cstr): 1 if that is a SQLite database of a version before 19, else 0.
s_db_is_aged:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl s_db_header_ver
    cmp x0, #19                     // -1 is above every version
    cset x0, lo
    ldp x29, x30, [sp], #16
    ret

RODATA
s_shut_reads:       // those that change nothing, but take the locks for it
    .byte CMD_STATS, CMD_STATUS, CMD_AUDIT_LOG, CMD_LABEL_LIST, CMD_WHERE, CMD_INFO, CMD_CONFIG_GET, CMD_CONFIG_LIST, 255
TEXT
.p2align 2

// s_check_dirs_ok(x0 = SETUP *su, x1 = cmd_id): 0 if .beads & DB parent dir writable and sidecars/locks clean, else 1.
s_check_dirs_ok:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x1, [sp, #48]               // the command
    mov x19, x0                     // su
    ADDR x20, SYM(g_setup_cfg)      // cfg
    mov x22, #1                     // look at the files beside the database
    ldr w0, [x19, #SU_HAS_DB]
    cbnz w0, 11f
    cmp x1, #CMD_WHERE              // these two never make a database: what an old one has left is only named
    csel x22, xzr, x22, eq
    cmp x1, #CMD_INFO
    csel x22, xzr, x22, eq
11: cmp x1, #CMD_SYNC
    b.ne 12f
    ldr w0, [x19, #SU_HAS_DB]
    cbz w0, 20f                     // sync with missing DB: check locks + transition + safe orphans if jsonl
    bl s_sync_argv_mode
    cmp x0, #2                      // sync --status alone beside DB: ONLY openers unless fast-open disabled!
    b.ne 115f
    mov x21, #(8 | 128 | 256)       // openers + is_read_only + sync --status fast-open (-wal symlink allowed)
    ldrb w0, [x20, #SC_FAST_OPEN_DISABLED]
    cbz w0, 3f
    mov x21, #10                    // BR_DISABLE_READ_ONLY_FAST_OPEN=1 -> takes .write.lock + .br-db-write-* + openers
    b 3f
115: mov x21, #11                   // sync --flush-only / import / other beside DB: no .sync.lock; check .br_recovery + .transition.lock if aged
    ldr x0, [x19, #SU_DB]
    bl s_db_is_aged
    cbz x0, 3f
    mov x21, #31
    b 3f
12: mov x0, x1                      // cmd_id
    bl s_cmd_is_pure_read
    cbnz x0, 1f
    ldr w0, [x19, #SU_HAS_DB]
    cbz w0, 2f                      // write with missing DB: check transition iff SU_HAS_JSONL
    ldr x0, [x19, #SU_DB]
    bl s_db_header_ver
    mov x21, #(512 | 8 | 2)         // beside a v19 database: write/db-write + openers. .br-jsonl-write-* comes later, as AUTO_FLUSH_FAILED
    cmp x0, #19
    b.eq 3f
    mov x21, #11                    // another version: jsonl-write + write/db-write + openers
    tbnz x0, #63, 3f
    cmp x0, #19
    b.hs 3f
    mov x21, #31                    // an aged one is made anew: .br_recovery + .transition.lock
    b 3f
1:  ldr w0, [x19, #SU_HAS_DB]
    cbz w0, 2f
    mov x21, #(8 | 128)             // openers + is_read_only
    ldrb w0, [x20, #SC_FAST_OPEN_DISABLED]
    cbz w0, 15f
    mov x21, #10                    // write.lock/db-write + openers (non-transition)
15: ldr x0, [x19, #SU_DB]
    bl s_db_is_aged
    cbz x0, 16f
    bic x21, x21, #128              // an old one is rebuilt before it is read: that isn't only a read
    orr x21, x21, #16               // aged DB read may rebuild -> check .transition.lock (fallback to --no-db in file_setup_fault)
    b 3f
16: tbz x21, #7, 3f                 // observational_startup: read_only_fast_open (bit 7) && --no-auto-import && --no-auto-flush
    bl s_is_fixed_ro
    cbz x0, 3f
    orr x21, x21, #256              // follow -wal symlink (main.rs:124 skips schema_migration symlink check)
    b 3f
20: mov x21, #11                    // CMD_SYNC with missing DB without JSONL
    ldr w0, [x19, #SU_HAS_JSONL]
    cbz w0, 3f
    mov x21, #(31 | 32 | 64)        // CMD_SYNC with missing DB + JSONL: allow safe orphans (rebuilt into .br_recovery/*.bak)
    b 3f
2:  mov x21, #(10 | 64)             // missing DB without JSONL: write.lock/db-write + openers + allow safe orphans (NO jsonl-write, NO transition!)
    ldr w0, [x19, #SU_HAS_JSONL]
    cbz w0, 3f
    mov x21, #(31 | 32 | 64)        // missing DB with JSONL: jsonl-write + write/db-write + .br_recovery + openers + transition + has_jsonl + safe orphans
3:  ldr w0, [x20, #SC_DIR_MODE]
    tst w0, #S_IWUSR
    b.eq 32f
    ldr w0, [x20, #SC_DB_PAR_MODE]
    tst w0, #S_IWUSR
    b.ne 35f
32: ldr w0, [x19, #SU_HAS_DB]       // nobody may write in it: a command that only reads still can, where nothing has to be made
    cbz w0, 9f
    ldr x0, [x19, #SU_DB]
    bl s_db_header_ver
    cmp x0, #19
    b.ne 9f
    mov x1, #0
    tbnz w21, #7, 34f               // it takes only the lease
    ldr x0, [sp, #48]
    ADDR x9, s_shut_reads
33: ldrb w10, [x9], #1
    cmp w10, #255
    b.eq 9f
    cmp x10, x0
    b.ne 33b
    mov x1, #1
34: mov x0, x19
    bl SYM(file_shut_reads)
    cbz x0, 9f
35:
    ldp x0, x1, [x20, #SC_DIR_DEV]
    ldp x2, x3, [x20, #SC_DB_PAR_DEV]
    cmp x0, x2
    b.ne 4f
    cmp x1, x3
    b.ne 4f
    ldr x0, [x19, #SU_DIR]
    ldp x1, x2, [x20, #SC_DB_FILE_P]
    cmp x22, #0
    csel x2, xzr, x2, eq
    ldr w3, [x20, #SC_DB_MODE]
    ldr w4, [x20, #SC_DB_GID]
    mov w5, w21
    bl s_beside_dir
    cbnz x0, 9f
    b 8f
4:  ldr x0, [x19, #SU_DIR]
    mov x1, #0
    mov x2, #0
    mov w3, #0
    mov w4, #0
    mov w5, w21
    bl s_beside_dir
    cbnz x0, 9f
    ldr x0, [x20, #SC_DB_PARENT_P]
    ldp x1, x2, [x20, #SC_DB_FILE_P]
    cmp x22, #0
    csel x2, xzr, x2, eq
    ldr w3, [x20, #SC_DB_MODE]
    ldr w4, [x20, #SC_DB_GID]
    and w5, w21, #(32 | 64 | 128 | 256)
    bl s_beside_dir
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// s_jn_words(x0 = STR *out; x19 = SETUP, x20 = the settings, x21 = the command) -> 0, or NOT_MINE: what is wrong with the name of issues.jsonl (SC_JSONL_NAME), as
// `br` says it behind "Configuration error: "
.p2align 2
s_jn_words:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x23, [sp, #16]
    // [sp, #32], [sp, #48]: STR
    mov x23, x0
    ldrb w9, [x20, #SC_JSONL_NAME]
    tbnz w9, #6, 26f                // JN_DOTS
    ldp x0, x1, [x19, #SU_JSONL]
    ldrb w9, [x0]
    CMP_ABS x0, w9
    b.eq 22f                        // as it is spelled
    mov x0, x19                     // else `br` says the whole path
    add x1, sp, #32
    bl s_canon_jsonl_path
    cbnz x0, 8f
    ldp x0, x1, [sp, #32]
22: stp x0, x1, [sp, #32]
    bl s_has_git_comp
    cbnz x0, 29f
    ldp x0, x1, [sp, #32]
    cmp x21, #CMD_SYNC
    cset x2, eq
    ldrb w9, [x20, #SC_JSONL_NAME]
    tbz w9, #2, 221f                // JN_ODD: `sync` takes such an ending, and what comes behind it doesn't
    mov x2, #0
221: mov x3, x23
    bl s_name_words
    cbnz x0, 8f
    b 7f
29: ADDR x0, su_name_path           // a git folder comes before all else
    mov x1, #su_name_path_len
    ldp x2, x3, [sp, #32]
    add x4, sp, #48
    bl s_cat2
    ldp x0, x1, [sp, #48]
    ADDR x2, su_xj_git
    mov x3, #su_xj_git_len
    mov x4, x23
    bl s_cat2
    b 7f
26: ldp x0, x1, [x20, #SC_JSONL_RAW]
    stp x0, x1, [sp, #32]
    bl s_has_git_comp
    cbnz x0, 29b
    cmp x21, #CMD_SYNC              // it asks for the name's end first
    b.ne 27f
    ldp x0, x1, [x20, #SC_JSONL_RAW]
    bl s_jsonl_name_kind
    tbnz w0, #4, 8f                 // JN_ODD_ALL
    tbz w0, #1, 27f                 // JN_SYNC
    ADDR x0, su_name_sync
    mov x1, #su_name_sync_len
    ldp x2, x3, [x20, #SC_JSONL_RAW]
    mov x4, x23
    bl s_cat2
    b 7f
27: ldrb w9, [x20, #SC_JSONL_NAME]
    tbz w9, #7, 28f                 // JN_INSIDE
    ldp x0, x1, [x20, #SC_JSONL_RAW]
    bl s_jsonl_name_kind
    tbnz w0, #4, 8f                 // JN_ODD_ALL
    tbz w0, #0, 271f                // JN_BAD: an ending that nobody may use comes before the dots, with the path without them
    ldp x0, x1, [x19, #SU_JSONL]
    stp x0, x1, [sp, #32]
    mov x2, #0
    b 221b
271: ldp x0, x1, [x20, #SC_JSONL_RAW]
    ADDR x2, s_role_ext_path
    add x3, sp, #32
    bl s_desc_path
    ldp x0, x1, [sp, #32]
    ADDR x2, su_name_dots + 1
    mov x3, #(su_name_dots_len - 1)
    mov x4, x23
    bl s_cat2
    b 7f
28: ADDR x0, su_name_path
    mov x1, #su_name_path_len
    ldp x2, x3, [x20, #SC_JSONL_RAW]
    add x4, sp, #32
    bl s_cat2
    ldp x0, x1, [sp, #32]
    ADDR x2, su_name_dots
    mov x3, #su_name_dots_len
    mov x4, x23
    bl s_cat2
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x23, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// s_jsonl_gone_words(x0 = const SETUP *, x1 = const STR *: the tracker's folder as the system knows it, x2 = STR *out): what `sync` says, behind "Configuration error: ",
// where the folder of issues.jsonl isn't there. 0, or NOT_MINE
s_jsonl_gone_words:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32]: STR
    mov x19, x2
    ldp x9, x10, [x0, #SU_JSONL]
    ldp x11, x12, [x0, #SU_DIR]
    ldrb w13, [x9]
    CMP_ABS x9, w13
    b.eq 3f
    mov x14, #0                     // it begins with the folder as it is spelled
1:  cmp x14, x12
    b.hs 2f
    ldrb w13, [x9, x14]
    ldrb w15, [x11, x14]
    cmp w13, w15
    b.ne 8f
    add x14, x14, #1
    cmp x14, x10
    b.lo 1b
    b 8f
2:  add x2, x9, x12
    sub x3, x10, x12
    ldp x0, x1, [x1]
    add x4, sp, #32
    bl s_cat2
    b 4f
3:  stp x9, x10, [sp, #32]
4:  ldp x0, x1, [sp, #32]
    mov x2, x19
    bl s_db_gone_words
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t setup_jsonl_gone(const SETUP *setup, const STR *folder): the same as an error: 7, or NOT_MINE
FN(setup_jsonl_gone)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    // [sp, #16]: STR
    add x2, sp, #16
    bl s_jsonl_gone_words
    cbnz x0, 9f
    ldp x0, x1, [sp, #16]
    bl SYM(error_config)
9:  ldp x29, x30, [sp], #32
    ret
END(setup_jsonl_gone)

// uint64_t setup_jsonl_spelled(STR *out): 1 if metadata.json has a name with ".." for issues.jsonl: the whole path as it is spelled there, which `br` tells. Else 0
FN(setup_jsonl_spelled)
    ADDR x9, SYM(g_setup_cfg)
    ldrb w10, [x9, #SC_JSONL_NAME]
    ubfx w1, w10, #6, #1            // JN_DOTS
    cbz w1, 1f
    ldp x10, x11, [x9, #SC_JSONL_RAW]
    stp x10, x11, [x0]
1:  mov w0, w1
    ret
END(setup_jsonl_spelled)

// uint64_t setup_jsonl_usual(void): 1 if nothing names the JSONL file, or as issues.jsonl
FN(setup_jsonl_usual)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_setup_cfg)
    ldr x10, [x9, #SC_ENV_BEADS_JSONL]
    cbnz x10, 8f
    ldp x0, x1, [x9, #SC_META_JSONL_P]
    cbz x0, 7f
    cbz x1, 7f
    cmp x1, #12
    b.ne 8f
    ADDR x1, mval_issues_jsonl
    mov x2, #12
    bl SYM(k_equal)
    b 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret
END(setup_jsonl_usual)

// int64_t setup_name_end(const uint8_t *path, uint64_t n, STR *extension): 0 if br's `sync` lets a file have such a name, 1 if not, and what stands behind its
// last point ("none" without one). NOT_MINE for those in .tmp
FN(setup_name_end)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl s_jsonl_name_kind
    tbnz w0, #4, 8f                 // JN_ODD_ALL
    tbz w0, #0, 7f                  // JN_BAD
    add x2, x19, x20
    mov x0, x2
5:  cmp x0, x19
    b.eq 55f
    sub x0, x0, #1
    ldrb w9, [x0]
    CMP_SEP w9
    b.eq 55f
    cmp w9, #'.'
    b.ne 5b
    cmp x0, x19
    b.eq 55f
    sub x3, x0, #1
    ldrb w9, [x3]
    CMP_SEP w9
    b.eq 55f
    add x0, x0, #1
    sub x1, x2, x0
    b 6f
55: ADDR x0, su_name_none
    mov x1, #su_name_none_len
6:  stp x0, x1, [x21]
    mov x0, #1
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(setup_name_end)

// int64_t setup_name_words(const uint8_t *path, uint64_t n, STR *out): br's words for such a name. 0, or NOT_MINE
FN(setup_name_words)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x3, x2
    mov x2, #0
    bl s_name_words
    cmp x0, #0
    csetm x0, ne
    ldp x29, x30, [sp], #16
    ret
END(setup_name_words)

// uint64_t setup_path_in_git(const uint8_t *path, uint64_t n): 1 if one of its components is ".git"
FN(setup_path_in_git)
    b s_has_git_comp
END(setup_path_in_git)

// void setup_external_path(const uint8_t *path, uint64_t n, STR *out): "<external-path sha256=..>", as `br` names a file outside of a tracker's folder
FN(setup_external_path)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x3, x2
    ADDR x2, s_role_ext_path
    bl s_desc_path
    ldp x29, x30, [sp], #16
    ret
END(setup_external_path)

// int64_t setup_export_refused(const SETUP *setup, STR *out): 1 if the change may be made, but `br` then refuses to write issues.jsonl for its place or its name, and
// why. 0 if it doesn't, NOT_MINE if the words aren't known
FN(setup_export_refused)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48], [sp, #64]: STR
    mov x19, x0
    mov x22, x1
    ADDR x20, SYM(g_setup_cfg)
    ldrb w9, [x20, #SC_JSONL_REFUSED]
    mov x0, #0
    cbz w9, 9f
    cmp w9, #1
    b.ne 2f
    ldp x0, x1, [x19, #SU_JSONL]    // outside of the tracker's folder
    ADDR x2, s_role_ext_path
    add x3, sp, #48
    bl s_desc_path
    ldp x0, x1, [sp, #48]
    ADDR x2, err_outside_beads
    mov x3, #err_outside_beads_len
    add x4, sp, #48
    bl s_cat2
    b 3f
2:  bl SYM(line_cmd_id)
    mov x21, x0
    add x0, sp, #48
    bl s_jn_words
    cbnz x0, 9f
3:  ADDR x0, su_cfg_error
    mov x1, #su_cfg_error_len
    ldp x2, x3, [sp, #48]
    mov x4, x22
    bl s_cat2
    mov x0, #1
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(setup_export_refused)

// s_canon_jsonl_path(x0 = SETUP *su, x1 = STR *out): canonicalizes parent dir of SU_JSONL + "/" + leaf. 0 ok, -1 err.
s_canon_jsonl_path:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldp x0, x1, [x19, #SU_JSONL]
    add x2, sp, #32                 // parent STR
    add x3, sp, #48                 // leaf STR
    bl s_split_parent_file
    cbz x0, 9f
    ldp x0, x1, [sp, #32]
    cbnz x1, 1f
    ADDR x0, str_dot
    mov x1, #1
    b 2f
1:  bl s_dup_z
2:  str x0, [sp, #80]
    add x1, sp, #64                 // canon_par STR
    bl SYM(policy_canonical_path)
    cbz x0, 3f
    ldr x0, [sp, #80]               // a folder that nobody may enter
    add x1, sp, #64
    bl SYM(path_real)
    cbnz x0, 9f
3:  ldp x0, x1, [sp, #64]
    ldp x2, x3, [sp, #48]
    mov x4, x20
    bl s_path_join
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// int64_t setup_open(SETUP *out):
// Legacy entry point: runs s_setup_open_impl(out, 1) (emitting exact br errors via fault_keep) and policy_setup_compat.
FN(setup_open)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x1, #1
    mov x2, #0
    bl s_setup_open_impl
    cbnz x0, 9f
    ldp x9, x10, [x19, #SU_DIR]
    ADDR x11, SYM(g_sync)           // commit.S
    stp x9, x10, [x11]
    mov x0, x19
    bl SYM(policy_setup_compat)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(setup_open)

// int64_t setup_open_base(SETUP *out):
// Discovers tracker (.beads/_beads/--db/BEADS_DIR/BD_DB/redirect/worktree/symlinks),
// parses metadata.json & 4-layer YAML+env config, checks env/files/sidecars,
// and fills SETUP (paths NUL-terminated in arena) and g_setup_cfg.
// Never emits faults via fault_keep (stays quiet for where/info/config/doctor/epic/gate).
// Returns 0 on success, NOT_MINE whenever any error or unported feature applies.
FN(setup_open_base)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x1, #0
    mov x2, #0
    bl s_setup_open_impl
    cbnz x0, 9f
    ldp x9, x10, [x19, #SU_DIR]
    ADDR x11, SYM(g_sync)           // commit.S
    stp x9, x10, [x11]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(setup_open_base)

// int64_t setup_open_fault(SETUP *out):
// Same as setup_open with fault emission, without policy_setup_compat (for route-aware commands).
FN(setup_open_fault)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x1, #1
    mov x2, #0
    bl s_setup_open_impl
    cbnz x0, 9f
    ldp x9, x10, [x19, #SU_DIR]
    ADDR x11, SYM(g_sync)           // commit.S
    stp x9, x10, [x11]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(setup_open_fault)

// int64_t setup_open_dir(SETUP *out, const char *beads_dir_z):
// Opens an explicit routed .beads directory (clears CLI/env db overrides, skips policy_setup_compat).
FN(setup_open_dir)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x2, x1
    mov x1, #0
    bl s_setup_open_impl
    cbnz x0, 9f
    ldp x9, x10, [x19, #SU_DIR]
    ADDR x11, SYM(g_sync)           // commit.S
    stp x9, x10, [x11]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(setup_open_dir)

// int64_t setup_who_error(const STR *who, const STR *words): br's error (7) "WHO is invalid: Configuration error: WORDS" for a tracker that --db or a
// variable names
FN(setup_who_error)
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32]: STR, WHO is invalid. [sp, #48]: the same, quoted. [sp, #64]: the context's name. [sp, #72]: STR, the context. [sp, #88]: 3 STR
    mov x19, x1
    ldp x0, x1, [x0]
    ADDR x2, su_is_invalid
    mov x3, #su_is_invalid_len
    add x4, sp, #32
    bl s_cat2
    ldp x0, x1, [sp, #32]
    add x2, sp, #48
    bl SYM(err_jtext)
    ADDR x9, su_wrapper
    str x9, [sp, #64]
    add x0, sp, #64
    add x1, sp, #48
    mov x2, #1
    add x3, sp, #72
    bl SYM(err_ctx_object)
    ldp x9, x10, [sp, #32]
    stp x9, x10, [sp, #88]
    ADDR x9, su_config_error
    mov x10, #su_config_error_len
    stp x9, x10, [sp, #104]
    ldp x9, x10, [x19]
    stp x9, x10, [sp, #120]
    ADDR x0, su_code_config
    add x1, sp, #88
    mov x2, #3
    mov x3, #0
    add x4, sp, #72
    bl SYM(error_put)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret
END(setup_who_error)

// s_db_gone_words(x0 = p, x1 = n, x2 = STR *out): br's words, behind "Configuration error: ", for a database whose folder isn't there. 0, or NOT_MINE
s_db_gone_words:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32], [sp, #48], [sp, #64]: STRs
    mov x19, x2
#ifdef OS_WIN
    stp x0, x1, [sp, #64]
    add x2, sp, #32
    add x3, sp, #48
    bl s_split_parent_file
    ldp x0, x1, [sp, #32]
    bl s_dup_z
    str x0, [sp, #24]               // its folder
    ldp x0, x1, [sp, #64]
#endif
    ADDR x2, s_role_db_auth
    add x3, sp, #32
    bl s_desc_path
    ADDR x0, err_db_par_pre
    mov x1, #err_db_par_pre_len
    ldp x2, x3, [sp, #32]
    add x4, sp, #48
    bl s_cat2
    ldp x0, x1, [sp, #48]
    ADDR x2, err_colon_sp
    mov x3, #err_colon_sp_len
    add x4, sp, #32
    bl s_cat2
#ifdef OS_WIN
    ldr x0, [sp, #24]               // the system has two numbers for it: the folder is gone (2), or the one above it, too (3)
    add x1, sp, #64
    bl SYM(path_real)
#endif
    mov x0, #-AT_ENOENT
    add x1, sp, #64
    bl SYM(error_os)
    cbnz x0, 8f
    ldp x0, x1, [sp, #32]
    ldp x2, x3, [sp, #64]
    mov x4, x19
    bl s_cat2
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// int64_t setup_db_folder_error(const SETUP *setup, uint64_t locks): br's error (7) if the folder of this database isn't there; else 0. With locks it has
// taken the tracker's first lock by then. NOT_MINE for a name that is no file's
FN(setup_db_folder_error)
    stp x29, x30, [sp, #-(64 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32], [sp, #48]: STRs. [sp, #64]: stat
    mov x19, x0
    mov x20, x1
    ldp x0, x1, [x19, #SU_DB]
    add x2, sp, #32
    add x3, sp, #48
    bl s_split_parent_file
    cbz x0, 8f
    ldp x0, x1, [sp, #32]
    bl s_dup_z
    add x1, sp, #64
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    mov x0, #0
    b.ne 9f
    ldp x0, x1, [x19, #SU_DB]
    add x2, sp, #32
    bl s_db_gone_words
    cbnz x0, 9f
    cbz x20, 1f
    mov x0, x19
    mov x1, #1                      // HOLD_WRITE
    bl s_touch_hold
    cbnz x0, 8f
1:  ldp x0, x1, [sp, #32]
    bl SYM(error_config)
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(64 + STAT_STRUCT)
    ret
END(setup_db_folder_error)

// uint64_t setup_db_folder_named(void): 1 if metadata.json names the database with its folder
FN(setup_db_folder_named)
    ADDR x9, SYM(g_setup_cfg)
    ldrb w0, [x9, #SC_DB_FROM_CACHE]
    lsr w0, w0, #1
    ret
END(setup_db_folder_named)

// uint64_t setup_db_spelled(void): 1 if br shows the database's path as metadata.json and BEADS_CACHE_DIR spell it, and not without its links and dots
FN(setup_db_spelled)
    ADDR x9, SYM(g_setup_cfg)
    ldrb w0, [x9, #SC_DB_FROM_CACHE]
    cmp w0, #0
    cset w0, ne
    ret
END(setup_db_spelled)

// uint64_t setup_db_joined(const STR *beads, STR *out): 1 and the database's path as br joins it, if metadata.json gives a folder with its name, or
// BEADS_CACHE_DIR is set; else 0. beads: the tracker's folder
FN(setup_db_joined)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_setup_cfg)
    ldrb w10, [x9, #SC_DB_FROM_CACHE]
    cbz w10, 8f
    cmp w10, #2
    b.ne 1f
    ldp x2, x3, [x9, #SC_META_DB_P]
    ldrb w10, [x2]
    CMP_ABS x2, w10
    b.eq 1f
    mov x4, x1
    ldp x0, x1, [x0]
    bl s_path_join
    b 7f
1:  ldp x10, x11, [x9, #SC_DB_RAW_P]
    stp x10, x11, [x1]
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret
END(setup_db_joined)

// uint64_t setup_db_folder_gone(void): 1 if the folder of the opened tracker's database isn't there
FN(setup_db_folder_gone)
    ADDR x9, SYM(g_setup_cfg)
    ldrb w0, [x9, #SC_DB_PAR_MISSING]
    ret
END(setup_db_folder_gone)

// uint64_t setup_unreadable(void), behind a setup_open_fault that failed: 1 if `br` can't read the tracker's settings, and the kept error says why
FN(setup_unreadable)
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbz x9, 9f
    ADDR x9, SYM(g_setup_cfg)
    ldrb w0, [x9, #SC_FOUND]
    ldrb w9, [x9, #SC_READ]
    bic w0, w0, w9
    ret
9:  mov x0, #0
    ret
END(setup_unreadable)

// uint64_t setup_says_why(void), behind a setup_open_base that failed: 1 if setup_open_fault has br's words for it
FN(setup_says_why)
    ADDR x9, SYM(g_setup_cfg)
    ldrb w0, [x9, #SC_DB_PAR_MISSING]
    ldrb w9, [x9, #SC_SAYS_WHY]
    orr w0, w0, w9
    ret
END(setup_says_why)

// uint64_t setup_jsonl_refused(void): 1 if `sync` may not have the file, as it lies outside the tracker's folder and isn't allowed, or is no plain .jsonl file
FN(setup_jsonl_refused)
    ADDR x9, SYM(g_setup_cfg)
    ldrb w9, [x9, #SC_JSONL_EXT]
    cmp w9, #XJ_NODIR
    ccmp w9, #0, #4, ne
    cset x0, ne
    ret
END(setup_jsonl_refused)

// uint64_t setup_dir_shut(void): 1 if the tracker's folder may not be searched, so that nobody knows what is in it
FN(setup_dir_shut)
    ADDR x9, SYM(g_setup_cfg)
    ldrb w0, [x9, #SC_DIR_SHUT]
    ret
END(setup_dir_shut)

// int64_t setup_open_said(SETUP *out): setup_open_base, and where br has words for what stops it, they are kept (fault_keep). A database of an older
// schema is brought up to date, or br's error is kept
FN(setup_open_said)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x9, SYM(g_heal_left)
    str xzr, [x9]
    bl SYM(setup_open_base)
    cbz x0, 9f
    ADDR x9, SYM(g_heal_left)
    ldr x9, [x9]
    cbnz x9, 7f
    bl SYM(setup_says_why)
    cbz x0, 8f
7:  mov x0, x19
    bl SYM(setup_open_fault)
    b 9f
8:  mov x0, x19
    bl SYM(setup_config_said)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(setup_open_said)

// int64_t setup_open_change(SETUP *out): the same for a command that changes something: where a lock isn't to be had, the status with br's error about it
FN(setup_open_change)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl SYM(setup_open_said)
    cmn x0, #1
    b.ne 9f
    mov x0, x19
    bl SYM(file_change_refused)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(setup_open_change)

// int64_t setup_open_abroad(SETUP *out, const char *beads_dir_z): the same, with br's error kept (fault_keep) where it says NOT_MINE. If SU_DB
// is 0 then, the settings can't be read
FN(setup_open_abroad)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x2, x1
    mov x1, #1
    bl s_setup_open_impl
    cbnz x0, 9f
    ldp x9, x10, [x19, #SU_DIR]
    ADDR x11, SYM(g_sync)           // commit.S
    stp x9, x10, [x11]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(setup_open_abroad)

// uint64_t setup_no_fast_open(void): 1 if BR_DISABLE_READ_ONLY_FAST_OPEN is set, as the settings have it
FN(setup_no_fast_open)
    ADDR x9, SYM(g_setup_cfg)
    ldrb w0, [x9, #SC_FAST_OPEN_DISABLED]
    ret
END(setup_no_fast_open)

// int64_t setup_settings(SETUP *out): only the tracker's folder and the settings, for a command that looks at no file by itself (cmd_vcs.S).
// SU_DB and SU_JSONL are the two names as metadata.json has them, the second one 0 if it has none. -> 0; 1 if the folder is there, but the
// settings can't be read, with br's error kept (fault_keep); or NOT_MINE, with br's error kept if it has one
FN(setup_settings)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x1, #3
    mov x2, #0
    bl s_setup_open_impl
    cbz x0, 9f
    ADDR x9, SYM(g_setup_cfg)
    ldrb w9, [x9, #SC_FOUND]
    cbz w9, 9f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbz x9, 9f
    mov x0, #1
9:  ldp x29, x30, [sp], #16
    ret
END(setup_settings)

// int64_t setup_settings_of(SETUP *out, const char *beads_dir): the same for a folder that is known, with nothing put out or kept.
// 0; 1 if the settings can't be read, and error_words says why; or NOT_MINE
FN(setup_settings_of)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x22, SYM(g_ctx)
    ldr x21, [x22, #CTX_FAULT]
    str xzr, [x22, #CTX_FAULT]
    mov x0, #1
    bl SYM(error_quiet)
    mov x0, x19
    mov x1, #3
    mov x2, x20
    bl s_setup_open_impl
    mov x19, x0
    cbz x0, 1f
    ldr x9, [x22, #CTX_FAULT]
    cbz x9, 1f
    mov x19, #1
1:  str x21, [x22, #CTX_FAULT]
    mov x0, #0
    bl SYM(error_quiet)
    mov x0, x19
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(setup_settings_of)

// uint64_t setup_db_setting(STR *out): the database that a setting names (db:, BD_DB), as it is written there. 1, or 0 if none does
FN(setup_db_setting)
    ADDR x9, SYM(g_setup_cfg)
    ldp x10, x11, [x9, #SC_DB_OV_P]
    stp x10, x11, [x0]
    cmp x10, #0
    cset x0, ne
    ret
END(setup_db_setting)

// int64_t setup_db_name(STR *out): behind setup_settings: 1 if a setting names the database, by a name without a folder: br looks for it in the tracker's folder,
// whatever metadata.json says. 0 if none names one, NOT_MINE if it may be elsewhere
FN(setup_db_name)
    ADDR x9, SYM(g_setup_cfg)
    ldp x10, x11, [x9, #SC_DB_OV_P]
    cbz x10, 8f
    ldr x12, [x9, #SC_ENV_BEADS_CACHE]
    cbnz x12, 7f
    mov x12, #0
1:  cmp x12, x11
    b.hs 2f
    ldrb w13, [x10, x12]
    CMP_SEP w13
    b.eq 7f
    add x12, x12, #1
    b 1b
2:  stp x10, x11, [x0]
    mov x0, #1
    ret
7:  mov x0, #NOT_MINE
    ret
8:  mov x0, #0
    ret
END(setup_db_name)

BSS_SYM(g_env_odd, 8, 3)            // the first variable of the environment that isn't UTF-8, or 0
BSS_SYM(g_env_words, 8, 3)          // 1 if the words of br's panic over it are known
RODATA
s_env_key: .asciz "57:\n"
s_env_value: .asciz "83:\n"
.p2align 2
TEXT_LIT s_env_place, "/rustc/90850177249efe0321573c569aec5d12b257f8d6/library/std/src/env.rs:168:"
TEXT_LIT s_env_unwrap, "called `Result::unwrap()` on an `Err` value: "
TEXT

// s_names_db(x0 = an entry of the environment) -> 1 if it is one that names the database
.p2align 2
s_names_db:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x1, env_bd_db
    bl s_starts
    cbnz x0, 1f
    mov x0, x19
    ADDR x1, env_bd_database
    bl s_starts
    cbnz x0, 1f
    mov x0, x19
    ADDR x1, env_beads_db
    bl s_starts
1:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// s_env_refused(): this port ends here, and nobody has written anything yet. Doesn't return
.p2align 2
s_env_refused:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_FAULT]
    bl SYM(command_ends)
    ldp x29, x30, [sp], #16
    ret

// void env_dies(void): br has read the settings of its files and asks for the whole environment: it panics over the first variable that isn't UTF-8.
// If there is none (env_unread has looked), nothing
//   x19 the entry  x20 what isn't UTF-8 in it  x21 its length  x22 which of the two it is
FN(env_dies)
    ADDR x9, SYM(g_env_odd)
    ldr x9, [x9]
    cbnz x9, 1f
    ret
1:  stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] STR
    mov x19, x9
    ADDR x9, SYM(g_env_words)
    ldr x9, [x9]
    cbnz x9, 11f
    bl s_env_refused
11:
    mov x21, #1                     // a name isn't empty
2:  ldrb w9, [x19, x21]
    cmp w9, #'='
    b.eq 3f
    add x21, x21, #1
    b 2b
3:  mov x20, x19
    mov x0, x20
    mov x1, x21
    bl SYM(k_utf8)
    ADDR x22, s_env_key
    cbz x0, 4f
    add x20, x19, x21
    add x20, x20, #1
    mov x0, x20
    bl s_c_len
    mov x21, x0
    ADDR x22, s_env_value
4:  ADDR x0, s_env_place
    mov x1, #s_env_place_len
    bl SYM(out_bytes)
    mov x0, x22
    mov x1, #4
    bl SYM(out_bytes)
    ADDR x0, s_env_unwrap
    mov x1, #s_env_unwrap_len
    bl SYM(out_bytes)
    mov x0, x20
    mov x1, x21
    add x2, sp, #48
    bl SYM(err_debug_quote)
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    ADDR x9, SYM(g_ctx)
    ldp x0, x1, [x9, #CTX_OUT_PTR]
    bl SYM(panic_out)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(env_dies)

// void env_unread(void): before a command begins: looks for a variable that isn't UTF-8. If br finds a tracker, it panics over it before any command does
// anything; only `sync` looks at its options first. Without a tracker it is as if the variable weren't there, and so it is taken away
//   x19 the environment  x20 its next entry  x21 where the next one that stays goes  x22 1 if one of them names the database
FN(env_unread)
    sub sp, sp, #(48 + SU_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_ENVP]
    cbz x19, 8f
    ldr x20, [x19]
    cbz x20, 8f
    mov x21, x20
    mov x10, x19                    // the entries lie one behind the other: all of them at once
1:  ldr x9, [x10], #8
    cbz x9, 2f
    cmp x9, x21
    b.lo 4f
    mov x21, x9
    b 1b
2:  mov x11, #0
    sub x12, x21, x20
    lsr x13, x12, #24
    cbnz x13, 4f
3:  cmp x12, #8
    b.lo 31f
    ldr x9, [x20], #8
    orr x11, x11, x9
    sub x12, x12, #8
    b 3b
31: cmp x20, x21                    // the last bytes before the last one, and that to its end
    b.hs 33f
    ldrb w9, [x20], #1
    orr x11, x11, x9
    b 31b
33: ldrb w9, [x20], #1
    orr x11, x11, x9
    cbnz w9, 33b
    mov x9, #0x8080808080808080
    tst x11, x9
    b.eq 8f
4:  bl SYM(panic_worded)            // something there isn't ASCII
    ADDR x9, SYM(g_env_words)
    str x0, [x9]
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_ENVP]
    mov x21, x19
    mov x22, #0
41: ldr x20, [x19], #8
    cbz x20, 6f
    mov x0, x20
    bl s_utf8_len
    tbz x0, #63, 43f
    ldrb w9, [x20]
    cbz w9, 43f
    mov x10, #1
42: ldrb w9, [x20, x10]
    cbz w9, 43f                     // no variable: nobody sees it
    add x10, x10, #1
    cmp w9, #'='
    b.ne 42b
    ADDR x9, SYM(g_env_odd)
    ldr x10, [x9]
    cbnz x10, 5f
    str x20, [x9]
5:  mov x0, x20
    bl s_names_db
    orr x22, x22, x0
    b 41b                           // br doesn't see it: out with it
43: str x20, [x21], #8
    b 41b
6:  ADDR x9, SYM(g_env_odd)
    ldr x9, [x9]
    cbz x9, 8f
    str xzr, [x21]
    bl SYM(line_cmd_id)
    cmp x0, #CMD_SYNC
    b.eq 7f
    add x0, sp, #48                 // it ends there, if there is a tracker whose settings can be read
    mov x1, #0
    bl SYM(setup_settings_of)
7:  cbz x22, 8f                     // but where there is none, br names the database in its error
    bl s_env_refused
8:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + SU_SIZE)
    ret
END(env_unread)

#define SO_FRAME (448 + STAT_STRUCT)
s_setup_open_impl:
    sub sp, sp, #SO_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]

    // Stack locals:
    //   [sp, #96..111]   prev_dev, prev_ino (for upward walk)
    //   [sp, #112..127]  tmp STR 1
    //   [sp, #128..143]  tmp STR 2
    //   [sp, #144..159]  tmp STR 3
    //   [sp, #160..175]  linked_git_file STR (path)
    //   [sp, #176..191]  linked_git_root STR (parent dir of .git)
    //   [sp, #192..207]  cmd_id (x), ctx_flags (x)
    //   [sp, #208..447]  pathbuf (240 bytes)
    //   [sp, #448..]     STAT_STRUCT (144 bytes)

    mov x19, x0                     // x19 = SETUP *out
    mov x26, x1                     // x26 = 1: emit faults, 2: only the settings (setup_settings)
    mov x27, x2                     // x27 = override_dir_z (or 0)
    cbnz x27, 05f
    bl SYM(elsewhere_dir)           // the whole command is for another tracker
    mov x27, x0
05:
    ADDR x20, SYM(g_setup_cfg)      // x20 = g_setup_cfg *

    // 0. Zero SETUP (128 bytes) and g_setup_cfg (512 bytes)
    mov x1, #0
01: add x2, x19, x1
    stp xzr, xzr, [x2]
    add x1, x1, #16
    cmp x1, #SU_SIZE
    b.lo 01b
    mov x1, #0
02: add x2, x20, x1
    stp xzr, xzr, [x2]
    add x1, x1, #16
    cmp x1, #SC_SIZE
    b.lo 02b
    str x27, [x20, #SC_OVERRIDE_DIR]
    // Defaults
    and w9, w26, #1
    strb w9, [x20, #SC_EMIT_FAULT]
    lsr w9, w26, #1
    strb w9, [x20, #SC_ONLY_PATHS]
    mov w1, #1
    strb w1, [x20, #SC_HISTORY_ENABLED]
    mov w1, #-1
    strb w1, [x20, #SC_DISPLAY_COLOR]

    // Record cmd_id and ctx_flags
    bl SYM(line_cmd_id)
    ADDR x1, SYM(g_ctx)
    ldr x2, [x1, #CTX_FLAGS]
    stp x0, x2, [sp, #192]

    // Refuse internal --jsonl override
    mov w0, #OPT_PORT_JSONL
    bl SYM(line_global)
    cbnz x0, .su_fail

    // Check --db PATH
    mov w0, #OPT_DB
    bl SYM(line_global)
    str x0, [x20, #SC_CLI_DB]
    cbz x0, .su_scan_env
    bl s_utf8_len
    tbnz x0, #63, .su_fail          // br's engine works in a second file then, under the name that it shows
    mov w1, #1
    strb w1, [x20, #SC_HAS_CLI_DB]

    // 1. Scan envp: UTF-8 check on EVERY entry, reject FSQLITE_*, capture key env vars
.su_scan_env:
    ADDR x1, SYM(g_ctx)
    ldr x21, [x1, #CTX_ENVP]
    cbz x21, .su_after_env
.su_env_loop:
    ldr x22, [x21], #8
    cbz x22, .su_after_env
    mov x0, x22
    bl s_utf8_len
    tbnz x0, #63, .su_env_loop      // no variable (env_unread)
    mov x23, x0                     // entry_len

    // Check FSQLITE_* (capture FSQLITE_TRUSTED_UNIX_DATABASE / _GID for file_setup_fault; reject any other)
    mov x0, x22
    ADDR x1, env_fsqlite
    bl s_starts
    cbz x0, 100f
    mov x0, x22
    ADDR x1, env_fsqlite_db
    bl s_starts
    cbnz x0, 99f
    mov x0, x22
    ADDR x1, env_fsqlite_gid
    bl s_starts
    cbz x0, .su_fail
99: mov w1, #1
    strb w1, [x20, #SC_FSQLITE_SHARED]
    b .su_env_loop
100:

    // HOME=
    mov x0, x22
    ADDR x1, env_home
    bl s_starts
    cbz x0, 101f
    ldr x1, [x20, #SC_ENV_HOME_P]
    cbnz x1, .su_env_loop
    add x1, x22, #5
    sub x2, x23, #5
    stp x1, x2, [x20, #SC_ENV_HOME_P]
    b .su_env_loop

101: // BEADS_DIR=
    mov x0, x22
    ADDR x1, env_beads_dir
    bl s_starts
    cbz x0, 102f
    add x1, x22, #10
    str x1, [x20, #SC_ENV_BEADS_DIR]
    b .su_env_loop

102: // BD_DB=
    mov x0, x22
    ADDR x1, env_bd_db
    bl s_starts
    cbz x0, 103f
    add x1, x22, #6
    str x1, [x20, #SC_ENV_BD_DB]
    b .su_env_loop

103: // BD_DATABASE=
    mov x0, x22
    ADDR x1, env_bd_database
    bl s_starts
    cbz x0, 104f
    add x1, x22, #12
    str x1, [x20, #SC_ENV_BD_DATABASE]
    b .su_env_loop

104: // BEADS_DB=
    mov x0, x22
    ADDR x1, env_beads_db
    bl s_starts
    cbz x0, 105f
    add x1, x22, #9
    str x1, [x20, #SC_ENV_BEADS_DB]
    b .su_env_loop

105: // BEADS_JSONL=
    mov x0, x22
    ADDR x1, env_beads_jsonl
    bl s_starts
    cbz x0, 106f
    add x1, x22, #12
    str x1, [x20, #SC_ENV_BEADS_JSONL]
    b .su_env_loop

106: // BEADS_CACHE_DIR=
    mov x0, x22
    ADDR x1, env_beads_cache
    bl s_starts
    cbz x0, 107f
    add x1, x22, #16
    str x1, [x20, #SC_ENV_BEADS_CACHE]
    b .su_env_loop

107: // BR_OUTPUT_FORMAT=
    mov x0, x22
    ADDR x1, env_br_fmt
    bl s_starts
    cbz x0, 108f
    add x1, x22, #17
    str x1, [x20, #SC_ENV_BR_FMT]
    b .su_env_loop

108: // TOON_DEFAULT_FORMAT=
    mov x0, x22
    ADDR x1, env_toon_fmt
    bl s_starts
    cbz x0, 109f
    add x1, x22, #20
    str x1, [x20, #SC_ENV_TOON_FMT]
    b .su_env_loop

109: // BR_INHERITED_CONTEXT=
    mov x0, x22
    ADDR x1, env_br_inh
    bl s_starts
    cbz x0, 110f
    mov w1, #1
    strb w1, [x20, #SC_HAS_BR_INH]
    add x0, x22, #21
    sub x1, x23, #21
    bl s_is_inherited_env_enabled
    strb w0, [x20, #SC_BR_INH_VAL]
    b .su_env_loop

110: // BR_DISABLE_READ_ONLY_FAST_OPEN=
    mov x0, x22
    ADDR x1, env_br_fastopen
    bl s_starts
    cbz x0, 111f
    add x0, x22, #31
    sub x1, x23, #31
    bl s_is_fast_open_disabled
    strb w0, [x20, #SC_FAST_OPEN_DISABLED]
    b .su_env_loop

111: // BR_STARTUP_CACHE=
    mov x0, x22
    ADDR x1, env_br_scache
    bl s_starts
    cbz x0, 112f
    add x0, x22, #17
    sub x1, x23, #17
    bl s_parse_bool_str
    cmp x0, #1
    cset w0, eq
    strb w0, [x20, #SC_STARTUP_CACHE]
    b .su_env_loop

112: // NO_COLOR=
    mov x0, x22
    ADDR x1, env_no_color
    bl s_starts
    cbz x0, 113f
    add x1, x22, #9
    str x1, [x20, #SC_ENV_NO_COLOR]
    b .su_env_loop

113: // TERM=
    mov x0, x22
    ADDR x1, env_term
    bl s_starts
    cbz x0, .su_env_loop
    add x1, x22, #5
    str x1, [x20, #SC_ENV_TERM]
    b .su_env_loop

.su_after_env:
    // BR_OUTPUT_FORMAT, TOON_DEFAULT_FORMAT, TOON_STATS are handled by toon.S; pass through here.

    // 2. Discover workspace beads_dir (Case A: CLI --db vs Case B: default)
.su_discover:
    ldr x21, [x20, #SC_OVERRIDE_DIR]
    cbz x21, 0f
    // External routed workspace (cli_for_routed_workspace clears db override and read_only_fast_open)
    mov w9, #1
    strb w9, [x20, #SC_FAST_OPEN_DISABLED]
    str xzr, [x20, #SC_CLI_DB]
    strb wzr, [x20, #SC_HAS_CLI_DB]
    str xzr, [x20, #SC_ENV_BD_DB]
    str xzr, [x20, #SC_ENV_BD_DATABASE]
    str xzr, [x20, #SC_ENV_BEADS_DB]
    mov x0, x21
    bl s_c_len
    mov x1, x0
    mov x0, x21
    bl s_dup_z
    stp x0, x1, [sp, #112]
    b .su_w_follow
0:
    ldr x21, [x20, #SC_CLI_DB]
    cbz x21, .su_disc_no_cli

    // ---- Case A: Explicit CLI --db PATH (dbpath.rt::resolve_explicit) ----
    mov x0, x21
    bl s_c_len
    mov x22, x0                     // raw_db_n
    cbz x22, .su_fail
    // Try beads_dir_of(raw_cli_db)
    mov x0, x21
    mov x1, x22
    add x2, sp, #112                // derived STR
    bl s_beads_dir_of
    cbz x0, .su_cli_find_ws
    mov w9, #1
    strb w9, [x20, #SC_SOURCE_NAMED]
    mov x0, x20
    mov x1, x21
    bl s_say_who
    ldr x0, [sp, #112]
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, .su_fault_not_there
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.ne .su_fault_not_there
    // Derived from CLI --db: follow redirects & validate final .beads/_beads dir (resolve_explicit_beads_dir)
    ldp x0, x1, [sp, #112]
    stp x0, x1, [x20, #SC_SOURCE_P]
    add x2, x19, #SU_DIR
    add x3, x20, #SC_DIR_DEV
    add x4, x20, #SC_DIR_INO
    add x5, x20, #SC_DIR_MODE
    bl s_follow_redirects
    cmp x0, #1
    b.eq .su_cli_classify
    b .su_redir_dispatch

.su_cli_find_ws:
    // No .beads/_beads in --db: try BD_DB/BD_DATABASE/BEADS_DB, then BEADS_DIR, then walk_beads_dir
    mov x0, x20
    add x1, x19, #SU_DIR
    bl s_discover_env_beads_for_cli_db
    tbnz x0, #63, .su_fail
    cbnz x0, .su_cli_classify
    // Walk upwards from "." for .beads (refusing symlink, redirect, or _beads per dbpath.rt::walk_beads_dir)
    ADDR x0, str_dot
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, .su_fail
    add x9, sp, #448
    LOAD_DEV_INO x0, x1, x9
    stp x0, x1, [sp, #96]           // prev_dev, prev_ino
    mov x23, #0                     // depth
    add x24, sp, #208               // pathbuf
.su_cli_walk:
    mov x25, #0
    mov x3, #0
1:  cmp x3, x23
    b.hs 2f
    add x5, x24, x25
    mov w4, #'.'
    strb w4, [x5, #0]
    strb w4, [x5, #1]
    mov w4, #SEP
    strb w4, [x5, #2]
    add x25, x25, #3
    add x3, x3, #1
    b 1b
2:  // Probe <prefix>.beads
    add x0, x24, x25
    ADDR x1, str_beads
    bl s_copy_c
    mov x0, x24
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, 3f
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.ne 3f
    // Found .beads dir: must NOT be symlink, must NOT have redirect
    mov x0, #AT_FDCWD
    mov x1, x24
    add x2, sp, #448
    bl SYM(sys_statat)
    tbnz x0, #63, .su_fail
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.ne .su_fail
    add x26, x25, #6
    mov x0, x24
    mov x1, x26
    ADDR x2, str_redirect
    mov x3, #8
    add x4, sp, #128
    bl s_path_join
    mov x0, #AT_FDCWD
    ldr x1, [sp, #128]
    add x2, sp, #448
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.ne .su_fail
    mov x0, x24
    mov x1, x26
    add x2, x19, #SU_DIR
    add x3, x20, #SC_DIR_DEV
    add x4, x20, #SC_DIR_INO
    add x5, x20, #SC_DIR_MODE
    mov w6, #0
    bl s_check_beads_dir_valid
    cbz x0, .su_fail
    b .su_cli_classify
3:  // Reject if <prefix>_beads is a dir
    add x0, x24, x25
    ADDR x1, str_under_beads
    bl s_copy_c
    mov x0, x24
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, 4f
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.eq .su_fail
4:  cmp x23, #MAX_DEPTH
    b.hs .su_fail
    add x0, x24, x25
    ADDR x1, str_dotdot
    bl s_copy_c
    mov x0, x24
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, .su_fail
    add x9, sp, #448
    LOAD_DEV_INO x0, x1, x9
    ldp x2, x3, [sp, #96]
    cmp x0, x2
    b.ne 41f
    cmp x1, x3
    b.eq .su_fault_ext_no_ws        // reached root without finding .beads -> NOT_INITIALIZED with wrapper_context
41: stp x0, x1, [sp, #96]
    add x23, x23, #1
    b .su_cli_walk

.su_cli_classify:
    ldr x9, [x20, #SC_SOURCE_P]
    cbnz x9, 1f
    ldp x9, x10, [x19, #SU_DIR]     // found on the way up, where links and redirects are refused
    stp x9, x10, [x20, #SC_SOURCE_P]
1:  ldrb w9, [x20, #SC_ONLY_PATHS]
    cbnz w9, .su_have_dir
    // Normalize & classify raw_cli_db (x21, len x22) against SU_DIR
    // Reject if raw_cli_db itself is an existing directory
    mov x0, x21
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, 1f
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.eq .su_fault_cli_db_dir
1:  mov x0, x21
    mov x1, x22
    bl s_trim_slashes
    bl s_dup_z
    stp x0, x1, [sp, #112]          // trimmed_db STR
    // Also reject if trimmed_db is an existing directory
    ldr x0, [sp, #112]
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, 2f
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.eq .su_fault_cli_db_dir
2:  add x0, sp, #112
    bl s_follow_link
    ldp x0, x1, [sp, #112]
    add x2, sp, #128                // db_parent STR
    add x3, sp, #144                // db_file STR
    bl s_split_parent_file
    cbz x0, .su_fail                // empty / "." / ".." -> DirDb -> fail
    // Probe db_parent (or "." if empty)
    ldp x0, x1, [sp, #128]
    cbnz x1, 21f
    ADDR x0, str_dot
    mov x1, #1
    b 22f
21: bl s_dup_z
22: stp x0, x1, [x20, #SC_DB_PARENT_P]
    add x1, sp, #448
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq .su_cli_par_missing
    tbnz x0, #63, .su_fail          // parent dir error!
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w4, w3, #S_IFMT
    cmp w4, #S_IFDIR
    b.ne .su_fail
    str w3, [x20, #SC_DB_PAR_MODE]
    LOAD_DEV_INO x4, x5, x9
    stp x4, x5, [x20, #SC_DB_PAR_DEV]
    // Save db_file (NUL-terminated)
    ldp x0, x1, [sp, #144]
    bl s_dup_z
    stp x0, x1, [x20, #SC_DB_FILE_P]

    // Compare (db_par_dev, db_par_ino) with (SC_DIR_DEV, SC_DIR_INO)
    ldp x4, x5, [x20, #SC_DB_PAR_DEV]
    ldp x6, x7, [x20, #SC_DIR_DEV]
    cmp x4, x6
    b.ne .su_cli_external
    cmp x5, x7
    b.ne .su_cli_external
    // Inside beads_dir: StandardDb ("beads.db") or NamedDb!
    ldp x0, x1, [x20, #SC_DB_FILE_P]
    ADDR x2, mval_beads_db
    bl s_memeq_c
    mov w1, #DB_PLACE_NAMED
    cbz x0, 23f
    mov w1, #DB_PLACE_STANDARD
23: strb w1, [x20, #SC_DB_PLACE]
    // SU_DB = SU_DIR + "/" + db_file, SU_JSONL = SU_DIR + "/issues.jsonl"
    ldp x0, x1, [x19, #SU_DIR]
    ldp x2, x3, [x20, #SC_DB_FILE_P]
    add x4, x19, #SU_DB
    bl s_path_join
    ldp x0, x1, [x19, #SU_DIR]
    ADDR x2, mval_issues_jsonl
    mov x3, #12
    add x4, x19, #SU_JSONL
    bl s_path_join
    b .su_have_dir

.su_cli_par_missing:
    mov w1, #1
    strb w1, [x20, #SC_DB_PAR_MISSING]
    mov w1, #DB_PLACE_EXTERNAL
    strb w1, [x20, #SC_DB_PLACE]
    ldp x0, x1, [sp, #144]
    bl s_dup_z
    stp x0, x1, [x20, #SC_DB_FILE_P]
    mov x0, x21
    mov x1, x22
    bl s_dup_z
    stp x0, x1, [x20, #SC_DB_RAW_P]
    ldp x0, x1, [sp, #112]
    stp x0, x1, [x19, #SU_DB]
    ldp x0, x1, [sp, #128]          // raw db_parent (empty if cwd)
    ADDR x2, mval_issues_jsonl
    mov x3, #12
    add x4, x19, #SU_JSONL
    bl s_path_join
    b .su_have_dir

.su_cli_external:
    mov w1, #DB_PLACE_EXTERNAL
    strb w1, [x20, #SC_DB_PLACE]
    // SU_DB = trimmed_db, SU_JSONL = sibling issues.jsonl in db_parent
    ldp x0, x1, [sp, #112]
    stp x0, x1, [x19, #SU_DB]
    ldp x0, x1, [sp, #128]          // raw db_parent (empty if cwd)
    ADDR x2, mval_issues_jsonl
    mov x3, #12
    add x4, x19, #SU_JSONL
    bl s_path_join
    b .su_have_dir

    // ---- Case B: No CLI --db (setup.rt::go_to_tracker) ----
.su_disc_no_cli:
    // 2a. BD_DB, BD_DATABASE, BEADS_DB: a path with a tracker's folder in it. `br` asks these before BEADS_DIR
    mov x0, x20
    bl s_env_db
    cbz x0, .su_disc_env_dir
    mov x21, x0
    bl s_c_len
    mov x1, x0
    mov x0, x21
    add x2, sp, #112                // derived STR
    bl s_beads_dir_of
    cbz x0, .su_disc_env_dir
    mov x0, x20
    mov x1, x21
    bl s_say_who
    b .su_disc_named

.su_disc_env_dir:
    // 2b. BEADS_DIR, if there is more in it than blanks. They belong to the path
    ldr x21, [x20, #SC_ENV_BEADS_DIR]
    cbz x21, .su_disc_walk
    mov x0, x21
    bl s_c_len
    mov x1, x0
    mov x0, x21
    bl s_trim_uni_impl
    cbz x1, .su_disc_walk
    mov x0, x21
    bl s_c_len
    mov x1, x0
    mov x0, x21
    bl SYM(k_utf8)                  // `br` doesn't see a variable that isn't text
    cbz x0, .su_fail
    mov x0, x21
    bl s_c_len
    mov x1, x0
    mov x0, x21
    bl s_dup_z
    stp x0, x1, [sp, #112]
    ADDR x9, su_who_dir
    mov x10, #su_who_dir_len
    stp x9, x10, [x20, #SC_WHO]

.su_disc_named:                     // [sp, #112] = the folder that a variable names: it has to be there
    ldr x0, [sp, #112]
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, .su_fault_not_there
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.ne .su_fault_not_there
    mov w9, #1
    strb w9, [x20, #SC_SOURCE_NAMED]
    b .su_w_follow

.su_disc_walk:
    // 2c. Walk upwards from "." for .beads / _beads / linked git worktree .git
    stp xzr, xzr, [sp, #160]        // linked_git_file = none
    stp xzr, xzr, [sp, #176]        // linked_git_root = none
    ADDR x0, str_dot
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, .su_fail
    add x9, sp, #448
    LOAD_DEV_INO x0, x1, x9
    stp x0, x1, [sp, #96]           // prev_dev, prev_ino
    mov x21, #0                     // depth
    add x24, sp, #208               // pathbuf

.su_wloop:
    mov x25, #0
    mov x3, #0
1:  cmp x3, x21
    b.hs 2f
    add x5, x24, x25
    mov w4, #'.'
    strb w4, [x5, #0]
    strb w4, [x5, #1]
    mov w4, #SEP
    strb w4, [x5, #2]
    add x25, x25, #3
    add x3, x3, #1
    b 1b
2:  // Probe <prefix>.beads (follows symlinks via sys_stat -> skips dead symlinks & files!)
    add x0, x24, x25
    ADDR x1, str_beads
    bl s_copy_c
    mov x0, x24
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, .su_w_under
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.ne .su_w_under

    // Found <prefix>.beads dir! Save candidate in [sp, #112]
    add x1, x25, #6
    mov x0, x24
    bl s_dup_z
    stp x0, x1, [sp, #112]
    // Check linked_worktree_primary_beads_dir(<prefix>, cand)
    add x0, x24, x25
    ADDR x1, str_git
    bl s_copy_c
    mov x0, x24
    bl s_stat_is_reg_follow
    cbz x0, .su_w_follow            // no .git regular file -> use cand
    // Check cand/redirect (if regular file -> skip worktree override)
    ldp x0, x1, [sp, #112]
    ADDR x2, str_redirect
    mov x3, #8
    add x4, sp, #128
    bl s_path_join
    ldr x0, [sp, #128]
    bl s_stat_is_reg_follow
    cbnz x0, .su_w_follow
    // Check cand/<db_name_in_dir> (if regular file -> local DB exists, skip worktree override)
    ldp x0, x1, [sp, #112]
    add x2, sp, #144                // db_name STR
    bl s_db_name_in_dir
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [sp, #144]
    add x4, sp, #128
    bl s_path_join
    ldr x0, [sp, #128]
    bl s_stat_is_reg_follow
    cbnz x0, .su_w_follow
    // Try primary_beads_dir_from_git_file(<prefix>.git, <prefix>)
    add x0, x24, x25
    ADDR x1, str_git
    bl s_copy_c
    add x1, x25, #4
    mov x0, x24
    mov x2, x24
    mov x3, x25
    add x4, sp, #128                // primary STR
    bl s_primary_beads_from_git
    cbz x0, .su_w_follow
    ldp x0, x1, [sp, #128]
    stp x0, x1, [sp, #112]          // override candidate with worktree primary!
    b .su_w_follow

.su_w_under:
    // Probe <prefix>_beads (follows symlinks)
    add x0, x24, x25
    ADDR x1, str_under_beads
    bl s_copy_c
    mov x0, x24
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, .su_w_git
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.ne .su_w_git
    add x1, x25, #6
    mov x0, x24
    bl s_dup_z
    stp x0, x1, [sp, #112]
    b .su_w_follow

.su_w_git:
    // Record first linked .git regular file encountered while walking up
    ldr x0, [sp, #160]
    cbnz x0, .su_w_step
    add x0, x24, x25
    ADDR x1, str_git
    bl s_copy_c
    mov x0, x24
    bl s_stat_is_reg_follow
    cbz x0, .su_w_step
    mov x0, x24
    add x1, x25, #4
    bl s_dup_z
    stp x0, x1, [sp, #160]          // linked_git_file
    mov x0, x24
    mov x1, x25
    bl s_dup_z
    stp x0, x1, [sp, #176]          // linked_git_root

.su_w_step:
    cmp x21, #MAX_DEPTH
    b.hs .su_w_fallback_git
    add x0, x24, x25
    ADDR x1, str_dotdot
    bl s_copy_c
    mov x0, x24
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, .su_w_fallback_git
    add x9, sp, #448
    LOAD_DEV_INO x0, x1, x9
    ldp x2, x3, [sp, #96]
    cmp x0, x2
    b.ne 3f
    cmp x1, x3
    b.eq .su_w_fallback_git         // reached root
3:  stp x0, x1, [sp, #96]
    add x21, x21, #1
    b .su_wloop

.su_w_fallback_git:
    ldp x0, x1, [sp, #160]
    cbz x0, .su_w_no_tracker
    ldp x2, x3, [sp, #176]
    add x4, sp, #112
    bl s_primary_beads_from_git
    cbnz x0, .su_w_follow
.su_w_no_tracker:
    cmp x21, #MAX_DEPTH
    b.hs .su_fail
    ldrb w9, [x20, #SC_HAS_CLI_DB]
    cbnz w9, .su_fail
    ldr x9, [x20, #SC_ENV_BEADS_DIR]
    cbnz x9, .su_fail
    mov x0, x20
    bl s_env_db
    cbz x0, .su_fault_not_init
    mov x21, x0
    bl s_c_len
    mov x22, x0
    b .su_fault_ext_no_ws

.su_w_follow:
    ldp x0, x1, [sp, #112]
    stp x0, x1, [x20, #SC_SOURCE_P]
    add x2, x19, #SU_DIR
    add x3, x20, #SC_DIR_DEV
    add x4, x20, #SC_DIR_INO
    add x5, x20, #SC_DIR_MODE
    bl s_follow_redirects
    cmp x0, #1
    b.eq .su_have_dir
.su_redir_dispatch:
    cmp x0, #2
    b.eq .su_fault_redir_name
    cmp x0, #3
    b.eq .su_fault_redir_gone
    cmp x0, #4
    b.eq .su_fault_redir_long
    cmp x0, #5
    b.eq .su_fault_redir_loop
    b .su_fault_redir_words

    // 3. We have resolved SU_DIR! Policy & routes are validated by policy.S (or policy_setup_compat).
.su_have_dir:
    mov w9, #1
    strb w9, [x20, #SC_FOUND]

    // 5. Load 4-layer config: ~/.beads/config.yaml < ~/.config/(beads|bd)/config.yaml < <SU_DIR>/config.yaml < env
.su_load_cfg:
    ldp x21, x22, [x20, #SC_ENV_HOME_P]
    cbz x21, .su_cfg_proj
    cbz x22, .su_cfg_proj
    cmp x22, #3900
    b.hi .su_fail
    // 5a. $HOME/.beads/config.yaml
    mov x0, x21
    mov x1, x22
    ADDR x2, str_home_legacy
    mov x3, #18
    add x4, sp, #112
    bl s_path_join
    ldr x0, [sp, #112]
    mov w1, #0
    bl s_load_yaml_layer
    tbnz x0, #63, .su_maybe_io_fault
    // 5b. $HOME/.config/beads/config.yaml (if exists, shadows $HOME/.config/bd/config.yaml!)
    mov x0, x21
    mov x1, x22
    ADDR x2, str_home_beads
    mov x3, #25
    add x4, sp, #112
    bl s_path_join
    ldr x0, [sp, #112]
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, 1f
    ldr x0, [sp, #112]
    mov w1, #0
    bl s_load_yaml_layer
    tbnz x0, #63, .su_maybe_io_fault
    b .su_cfg_proj
1:  mov x0, x21
    mov x1, x22
    ADDR x2, str_home_bd
    mov x3, #22
    add x4, sp, #112
    bl s_path_join
    ldr x0, [sp, #112]
    mov w1, #0
    bl s_load_yaml_layer
    tbnz x0, #63, .su_maybe_io_fault

.su_cfg_proj:
    // 5c. <SU_DIR>/config.yaml
    ldp x0, x1, [x19, #SU_DIR]
    ADDR x2, str_config_yaml
    mov x3, #11
    add x4, sp, #112
    bl s_path_join
    ldr x0, [sp, #112]
    mov w1, #1                      // record SC_PROJ_INHERITED
    bl s_load_yaml_layer
    ldr x1, [sp, #112]
    bl s_dir_shut
    tbnz x0, #63, .su_maybe_io_fault

    // 5d. Env layer (BD_* + 4 BEADS_* aliases)
    bl SYM(env_dies)
    bl s_load_env_layer

    // 5e. Parse <SU_DIR>/metadata.json: br reads it when it has all the settings, so an error in a config.yaml comes first
.su_load_meta:
    ADDR x0, mval_beads_db
    mov x1, #8
    stp x0, x1, [x20, #SC_META_DB_P]
    ldp x0, x1, [x19, #SU_DIR]
    ADDR x2, str_metadata_json
    mov x3, #13
    add x4, sp, #112
    bl s_path_join
    ldr x0, [sp, #112]
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    add x2, sp, #128
    bl s_map_reg
    ldr x1, [sp, #112]
    bl s_dir_shut
    tbnz x0, #63, .su_maybe_io_fault
    cbnz x0, .su_meta_done           // ENOENT -> defaults
    ldp x0, x1, [sp, #128]
    bl s_take_metadata
    cbz x0, .su_meta_done
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #128]
    bl SYM(error_metadata_json)
    cmp x0, #0
    b.le 8151f
    mov x1, x21
    bl SYM(fault_keep)
    b .su_fail
8151:
    ADDR x9, SYM(g_ctx)
    str x21, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
    b .su_fail

.su_meta_done:
    mov w9, #1
    strb w9, [x20, #SC_READ]
    // 5f. Resolve typed settings from g_setup_cfg
    // no_db
    mov x0, x20
    ADDR x1, ck_no_db
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 201f
    mov x0, x20
    ADDR x1, ck_no_dot_db
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 202f
201: ldp x0, x1, [sp, #112]
    bl s_parse_bool_str
    cmp x0, #1
    b.ne 202f
    mov w0, #1
    strb w0, [x20, #SC_NO_DB]
202: ldr x2, [sp, #200]             // ctx_flags
    tbz x2, #1, 203f                // F_NO_DB
    mov w0, #1
    strb w0, [x20, #SC_NO_DB]

203: // no_auto_import: sync.auto_import / sync.auto.import (inverted) else no_auto_import / no.auto.import
    mov x0, x20
    ADDR x1, ck_sync_ai
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 204f
    mov x0, x20
    ADDR x1, ck_sync_a_dot_i
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 205f
204: ldp x0, x1, [sp, #112]
    bl s_parse_bool_str
    tbnz x0, #63, 205f
    eor w0, w0, #1
    strb w0, [x20, #SC_NO_AUTO_IMPORT]
    b 207f
205: mov x0, x20
    ADDR x1, ck_no_ai
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 206f
    mov x0, x20
    ADDR x1, ck_no_a_dot_i
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 207f
206: ldp x0, x1, [sp, #112]
    bl s_parse_bool_str
    cmp x0, #1
    b.ne 207f
    mov w0, #1
    strb w0, [x20, #SC_NO_AUTO_IMPORT]
207: bl SYM(part_no_sync)
    cbnz x0, 2071f
    mov w0, #OPT_NO_AUTO_IMPORT
    bl SYM(line_global)
    cbnz x0, 2071f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbz x0, 208f
2071: mov w0, #1
    strb w0, [x20, #SC_NO_AUTO_IMPORT]

208: // no_auto_flush: sync.auto_flush / sync.auto.flush (inverted) else no_auto_flush / no.auto.flush
    mov x0, x20
    ADDR x1, ck_sync_af
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 209f
    mov x0, x20
    ADDR x1, ck_sync_a_dot_f
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 210f
209: ldp x0, x1, [sp, #112]
    bl s_parse_bool_str
    tbnz x0, #63, 210f
    eor w0, w0, #1
    strb w0, [x20, #SC_NO_AUTO_FLUSH]
    b 212f
210: mov x0, x20
    ADDR x1, ck_no_af
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 211f
    mov x0, x20
    ADDR x1, ck_no_a_dot_f
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 212f
211: ldp x0, x1, [sp, #112]
    bl s_parse_bool_str
    cmp x0, #1
    b.ne 212f
    mov w0, #1
    strb w0, [x20, #SC_NO_AUTO_FLUSH]
212: bl SYM(part_no_sync)
    cbnz x0, 2121f
    mov w0, #OPT_NO_AUTO_FLUSH
    bl SYM(line_global)
    cbz x0, 213f
2121: mov w0, #1
    strb w0, [x20, #SC_NO_AUTO_FLUSH]

213: // history_enabled (default 1): sync.history_enabled / sync.history.enabled else !no_history / !no.history
    mov x0, x20
    ADDR x1, ck_sync_he
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 214f
    mov x0, x20
    ADDR x1, ck_sync_h_dot_e
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 215f
214: ldp x0, x1, [sp, #112]
    bl s_parse_bool_str
    tbnz x0, #63, 215f
    strb w0, [x20, #SC_HISTORY_ENABLED]
    b 217f
215: mov x0, x20
    ADDR x1, ck_no_hist
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 216f
    mov x0, x20
    ADDR x1, ck_no_dot_hist
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 217f
216: ldp x0, x1, [sp, #112]
    bl s_parse_bool_str
    tbnz x0, #63, 217f
    eor w0, w0, #1
    strb w0, [x20, #SC_HISTORY_ENABLED]

217: // lock_timeout (CLI --lock-timeout wins over config lock_timeout)
    mov w0, #OPT_LOCK_TIMEOUT
    bl SYM(line_global)
    cbz x0, 218f
    mov x21, x0
    bl s_c_len
    mov x1, x0
    mov x0, x21
    add x2, x20, #SC_LOCK_TIMEOUT
    bl s_parse_u64_trimmed
    strb w0, [x20, #SC_HAS_LOCK_TIMEOUT]
    b 219f
218: mov x0, x20
    ADDR x1, ck_lock_timeout
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 219f
    ldp x0, x1, [sp, #112]
    add x2, x20, #SC_LOCK_TIMEOUT
    bl s_parse_u64_trimmed
    strb w0, [x20, #SC_HAS_LOCK_TIMEOUT]

219: // actor (trimmed non-empty)
    mov x0, x20
    ADDR x1, ck_actor
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 220f
    ldp x0, x1, [sp, #112]
    bl s_trim_uni_impl
    cbz x1, 220f
    bl s_dup_z
    stp x0, x1, [x20, #SC_ACTOR_P]

220: // db override: s_cfg_insert has kept it
    // display.color / display_color (startup then runtime)
    mov x0, x20
    ADDR x1, ck_disp_dot_col
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 222f
    mov x0, x20
    ADDR x1, ck_disp_col
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 222f
    add x0, x20, #SC_RUN_P
    ADDR x1, ck_disp_dot_col
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 222f
    add x0, x20, #SC_RUN_P
    ADDR x1, ck_disp_col
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 223f
222: ldp x0, x1, [sp, #112]
    bl s_parse_bool_str
    tbnz x0, #63, 223f
    strb w0, [x20, #SC_DISPLAY_COLOR]

223: // inherited_context enabled (BR_INHERITED_CONTEXT overrides config.yaml)
    ldrb w0, [x20, #SC_HAS_BR_INH]
    cbz w0, 2231f
    ldrb w0, [x20, #SC_BR_INH_VAL]
    b 2232f
2231: ldrb w0, [x20, #SC_PROJ_INHERITED]
2232: strb w0, [x20, #SC_INHERITED_ENABLED]

    // issue_prefix / prefix (runtime layer)
    add x0, x20, #SC_RUN_P
    ADDR x1, ckey_issue_prefix
    add x2, sp, #112                // ip STR
    bl s_cfg_find_vec
    mov x21, x0                     // has_ip
    add x0, x20, #SC_RUN_P
    ADDR x1, ckey_prefix
    add x2, sp, #128                // sp STR
    bl s_cfg_find_vec
    mov x22, x0                     // has_sp
    orr x0, x21, x22
    cbz x0, .su_resolve_paths
    mov w0, #1
    strb w0, [x20, #SC_HAS_CONFIGURED_PFX]
    // Winning prefix: ip if present else sp; record SC_PREFIX_UNUSABLE = 1 if winning is unusable,
    // or 2 if winning is usable while secondary sp is unusable (conservative NOT_MINE).
    cbz x21, 224f
    ldp x0, x1, [sp, #112]
    stp x0, x1, [x20, #SC_ISSUE_PFX_P]
    bl SYM(yaml_is_usable_prefix)
    cbnz x0, 2241f
    mov w0, #1
    strb w0, [x20, #SC_PREFIX_UNUSABLE]
    b .su_resolve_paths
2241: cbz x22, 225f
    ldp x0, x1, [sp, #128]
    bl SYM(yaml_is_usable_prefix)
    cbnz x0, 225f
    mov w0, #2
    strb w0, [x20, #SC_PREFIX_UNUSABLE]
    b .su_resolve_paths
224: ldp x0, x1, [sp, #128]
    stp x0, x1, [x20, #SC_ISSUE_PFX_P]
    bl SYM(yaml_is_usable_prefix)
    cbnz x0, 225f
    mov w0, #1
    strb w0, [x20, #SC_PREFIX_UNUSABLE]
    b .su_resolve_paths
225: ldp x0, x1, [x20, #SC_ISSUE_PFX_P]
    add x2, x19, #SU_PREFIX
    bl s_normalize_prefix

    // 6. Resolve final SU_DB (with --db it is known) and SU_JSONL
.su_resolve_paths:
    ldrb w9, [x20, #SC_ONLY_PATHS]
    cbz w9, 1f
    ldp x0, x1, [x20, #SC_META_DB_P]
    stp x0, x1, [x19, #SU_DB]
    ldp x0, x1, [x20, #SC_META_JSONL_P]
    stp x0, x1, [x19, #SU_JSONL]
    mov x0, #0
    b .su_ret
1:  ldrb w0, [x20, #SC_HAS_CLI_DB]
    cbnz w0, .su_jsonl_resolve

    // 6a. SU_DB
    ldp x21, x22, [x20, #SC_DB_OV_P]
    cbz x21, .su_db_from_meta
    // db: / BD_DB: a whole path as it stands there, with the file beside it. In the tracker's own folder it's the same as its name alone
    ldrb w3, [x21]
    CMP_ABS x21, w3
    b.ne 105f
    mov x0, x21
    mov x1, x22
    bl s_dup_z
    stp x0, x1, [x19, #SU_DB]
    add x2, sp, #112
    add x3, sp, #128
    bl s_split_parent_file
    cbz x0, .su_fail
    ldp x0, x1, [sp, #112]
    cbz x1, .su_fail                // a file in "/"
    bl s_dup_z
    add x1, sp, #448
    bl SYM(sys_stat)
    cbnz x0, 13f
    add x9, sp, #448
    LOAD_DEV_INO x4, x5, x9
    ldp x6, x7, [x20, #SC_DIR_DEV]
    cmp x4, x6
    b.ne 13f
    cmp x5, x7
    b.ne 13f
    ldp x21, x22, [sp, #128]
105:
    // Join onto canonical SU_DIR (matching br's canonical beads_dir.join(db_val))
    ldr x0, [x19, #SU_DIR]
    add x1, sp, #144
    bl SYM(policy_canonical_path)
    cbz x0, 11f
    ldp x0, x1, [x19, #SU_DIR]
    b 12f
11: ldp x0, x1, [sp, #144]
12: mov x2, x21
    mov x3, x22
    add x4, x19, #SU_DB
    bl s_path_join
13: // Split parent/file and verify parent dir exists
    add x0, x19, #SU_DB
    bl s_follow_link
    ldp x0, x1, [x19, #SU_DB]
    add x2, sp, #112                // parent STR
    add x3, sp, #128                // file STR
    bl s_split_parent_file
    cbz x0, .su_fail
    ldp x0, x1, [sp, #112]
    bl s_dup_z
    stp x0, x1, [x20, #SC_DB_PARENT_P]
    add x1, sp, #448
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 15f                        // missing db: parent dir -> defer to .su_guards
    tbnz x0, #63, .su_fail
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w4, w3, #S_IFMT
    cmp w4, #S_IFDIR
    b.ne .su_fail
    str w3, [x20, #SC_DB_PAR_MODE]
    LOAD_DEV_INO x4, x5, x9
    stp x4, x5, [x20, #SC_DB_PAR_DEV]
    ldp x0, x1, [sp, #128]
    bl s_dup_z
    stp x0, x1, [x20, #SC_DB_FILE_P]
    b .su_jsonl_resolve
15: mov w9, #1
    strb w9, [x20, #SC_DB_PAR_MISSING]
    ldp x0, x1, [x19, #SU_DB]
    stp x0, x1, [x20, #SC_DB_RAW_P]
    ldp x0, x1, [sp, #128]
    bl s_dup_z
    stp x0, x1, [x20, #SC_DB_FILE_P]
    b .su_jsonl_resolve

.su_db_from_meta:
    ldp x21, x22, [x20, #SC_META_DB_P]
    mov x3, #0
2:  cmp x3, x22
    b.hs 25f
    ldrb w4, [x21, x3]
    CMP_SEP w4
    b.eq 21f
    add x3, x3, #1
    b 2b
21: cbz x3, 23f                     // it names a folder, too: a whole path, or one from the tracker's folder
    ldr x0, [x20, #SC_ENV_BEADS_CACHE]
    cbz x0, 22f
    ldrb w1, [x0]
    cbnz w1, 25f
22: ldr x0, [x19, #SU_DIR]
    add x1, sp, #144
    bl SYM(policy_canonical_path)
    cbnz x0, .su_fail
    ldp x0, x1, [sp, #144]
    mov x2, x21
    mov x3, x22
    add x4, x19, #SU_DB
    bl s_path_join
    mov w9, #2
    b 24f
23: mov x0, x21
    mov x1, x22
    bl s_dup_z
    stp x0, x1, [x19, #SU_DB]
    mov w9, #2
    b 24f
25: // Check non-empty BEADS_CACHE_DIR (util::resolve_cache_dir: non-empty raw env path)
    ldr x0, [x20, #SC_ENV_BEADS_CACHE]
    cbz x0, 3f
    ldrb w1, [x0]
    cbz w1, 3f
    bl s_c_len
    mov x1, x0
    ldr x0, [x20, #SC_ENV_BEADS_CACHE]
    mov x2, x21
    mov x3, x22
    add x4, x19, #SU_DB
    bl s_path_join
    mov w9, #1
24: strb w9, [x20, #SC_DB_FROM_CACHE]
    ldp x0, x1, [x19, #SU_DB]
    stp x0, x1, [x20, #SC_DB_RAW_P]
    add x2, sp, #112                // parent STR
    add x3, sp, #128                // file STR
    bl s_split_parent_file
    cbz x0, .su_fail
    ldp x0, x1, [sp, #128]
    bl s_dup_z
    mov x21, x0
    mov x22, x1
    ldp x0, x1, [sp, #112]
    bl s_dup_z
    stp x0, x1, [x20, #SC_DB_PARENT_P]
    add x1, sp, #448
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 27f
    tbnz x0, #63, .su_fail
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w4, w3, #S_IFMT
    cmp w4, #S_IFDIR
    b.ne .su_fail
    str w3, [x20, #SC_DB_PAR_MODE]
    LOAD_DEV_INO x4, x5, x9
    stp x4, x5, [x20, #SC_DB_PAR_DEV]
    ldp x6, x7, [x20, #SC_DIR_DEV]
    cmp x4, x6
    b.ne 26f
    cmp x5, x7
    b.eq 265f
26: mov w9, #DB_PLACE_EXTERNAL
    strb w9, [x20, #SC_DB_PLACE]
265: stp x21, x22, [x20, #SC_DB_FILE_P]
    b .su_jsonl_resolve
27: mov w9, #1
    strb w9, [x20, #SC_DB_PAR_MISSING]
    mov w9, #DB_PLACE_EXTERNAL
    strb w9, [x20, #SC_DB_PLACE]
    stp x21, x22, [x20, #SC_DB_FILE_P]
    b .su_jsonl_resolve
3:  ldp x0, x1, [x19, #SU_DIR]
    mov x2, x21
    mov x3, x22
    add x4, x19, #SU_DB
    bl s_path_join
    ldp x0, x1, [x19, #SU_DIR]
    stp x0, x1, [x20, #SC_DB_PARENT_P]
    ldr w3, [x20, #SC_DIR_MODE]
    str w3, [x20, #SC_DB_PAR_MODE]
    ldp x4, x5, [x20, #SC_DIR_DEV]
    stp x4, x5, [x20, #SC_DB_PAR_DEV]
    stp x21, x22, [x20, #SC_DB_FILE_P]

.su_jsonl_resolve:
    // 6b. SU_JSONL: BEADS_JSONL > metadata.jsonl_export > db: sibling > <SU_DIR>/(issues|beads).jsonl
    ldr x21, [x20, #SC_ENV_BEADS_JSONL]
    cbz x21, .su_jsonl_meta
    mov x0, x21
    bl s_c_len
    mov x1, x0
    mov x0, x21
    bl s_trim_uni_impl
    cbz x1, .su_jsonl_meta
    cmp x0, x21                     // `br` takes blanks around it as a part of the path
    b.ne .su_fail
    ldrb w2, [x0, x1]
    cbnz w2, .su_fail
    bl s_dup_z
.su_jsonl_full:
    stp x0, x1, [sp, #112]          // full BEADS_JSONL path
    // Non-storage inspection commands (where, info, config list/get/path) accept BEADS_JSONL anywhere (even with '..' or outside .beads).
    ldr x9, [sp, #192]              // cmd_id
    cmp x9, #CMD_WHERE
    b.eq 1f
    cmp x9, #CMD_INFO
    b.eq 1f
    cmp x9, #CMD_CONFIG_LIST
    b.eq 1f
    cmp x9, #CMD_CONFIG_GET
    b.eq 1f
    cmp x9, #CMD_CONFIG_PATH
    b.eq 1f
    bl s_has_dots
    cbnz x0, .su_fail               // `br` refuses to read or write it, each command in its own words
    ldp x0, x1, [sp, #112]
    // Validate boundary: parent dir must be inside SU_DIR (by walking up to SC_DIR_DEV/INO)
    add x2, sp, #128                // parent
    add x3, sp, #144                // file
    bl s_split_parent_file
    cbz x0, .su_fail
    ldp x0, x1, [sp, #128]
    ldp x2, x3, [x20, #SC_DIR_DEV]
    bl s_is_inside_dir
    cbnz x0, 1f
    // BEADS_JSONL outside SU_DIR. `br` asks where it lies only if it's there, if it writes it, or with --no-db
    ldr x0, [sp, #192]              // cmd_id
    cmp x0, #CMD_SYNC
    b.ne 15f
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [sp, #128]
    bl s_sync_ext
    tbnz x0, #63, .su_fail
    strb w0, [x20, #SC_JSONL_EXT]
    cmp x0, #XJ_GIT                 // 0: it is as good as the tracker's own then, if it is a plain file, or none yet in a folder that is there
    b.ls 1f
    b 2f                            // walk parent dir so .beads/none/y.jsonl stays NOT_MINE
15: ldr x0, [sp, #112]
    add x1, sp, #448
    bl SYM(sys_stat)
    tbz x0, #63, 3f
    cmn x0, #AT_ENOENT
    b.ne .su_fail
    ldr x0, [sp, #192]
    bl SYM(setup_cmd_is_write)
    ldrb w9, [x20, #SC_NO_DB]
    cbnz w9, 2f
    cbz x0, 151f
    ldr x9, [sp, #200]              // one that changes something in the database finds out when it wants to export
    tbnz x9, #1, 2f                 // F_NO_DB
    mov w9, #1
    strb w9, [x20, #SC_JSONL_REFUSED]
151:
    ldr x9, [sp, #200]
    tbz x9, #1, 1f                  // F_NO_DB
2:  ldp x0, x1, [sp, #128]          // check parent dir; if missing, walk up to nearest existing ancestor
    cbz x1, 3f
21: bl s_dup_z
    add x1, sp, #448
    bl SYM(sys_stat)
    tbz x0, #63, 22f                // ancestor exists
    cmn x0, #AT_ENOENT
    b.ne .su_fail
    ldp x0, x1, [sp, #128]
    add x2, sp, #128                // parent
    add x3, sp, #144                // leaf
    bl s_split_parent_file
    cbz x0, .su_fail
    ldp x0, x1, [sp, #128]
    cbnz x1, 21b
22: ldp x0, x1, [sp, #128]
    ldp x2, x3, [x20, #SC_DIR_DEV]
    bl s_is_inside_dir
    cbnz x0, .su_fail               // lexically inside .beads with missing folder -> canonicalize error
3:  ldr x0, [sp, #192]
    cmp x0, #CMD_SYNC
    b.eq 31f
    bl s_says_opens_of
    cbz x0, .su_fail
31: ldp x0, x1, [sp, #112]
    bl s_has_git_comp
    cbnz x0, .su_fail
    mov w9, #1
    strb w9, [x20, #SC_JSONL_OUTSIDE]
1:  ldp x0, x1, [sp, #112]
    stp x0, x1, [x19, #SU_JSONL]
    mov w9, #1
    strb w9, [x20, #SC_JSONL_NAMED]
    b .su_jsonl_way

.su_jsonl_meta:
    ldp x21, x22, [x20, #SC_META_JSONL_P]
    cbz x21, .su_jsonl_db_or_def
    mov x0, x21
    mov x1, x22
    ADDR x2, mval_issues_jsonl
    bl s_memeq_c
    cbnz x0, .su_jsonl_db_or_def
    mov x0, x21
    mov x1, x22
    bl s_is_excluded_jsonl
    cbnz x0, .su_jsonl_db_or_def
    mov x0, x21
    mov x1, x22
    bl s_has_dots
    cbnz x0, .su_jsonl_dots
    cbz x22, 2f
    ldrb w9, [x21]
    CMP_ABS x21, w9
    b.ne 2f
    mov x0, x21
    mov x1, x22
    add x2, sp, #128                // parent
    add x3, sp, #144                // file
    bl s_split_parent_file
    cbz x0, .su_fail
    ldp x0, x1, [sp, #128]
    ldp x2, x3, [x20, #SC_DIR_DEV]
    bl s_is_inside_dir
    cbnz x0, 2f
    mov x0, x21                     // outside the tracker's folder: as BEADS_JSONL
    mov x1, x22
    bl s_dup_z
    b .su_jsonl_full
2:  ldp x0, x1, [x19, #SU_DIR]
    mov x2, x21
    mov x3, x22
    add x4, x19, #SU_JSONL
    bl s_path_join
.su_jsonl_way:                      // `br` neither reads nor writes the file through a linked folder
    ldrb w9, [x20, #SC_JSONL_EXT]
    cbnz w9, .su_guards
    ldp x0, x1, [x19, #SU_JSONL]
    bl s_jsonl_name_kind
    strb w0, [x20, #SC_JSONL_NAME]
    ldr x0, [sp, #192]
    cmp x0, #CMD_SYNC
    b.eq 5f
    bl SYM(setup_cmd_opens_storage)
    cbz x0, .su_guards
5:  mov x0, x19
    bl s_jsonl_by_link
    cbnz x0, .su_fail
    b .su_guards

.su_jsonl_dots:                     // `br` lets nobody read or write a file that is there by such a name, and tells `where` where it is
    ldr x0, [sp, #192]
    cmp x0, #CMD_SYNC
    b.eq 1f
    cmp x0, #CMD_WHERE
    b.eq 1f
    cmp x0, #CMD_INFO
    b.eq 1f
    cmp x0, #CMD_CONFIG_SET         // these never look at it
    b.eq 1f
    cmp x0, #CMD_CONFIG_EDIT
    b.eq 1f
    cmp x0, #CMD_CONFIG_DELETE
    b.eq 1f
    cmp x0, #CMD_CONFIG_LIST        // these open it as it's spelled, and take the prefix out of it
    b.eq 11f
    cmp x0, #CMD_CONFIG_GET
    b.eq 11f
    bl s_says_opens_of
    cbz x0, .su_fail
    b 1f
11:
#ifdef OS_WIN
    b .su_fail
#endif
    ldrb w9, [x21]
    CMP_ABS x21, w9
    b.eq .su_fail
    ldp x0, x1, [x19, #SU_DIR]
    mov x2, x21
    mov x3, x22
    add x4, x19, #SU_JSONL
    bl s_path_join
    b .su_guards
1:  ldrb w9, [x21]
    CMP_ABS x21, w9
    b.eq .su_fail
    ldp x0, x1, [x19, #SU_DIR]
    ldrb w9, [x0]                   // `where` and `info` tell what is there
    CMP_ABS x0, w9
    b.eq 2f
    bl s_dup_z
    add x1, sp, #112
    bl SYM(policy_canonical_path)
    cbnz x0, .su_fail
    ldp x0, x1, [sp, #112]
2:  mov x2, x21
    mov x3, x22
    add x4, x20, #SC_JSONL_RAW
    bl s_path_join
    add x0, x20, #SC_JSONL_RAW
    add x1, x19, #SU_JSONL
    bl SYM(path_lexical)
    cbnz x0, .su_fail
    ldr x0, [x20, #SC_JSONL_RAW]    // both spellings have to lead to one file, or both to none
    add x1, sp, #448
    bl SYM(sys_stat)
    mov x23, x0
    add x9, sp, #448
    LOAD_DEV_INO x21, x22, x9
    ldr x0, [x19, #SU_JSONL]
    add x1, sp, #448
    bl SYM(sys_stat)
    cmp x0, x23
    b.eq 24f
    cmn x23, #AT_ENOENT             // through a folder that isn't there: only the path as it is spelled counts, and leads to nothing
    b.ne .su_fail
    cbnz x0, .su_fail
    mov x0, x23
24: cbz x0, 25f
    ldr x0, [sp, #192]
    cmp x0, #CMD_INFO
    b.eq 241f
    cmp x0, #CMD_WHERE
    b.ne 3f
241: ldp x0, x1, [x20, #SC_JSONL_RAW]        // one that isn't there `br` names as it's spelled
    stp x0, x1, [x19, #SU_JSONL]
    b 3f
25: add x9, sp, #448
    LOAD_DEV_INO x10, x11, x9
    cmp x10, x21
    b.ne .su_fail
    cmp x11, x22
    b.ne .su_fail
3:  ldp x0, x1, [x19, #SU_JSONL]
    add x2, sp, #128                // parent
    add x3, sp, #144                // file
    bl s_split_parent_file
    cbz x0, .su_fail
    ldp x0, x1, [sp, #128]
    ldp x2, x3, [x20, #SC_DIR_DEV]
    bl s_is_inside_dir
    mov w9, #(JN_BAD | JN_SYNC)
    orr w9, w9, #JN_DOTS
    cbz x0, 4f
    orr w9, w9, #JN_INSIDE
4:  strb w9, [x20, #SC_JSONL_NAME]
    mov x0, x19
    bl s_jsonl_by_link
    cbnz x0, .su_fail
    cbz x23, .su_guards
    ldr x0, [x19, #SU_JSONL]
    add x1, sp, #448
    bl SYM(sys_stat)
    cbnz x0, .su_guards
    ldp x0, x1, [x20, #SC_JSONL_RAW]
    stp x0, x1, [x19, #SU_JSONL]
    b .su_guards

.su_jsonl_db_or_def:
    // Base dir is SU_DIR when BEADS_CACHE_DIR was used (no --db/db: override), else SC_DB_PARENT
    ldrb w0, [x20, #SC_DB_FROM_CACHE]
    cbnz w0, 31f
    ldrb w0, [x20, #SC_HAS_CLI_DB]
    cbz w0, 3f
    ldrb w0, [x20, #SC_DB_PLACE]
    cmp w0, #DB_PLACE_EXTERNAL
    b.eq 3f
    ldp x0, x1, [x19, #SU_DIR]
    stp x0, x1, [x20, #SC_DB_PARENT_P]
3:  ldp x23, x24, [x20, #SC_DB_PARENT_P]
    ldrb w0, [x20, #SC_HAS_CLI_DB]
    strb w0, [x20, #SC_JSONL_BY_DB]
    b 32f
31: ldp x23, x24, [x19, #SU_DIR]
32: mov x0, x23
    mov x1, x24
    ADDR x2, mval_issues_jsonl
    mov x3, #12
    add x4, sp, #112                // primary STR
    bl s_path_join
    ldr x0, [sp, #112]
    bl s_stat_is_reg_follow
    cbnz x0, 1f
    mov x0, x23
    mov x1, x24
    ADDR x2, mval_beads_jsonl
    mov x3, #11
    add x4, sp, #128                // fallback STR
    bl s_path_join
    ldr x0, [sp, #128]
    bl s_stat_is_reg_follow
    cbz x0, 1f
    ldp x0, x1, [sp, #128]
    stp x0, x1, [x19, #SU_JSONL]
    b .su_guards
1:  ldp x0, x1, [sp, #112]
    stp x0, x1, [x19, #SU_JSONL]

    // 7. Apply config flags & safety guards for existing handlers
.su_guards:
    ldp x21, x22, [sp, #192]        // x21 = cmd_id, x22 = ctx_flags

    // 7a. If config/env sets no_db: set F_NO_DB in g_ctx (cmd_show.S now checks F_NO_DB after setup_open!)
    ldrb w0, [x20, #SC_NO_DB]
    cbz w0, .su_g_db_par
    orr x22, x22, #F_NO_DB
    str x22, [sp, #200]
    ADDR x1, SYM(g_ctx)
    str x22, [x1, #CTX_FLAGS]

.su_g_db_par:
    ldrb w9, [x20, #SC_DIR_SHUT]
    cbnz w9, .su_dir_shut
    // 7b. Missing DB parent dir (BEADS_CACHE_DIR, --db, config db: / BD_DB)
    ldrb w0, [x20, #SC_DB_PAR_MISSING]
    cbz w0, 1f
    tbz x22, #1, .su_fault_db_par_missing
    ldr x0, [x20, #SC_OVERRIDE_DIR]
    cbnz x0, .su_fault_db_par_missing       // another tracker's locks br takes also with --no-db
    cmp x21, #CMD_WHERE
    b.eq .su_g_color                // where --no-db succeeds even when DB parent is absent!
    ldrb w0, [x20, #SC_DB_FROM_CACHE]
    cbz w0, 2f
    mov x0, x21
    bl SYM(setup_cmd_is_write)
    cbnz x0, .su_fault_db_par_missing
    b .su_g_color                   // issues.jsonl isn't there, and is all that it reads
2:  ldrb w0, [x20, #SC_HAS_CLI_DB]
    cbz w0, .su_fail
    mov x0, x21
    bl SYM(setup_cmd_is_write)
    cbnz x0, .su_fault_db_par_missing       // a write takes its locks first, and that needs the folder
    mov x23, #0
    cmp x21, #CMD_SHOW
    b.eq .su_fault_show_file
    b .su_fault_jsonl_traverse
1:
.su_g_color:
.su_probe_db:
    tbz x22, #1, .su_probe_db_go    // !F_NO_DB -> probe DB
    mov x0, x21
    bl s_cmd_is_pure_read
    cbnz x0, .su_probe_jsonl        // read-only --no-db ignores beads.db completely!
    cmp x21, #CMD_SYNC
    b.ne .su_probe_db_go
    bl s_sync_argv_mode
    cmp x0, #2                      // sync --status --no-db skips DB probe (sy_beside reports SF_B_FOREIGN)
    b.eq .su_probe_jsonl
.su_probe_db_go:
    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_DB]
    add x2, sp, #448
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq .su_probe_jsonl
    tbnz x0, #63, .su_fail
    mov w0, #1
    strb w0, [x20, #SC_DB_EXISTS]
    add x9, sp, #448
    LOAD_MODE w2, x9
    and w3, w2, #S_IFMT
    cmp w3, #S_IFREG
    b.ne .su_probe_db_bad
    ldr x0, [x19, #SU_DB]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #E_ACCES
    b.eq .su_probe_db_bad
    tbnz x0, #63, .su_fail
    mov x23, x0
    add x1, sp, #448
    bl SYM(sys_fstat)
    tbnz x0, #63, .su_probe_db_close_fail
    add x9, sp, #448
    LOAD_MODE w2, x9
    and w3, w2, #S_IFMT
    cmp w3, #S_IFREG
    b.ne .su_probe_db_close_bad
    mov w0, #1
    str w0, [x19, #SU_HAS_DB]
    str w2, [x20, #SC_DB_MODE]
    ldr w3, [x9, #STAT_GID_OFF]
    str w3, [x20, #SC_DB_GID]
#ifdef OS_MAC
    ldrh w3, [x9, #STAT_LINKS_OFF]
#else
    ldr w3, [x9, #STAT_LINKS_OFF]
#endif
    cmp w3, #1
    b.eq .su_probe_db_close_ok
    // nlink != 1: without F_NO_DB -> SC_DB_BAD. With F_NO_DB, br ignores non-SQLite (<16B or non-magic) files
    tbz x22, #1, .su_probe_db_names
    mov x0, x23
    add x1, sp, #448
    mov x2, #16
    bl SYM(sys_read)
    tbnz x0, #63, .su_probe_db_close_bad
    cmp x0, #16
    b.lo .su_probe_db_close_ok
    add x0, sp, #448
    ADDR x1, s_sqlite_magic
    mov x2, #16
    bl SYM(k_equal)
    cbz x0, .su_probe_db_close_ok
.su_probe_db_names:                 // br reads it all the same, unless the engine's own files name another database
    ldp x0, x1, [x19, #SU_DB]
    bl SYM(recover_ours)
    cbnz x0, .su_probe_db_close_ok
    ADDR x9, SYM(g_rc_unwritten)    // with an empty record br looks at the WAL first where it would have to make an older database anew: not ported
    ldr x9, [x9]
    cbz x9, .su_probe_db_close_bad
    ldr x0, [x19, #SU_DB]
    bl s_db_header_ver
    cmp x0, #19
    b.lo .su_probe_db_close_fail
    b .su_probe_db_close_bad
.su_probe_db_close_ok:
    mov x0, x23
    bl SYM(sys_close)
    // If BR_DISABLE_READ_ONLY_FAST_OPEN=1 and !F_NO_DB, DB must be writable (0600)
    ldrb w0, [x20, #SC_FAST_OPEN_DISABLED]
    cbz w0, .su_probe_jsonl
    tbnz x22, #1, .su_probe_jsonl
    ldr w2, [x20, #SC_DB_MODE]
    and w3, w2, #0600
    cmp w3, #0600
    b.eq .su_probe_jsonl
    b .su_probe_db_bad
.su_probe_db_close_fail:
    mov x0, x23
    bl SYM(sys_close)
    b .su_fail
.su_probe_db_close_bad:
    mov x0, x23
    bl SYM(sys_close)
.su_probe_db_bad:
    mov w0, #1
    strb w0, [x20, #SC_DB_BAD]

    // 7e. Probe SU_JSONL (refuse live symlink / dir / FIFO; dead symlink rejected on ready/blocked/writes)
.su_probe_jsonl:
    ldr x9, [x20, #SC_OVERRIDE_DIR]
    cbnz x9, 18f                    // only the command's own tracker is asked for that
    mov x0, x19
    ldrb w1, [x20, #SC_FAST_OPEN_DISABLED]
    bl SYM(recover_startup)         // before the rest of its refusals `br` asks for a WAL whose index is lost
18:
    ldrb w9, [x20, #SC_DB_BAD]
    cbz w9, 19f
    tbz x22, #1, 19f                // F_NO_DB: what changes something looks at the place of the database first, and locks nothing
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, 19f
    bl s_changes
    cbz x0, 19f
    mov x0, x19
    add x1, sp, #112
    bl SYM(file_check_db_leaf_err)
    cbnz x0, .su_fault_odd_db
19: add x0, sp, #112
    bl s_db_shut
    cbnz x0, .su_fault_db_shut
    ldrb w9, [x20, #SC_JSONL_EXT]
    cbz w9, 196f
    ADDR x0, opt_s_additive         // this one looks at the database first
    bl s_argv_has
    ldrb w9, [x20, #SC_JSONL_EXT]
    cbz x0, 197f
    cmp w9, #XJ_NODIR
    b.eq 191f
    mov w9, #1
    str w9, [x19, #SU_HAS_JSONL]
    b .su_check_prefix
197: cmp w9, #XJ_NODIR
    b.ne .su_fault_sync_jsonl_outside
    bl s_sync_kind
    tbnz x22, #1, 198f              // F_NO_DB
    cmp x0, #SK_STATUS
    b.eq 191f
    cmp x0, #SK_WITNESS             // this one never opens it
    b.eq .su_fault_sync_jsonl_outside
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, .su_fault_sync_jsonl_outside
    bl s_db_opens
    cbz x0, 191f
    b .su_fault_sync_jsonl_outside
198: cmp x0, #SK_FLUSH
    b.eq .su_fail
    cmp x0, #SK_MERGE
    b.eq .su_fail
    b .su_fault_sync_jsonl_outside
196:
    bl s_jn_through_none
    cbnz x0, .su_fail
    ldrb w9, [x20, #SC_JSONL_NAME]
    tst w9, #(JN_SYNC | JN_ODD)
    b.eq 192f
    cmp x21, #CMD_SYNC              // it looks at the name before anything else, whether the file is there or not
    b.ne 192f
    tbnz w9, #4, .su_fail           // JN_ODD_ALL
    ADDR x0, opt_s_additive         // this one asks for the database first, and has its own words for the file
    bl s_argv_has
    cbnz x0, .su_jn_additive
    bl s_sync_kind
    cbnz x0, 195f
    ADDR x0, opt_s_mig_src
    bl s_argv_has
    cbnz x0, 195f
    ldrb w9, [x20, #SC_JSONL_NAME]
    and w9, w9, #(JN_DOTS | JN_INSIDE)
    cmp w9, #JN_DOTS
    b.ne .su_fail                   // another mode, none or several
195: bl s_jn_leads_back             // a name with dots that comes out in the folder: what only looks reads it, or says that there is none
    cbz x0, .su_fault_jsonl_name
    bl s_sync_kind
    cmp x0, #SK_WITNESS             // this one never asks where the file is
    b.eq .su_jn_spelled
    tbnz x22, #1, .su_fault_jsonl_name      // F_NO_DB
    str x0, [sp, #112]
    ldr x0, [x19, #SU_JSONL]
    add x1, sp, #448
    bl SYM(sys_stat)
    ldr x9, [sp, #112]
    cmp x9, #SK_STATUS
    b.eq .su_jn_status
    cmp x9, #SK_RECONCILE
    b.eq .su_jn_gone
    cmp x9, #SK_PLAN
    b.ne .su_fault_jsonl_name
.su_jn_gone:
    cbz x0, .su_fault_jsonl_name
    b .su_jn_spelled
.su_jn_status:                      // without a database it would be taken in first
    cbnz x0, .su_jn_spelled
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, .su_fault_jsonl_name
.su_jn_spelled:                     // `br` opens it, and names it, as it is spelled
    ldp x0, x1, [x20, #SC_JSONL_RAW]
    stp x0, x1, [x19, #SU_JSONL]
    b 191f
.su_jn_additive:
    bl s_jn_leads_back
    cbnz x0, .su_jn_spelled
    mov w9, #XJ_NAME                // merge.S says it, once it has seen the database
    strb w9, [x20, #SC_JSONL_EXT]
    mov w9, #1
    str w9, [x19, #SU_HAS_JSONL]
    ldrb w9, [x20, #SC_JSONL_NAME]
    tbz w9, #6, .su_check_prefix    // JN_DOTS
    ldp x0, x1, [x20, #SC_JSONL_RAW]
    stp x0, x1, [x19, #SU_JSONL]
    b .su_check_prefix
192:
    ldrb w9, [x20, #SC_JSONL_OUTSIDE]
    cbz w9, 191f
    cmp x21, #CMD_SYNC
    b.eq .su_fault_jsonl_outside
    bl s_outside_faults
    cbnz x0, .su_fault_jsonl_outside
191:
    mov x0, x19                     // br hasn't looked at the policy either
    bl SYM(elsewhere_unseen)
    cbz x0, 1912f
    mov x0, x19
    mov x1, #0
    bl SYM(policy_load_quiet)
    cbnz x0, .su_fail
1912:
    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_JSONL]
    add x2, sp, #448
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.ne 193f
    tbnz x22, #1, 1911f             // F_NO_DB
    add x0, x19, #SU_JSONL          // br makes the database, and reads it then, where metadata.json names it for the export file, too
    add x1, x19, #SU_DB
    bl SYM(k_compare)
    cbz x0, .su_fail
1911:
    cmp x21, #CMD_SYNC
    b.eq .su_sync_homeless
.su_no_jsonl:
    ldrb w9, [x20, #SC_JSONL_NAME]  // SU_HAS_JSONL stays 0
    tbz w9, #0, .su_check_prefix    // JN_BAD: one that isn't there stops nothing that reads beside a database
    cmp x21, #CMD_SYNC              // it has looked at the name
    b.eq .su_check_prefix
    tbnz x22, #1, 194f              // F_NO_DB
    tbnz w9, #4, .su_fail           // JN_ODD_ALL
    bl s_changes
    cbz x0, .su_check_prefix
    mov w9, #2                      // the change is made, and the export fails
    strb w9, [x20, #SC_JSONL_REFUSED]
    mov x0, x19
    add x1, sp, #112
    bl SYM(setup_export_refused)
    tbz x0, #63, .su_check_prefix   // only if its words are known
    b .su_fail
194: tbnz w9, #4, .su_fail          // JN_ODD_ALL
    mov x23, #0
    cmp x21, #CMD_SHOW              // it opens the file, whatever its name is
    b.eq .su_fault_show_file
    bl s_says_opens
    cbz x0, .su_check_prefix
    b .su_fault_jsonl_name
193:
    tbnz x0, #63, .su_fail
    add x9, sp, #448
    LOAD_MODE w2, x9
    and w2, w2, #S_IFMT
    cmp w2, #S_IFLNK
    b.ne 1f
    // Symlink at issues.jsonl: check if dangling (stat fails ENOENT) vs live!
    ldr x0, [x19, #SU_JSONL]
    add x1, sp, #448
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 11f
    tbnz x0, #63, .su_fail
    cmp x21, #CMD_WHERE             // these two take the prefix out of the file, wherever it is
    b.eq 108f
    cmp x21, #CMD_INFO
    b.ne 109f
108: add x9, sp, #448
    LOAD_MODE w2, x9
    and w2, w2, #S_IFMT
    cmp w2, #S_IFREG
    b.ne 109f
    mov w9, #1
    str w9, [x19, #SU_HAS_JSONL]
109: mov x0, #0
    bl s_jsonl_unread
    tbnz x0, #63, .su_fail
    cbnz x0, .su_check_prefix
    b .su_fault_jsonl_symlink
11: // Dangling symlink at issues.jsonl:
    mov x0, #32
    bl SYM(arena_alloc)
    mov x1, x0
    mov x0, x19
    bl SYM(file_dead_link_out)
    cbz x0, 112f
    cmp x21, #CMD_SYNC              // one that leads out of the folder, too, is what a live one is there: `sync` refuses it in every mode
    b.ne 111f
    tbnz x0, #2, .su_fail
    bl s_sync_kind
    cbz x0, .su_fail
    b .su_fault_jsonl_symlink
111: tbz x0, #1, 112f
    tbz x22, #1, .su_check_prefix   // the others, where they need the file
    mov x0, x21
    bl SYM(setup_cmd_opens_storage)
    cbz x0, .su_check_prefix
    cmp x21, #CMD_SHOW
    b.eq .su_fault_jsonl_leaf
    b .su_fault_jsonl_symlink
112: cmp x21, #CMD_SYNC
    b.ne 115f
    bl s_sync_kind
    cmp x0, #SK_STATUS              // sync --status treats dangling JSONL symlink as absent, but not with --no-db
    b.ne 114f
    tbnz x22, #1, .su_fault_jsonl_leaf
    b .su_check_prefix
114:
    cmp x0, #SK_FLUSH               // these three route to file_setup_fault(FSF_DEAD_JSONL=64)
    b.eq 116f
    cmp x0, #SK_MERGE
    b.eq 116f
    cmp x0, #SK_IMPORT
    b.ne 117f
    tbnz x22, #1, .su_fault_jsonl_leaf
    b 116f
117: cbz x0, .su_fail               // --witness and --reconcile say that there is no file
    tbnz x22, #1, .su_fail
    b .su_check_prefix
116: mov w9, #1
    strb w9, [x20, #SC_SAYS_WHY]
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    mov x3, #64
    b .su_call_file_fault
115: // Not sync. With --no-db every read that opens the tracker says that this may not be a link;
    // --no-db writes with no DB fail under HOLD_TWO with "Refusing unsafe JSONL authority leaf ...".
    // In DB mode, a dangling issues.jsonl symlink is absent on read/import, and auto-flush emits AUTO_FLUSH_FAILED.
    tbz x22, #1, .su_check_prefix
    mov x0, x21
    bl SYM(setup_cmd_opens_storage)
    cbz x0, .su_check_prefix
    mov x0, x21
    bl SYM(setup_cmd_is_write)
    cbz x0, .su_fault_jsonl_leaf
    mov w9, #1
    strb w9, [x20, #SC_SAYS_WHY]
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    mov x3, #64                     // FSF_DEAD_JSONL -> HOLD_TWO + "Refusing unsafe JSONL authority leaf ..."
    b .su_call_file_fault
1:  cmp w2, #S_IFREG
    b.eq 12f
    cmp w2, #S_IFDIR
    b.ne .su_fault_jsonl_nonreg
    mov x0, #1
    bl s_jsonl_unread
    tbnz x0, #63, .su_fail
    cbnz x0, .su_check_prefix
    cmp x21, #CMD_SHOW
    b.ne .su_fault_jsonl_nonreg     // dir / FIFO / etc. -> refuse or emit fault
    tbz x22, #1, .su_fault_jsonl_nonreg
    mov x23, #1                     // it opens the folder, and finds that it isn't a file
    b .su_fault_show_file
12: ldrb w9, [x20, #SC_JSONL_NAME]
    mov w10, #(JN_BAD | JN_ODD_ALL)
    tst w9, w10
    b.eq 121f
    cmp x21, #CMD_SYNC              // it has looked at the name
    b.eq 121f
    bl s_says_opens
    cbz x0, 121f
    ldrb w9, [x20, #SC_JSONL_NAME]
    tbnz w9, #4, .su_fail           // JN_ODD_ALL
    tbz w9, #7, 122f                // JN_INSIDE: `show --no-db` reads that one, and only an import looks at its name
    bl s_jn_leads_back              // unless its end is bad, too
    cbz x0, 122f
    bl s_jn_usual                   // the database may have it already, and then nobody looks at the name
    cbnz x0, .su_fail
    tbz x22, #1, 123f
    cmp x21, #CMD_SHOW
    b.eq 121f
    b 122f
123: ldrb w9, [x20, #SC_NO_AUTO_IMPORT]
    cbnz w9, .su_fail
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbnz x0, .su_fail
122: ldrb w9, [x20, #SC_JSONL_NAME]
    orr w9, w9, #JN_THERE
    strb w9, [x20, #SC_JSONL_NAME]
    bl s_outside_faults
    cbnz x0, .su_fault_jsonl_name
121:
#ifdef OS_MAC
    tbz x22, #1, .su_dir_listed     // with --no-db `br` opens the folder itself to be read, and has no other way on macOS
    ldr x0, [x19, #SU_DIR]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_DIRECTORY)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #E_ACCES
    b.eq .su_fail
    tbnz x0, #63, .su_dir_listed
    bl SYM(sys_close)
.su_dir_listed:
#endif
    // Verify readable
    ldr x0, [x19, #SU_JSONL]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #E_ACCES
    b.ne 13f
    cmp x21, #CMD_CONFIG_LIST       // these two take the prefix out of it
    b.eq .su_fault_jsonl_eacces
    cmp x21, #CMD_CONFIG_GET
    b.eq .su_fault_jsonl_eacces
    cmp x21, #CMD_SYNC
    b.ne 125f
    ADDR x0, opt_s_additive         // this mode asks for the database first, and has its own words
    bl s_argv_has
    cbnz x0, .su_check_prefix
    tbnz x22, #1, .su_fault_jsonl_eacces
125: mov x0, #0
    bl s_jsonl_unread
    tbnz x0, #63, .su_fail
    cbnz x0, .su_check_prefix
    b .su_fault_jsonl_eacces
13: tbnz x0, #63, .su_fail
    bl SYM(sys_close)
    mov w0, #1
    str w0, [x19, #SU_HAS_JSONL]

    // 7f. Check unusable configured issue_prefix per S13.1.1 (dbpath.rt::checks_prefix)
.su_check_prefix:
    ldrb w0, [x20, #SC_PREFIX_UNUSABLE]
    cbz w0, .su_check_dirs
    cmp x21, #CMD_WHERE             // these two pass over an empty one, and never make a database
    b.eq .su_check_dirs
    cmp x21, #CMD_INFO
    b.eq .su_check_dirs
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbnz w9, 1f
    cmp x21, #CMD_CAPACITY_EXEMPT   // cmd_capacity.S knows when it's their turn
    b.eq .su_check_dirs
    cmp x21, #CMD_CAPACITY_RENEW
    b.eq .su_check_dirs
    cmp x21, #CMD_CAPACITY_REVOKE
    b.eq .su_check_dirs
1:  bl s_faults_here
    cbz x0, .su_check_dirs
    cmp x21, #CMD_SYNC              // without a file an import ends before it asks for the prefix
    b.ne .su_fault_prefix
    ldr w9, [x19, #SU_HAS_JSONL]
    cbnz w9, .su_fault_prefix
    bl s_sync_argv_flags
    and x0, x0, #31
    cmp x0, #12                     // --import-only --rename-prefix
    b.ne .su_fault_prefix

    // 7g. Without F_NO_DB: verify directory writability & s_beside_dir (matching write.rt::is_shut_to_a_read_at & S72.2)
.su_check_dirs:
    // Record DB snapshot for write commands before pre-lock probes so held.S::read_again can retry under HOLD_TWO on concurrent writer races
    tbnz x22, #1, .su_cd_go
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, .su_cd_go
    mov x0, x21
    bl SYM(setup_cmd_is_write)
    cbz x0, .su_cd_go
    mov x0, x19
    bl SYM(read_watch)
.su_cd_go:
    ldrb w9, [x20, #SC_FSQLITE_SHARED]
    cbnz w9, .su_fault_dirs
    ldrb w9, [x20, #SC_DB_BAD]
    cbz w9, 1f
    bl s_db_unasked
    cbnz x9, .su_ok
    tbnz x22, #1, 02f               // F_NO_DB
    cmp x21, #CMD_SYNC
    b.eq 02f
    ldrb w0, [x20, #SC_FAST_OPEN_DISABLED]
    bl SYM(recover_looks)           // a command that only looks isn't asked when it starts: br says that it can't look for a merge, and then what is there
    cbz x0, 02f
    mov x0, x19
    add x1, sp, #112
    bl SYM(file_check_db_leaf_err)
    cbz x0, 02f
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fault_odd_db
    bl s_warn_odd_db
    cbnz x0, .su_fail
    b .su_fault_odd_db
02: cmp x21, #CMD_SHOW
    b.eq 05f
    cmp x21, #CMD_SYNC
    b.ne .su_fault_dirs
    bl s_sync_named_look
    cbnz x0, .su_ok
    bl s_sync_kind
    cmp x0, #SK_PLAN
    b.ne .su_fault_dirs
    mov x0, x19
    add x1, sp, #112
    bl SYM(file_check_db_leaf_err)
    cbz x0, 04f
    tbnz x22, #1, .su_ok            // F_NO_DB: br makes its plan from the file alone
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fault_odd_db
    bl s_warn_odd_db
    cbnz x0, .su_fail
    b .su_fault_odd_db
04: tbnz x22, #1, .su_fault_dirs    // F_NO_DB
    mov x0, x19                     // one that may not be read
    mov x1, #0
    bl SYM(file_db_unreadable)
    cbz x0, .su_fault_dirs
    mov x0, x19
    add x1, sp, #112
    bl SYM(file_db_shut)
    cbz x0, .su_fault_dirs
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fault_db_shut
    bl s_warn_odd_db
    cbnz x0, .su_fail
    b .su_fault_db_shut
05: tbnz x22, #1, .su_fault_dirs    // F_NO_DB
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fault_dirs
    mov x0, x19
    mov x1, #0
    bl SYM(file_db_unreadable)
    cbz x0, .su_fault_dirs
    bl s_show_lacks_ids
    tbnz x0, #63, .su_fail
    cbz x0, .su_fault_dirs
    bl s_warn_odd_db
    cbnz x0, .su_fail
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ADDR x0, su_ids
    ADDR x1, su_no_ids
    mov x2, #su_no_ids_len
    bl SYM(error_validation)
    b .su_keep_fault
1:  tbnz x22, #1, .su_check_nodb_locks
    mov x0, x19
    mov x1, x21
    bl s_check_dirs_ok
    cbnz x0, 21f
    bl SYM(file_is_shut)
    cbz x0, .su_ok
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_ok
    b .su_fault_dirs                // a .sync.lock that has to be made
21:
    bl s_sync_named_look
    cbnz x0, .su_ok
    cmp x21, #CMD_SYNC
    b.ne 211f
    ldrb w9, [x20, #SC_JSONL_NAMED]
    cbz w9, 211f
    bl s_sync_kind
    cmp x0, #SK_PLAN                // neither does this one change anything, beside a database that can be read
    b.eq .su_ok
211:
    cmp x21, #CMD_WHERE
    b.eq 212f
    cmp x21, #CMD_INFO
    b.ne 213f
212: mov x0, x19
    bl SYM(file_look_goes_on)
    cbnz x0, .su_ok
213:
    ldrb w1, [x20, #SC_EMIT_FAULT]
    cbz w1, .su_fail
    mov x0, x19
    bl SYM(heal_on_dir_fail)        // an older schema where nothing can be written: its own refusals, or without the database
    cmp x0, #1
    b.eq .su_heal_nodb
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, .su_fail
    b .su_fault_dirs

.su_check_nodb_locks:
    // With F_NO_DB, check unwritable/missing TMPDIR and broken write/opener locks/db auth up front
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_ok
    mov x0, x19
    mov x1, x21
    mov x2, x22
    mov x3, #0
    bl SYM(file_setup_fault)
    cbnz x0, .su_fail
    b .su_ok

.su_fault_db_shut:                  // its words are in [sp, #112]
    mov w9, #1
    strb w9, [x20, #SC_SAYS_WHY]
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    tbnz x22, #1, 2f                // F_NO_DB
    ldr x0, [x19, #SU_DB]           // these look for a merge first, with the lease, whose file stays
    bl s_db_header_ver
    cmp x0, #19
    b.ne 2f
    ADDR x9, s_look_first
    bl s_in_list
    cbnz x9, 1f
    ADDR x9, s_look_and_lock
    bl s_in_list
    cbz x9, 2f
    mov x0, x19
    add x1, sp, #128
    bl SYM(file_lease_refused)
    cmp x0, #1
    b.eq .su_fault_dirs             // .. and without it these warn, and then ask for the others
1:  mov x0, x19
    mov x1, #8                      // HOLD_OPENERS_SH
    bl s_touch_hold
    cbnz x0, .su_restore_fail
2:  mov x0, x19
    mov x1, #HOLD_TWO_BITS
    bl s_touch_hold
    cmp x0, #0
    b.gt .su_keep_fault             // one of its locks comes first
    b.lt .su_restore_fail
    ldp x0, x1, [sp, #112]
    bl SYM(error_config)
    b .su_keep_fault

.su_fault_jsonl_eacces:
    mov x0, x19                     // with --no-db br looks where the ids lead before it looks at this file
    bl SYM(elsewhere_unseen)
    cbnz x0, .su_fail
    // issues.jsonl may not be read. `br` says so in three ways: 1 "I/O error" where it only asks whether the file is newer, or reads it by its name;
    // 2 "Could not securely traverse" where a read has nothing else (--no-db); 3 "Could not open pinned JSONL leaf" where the file is taken over or written.
    // x23 which one  x27 = 1 if it has its locks before
    mov w9, #1
    strb w9, [x20, #SC_SAYS_WHY]
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    mov x23, #1
    mov x27, #1
    cmp x21, #CMD_SYNC
    b.eq 5f
    cmp x21, #CMD_AUDIT_RECORD
    b.eq 7f
    cmp x21, #CMD_AUDIT_LABEL
    b.eq 7f
    cmp x21, #CMD_AUDIT_COORDINATION
    b.eq 7f
    cmp x21, #CMD_AUDIT_LOG
    b.eq 3f
    cmp x21, #CMD_AUDIT_SUMMARY
    b.eq 3f
    cmp x21, #CMD_CONFIG_LIST
    b.eq 3f
    cmp x21, #CMD_CONFIG_GET
    b.eq 3f
    cmp x21, #CMD_CONFIG_DELETE
    b.eq 2f
    cmp x21, #CMD_EPIC_CLOSE_ELIGIBLE
    b.eq 4f
    mov x0, x21
    bl SYM(setup_cmd_opens_storage)
    cbz x0, .su_fail
    tbz x22, #1, 1f                 // F_NO_DB
    cmp x21, #CMD_SHOW
    b.eq 3f
    mov x0, x21
    bl SYM(setup_cmd_is_write)
    cbnz x0, 4f
    mov x23, #2
    mov x27, #0
    b 7f
1:  ldrb w9, [x20, #SC_DB_EXISTS]
    cbnz w9, 7f
15: mov x3, #2                      // FSF_JSONL_EACCES: it would make the database out of the file
    b .su_call_file_fault
2:  mov x23, #3
    b 7f
3:  tbz x22, #1, 7f
    mov x27, #0
    b 7f
4:  tbnz x22, #1, 2b
    ldrb w9, [x20, #SC_DB_EXISTS]
    cbz w9, 2b
    b 7f
5:  bl s_sync_kind
    cbz x0, .su_fail
    cmp x0, #SK_WITNESS
    b.ne 6f
    mov x27, #0
    b 7f
6:  cmp x0, #SK_FLUSH
    b.eq 2b
    cmp x0, #SK_MERGE
    b.eq 2b
    tbz x22, #1, 65f
    mov x23, #2                     // --status, --reconcile, --import-only
    cmp x0, #SK_STATUS
    b.eq 64f
    cmp x0, #SK_PLAN
    b.ne 7f
64: mov x27, #0
    b 7f
65: cmp x0, #SK_IMPORT
    b.eq 2b
    ldrb w9, [x20, #SC_DB_EXISTS]
    cbz w9, 2b
    cmp x0, #SK_STATUS
    b.ne .su_fail
    mov x27, #0
7:  ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    cbz x27, 8f
    ldrb w9, [x20, #SC_DB_EXISTS]
    cbz w9, 75f
    ldrb w9, [x20, #SC_DB_BAD]
    cbnz w9, .su_fail
    ldr x0, [x19, #SU_DB]           // beside a database that isn't as this `br` makes them other words come first
    bl s_db_header_ver
    cmp x0, #19
    b.ne .su_fail
75: mov x0, x19
    mov x1, x21
    bl s_check_dirs_ok
    cbnz x0, .su_fail
    mov x0, x19
    mov x1, #HOLD_TWO_BITS
    bl s_touch_hold
    cmp x0, #0
    b.gt .su_keep_fault             // somebody else has one of them
    b.lt .su_restore_fail
8:
.su_eacces_says:
    mov x0, #-E_ACCES
    add x1, sp, #144
    bl SYM(error_os)
    cbnz x0, .su_restore_fail
    cmp x23, #1
    b.ne 85f
    ldp x0, x1, [sp, #144]
    bl SYM(error_io)
    b .su_keep_fault
85: mov x0, x19
    add x1, sp, #112
    bl s_canon_jsonl_path
    cbnz x0, .su_restore_fail
    ldp x0, x1, [sp, #112]
    ADDR x2, s_role_ext_path
    add x3, sp, #112
    bl s_desc_path
    ADDR x0, err_jsonl_trav_pre
    mov x1, #err_jsonl_trav_pre_len
    cmp x23, #2
    b.eq 86f
    ADDR x0, err_jsonl_pin_pre
    mov x1, #err_jsonl_pin_pre_len
86: ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ADDR x2, err_colon_sp
    mov x3, #err_colon_sp_len
    add x4, sp, #112
    bl s_cat2
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [sp, #144]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    bl SYM(error_config)
    b .su_keep_fault

.su_fault_dirs:
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    mov x3, #0
.su_call_file_fault:
    mov x24, x3
    bl s_is_fixed_ro
    cbz x0, 155f
    orr x24, x24, #128              // FSF_FIXED_RO (--no-auto-import && --no-auto-flush)
155: mov x3, x24
    ldrb w9, [x20, #SC_FAST_OPEN_DISABLED]
    cbz w9, 1f
    orr x3, x3, #1                  // FSF_FAST_OPEN_DIS
1:  ldrb w9, [x20, #SC_DB_BAD]
    cbz w9, 15f
    orr x3, x3, #4                  // FSF_DB_BAD
15: ldrb w9, [x20, #SC_FSQLITE_SHARED]
    cbz w9, 16f
    orr x3, x3, #32                 // FSF_SHARED
16: ldr w9, [x20, #SC_DIR_MODE]
    tst w9, #S_IWUSR
    b.eq 2f
    ldr w9, [x20, #SC_DB_PAR_MODE]
    tst w9, #S_IWUSR
    b.ne 3f
2:  orr x3, x3, #8                  // FSF_DIR_UNWRITABLE
3:  mov x24, x3
    cmp x21, #CMD_STATS
    b.eq 31f
    cmp x21, #CMD_STATUS
    b.eq 31f
    cmp x21, #CMD_AUDIT_LOG
    b.eq 31f
    cmp x21, #CMD_AUDIT_SUMMARY
    b.eq 31f
    cmp x21, #CMD_GATE_LIST
    b.eq 31f
    cmp x21, #CMD_CAPACITY_EXEMPTIONS
    b.eq 31f
    cmp x21, #CMD_LABEL_LIST
    b.ne 32f
31: mov x0, x21
    bl s_cmd_is_pure_read           // with some options these take only the lease
    cbnz x0, 32f
    orr x24, x24, #256              // FSF_LOCKS
32: mov x3, x24
    mov x0, x19
    mov x1, x21
    mov x2, x22
    bl SYM(file_setup_fault)
    cmp x0, #2
    b.eq .su_heal_nodb
    cbnz x0, .su_fail
    bl SYM(file_is_shut)
    cbz x0, .su_fail

.su_ok:                             // `br` rebuilds a database of an older schema, then makes the database of the file, or takes a changed file over
#ifdef OS_WIN
    ldp x0, x1, [x19, #SU_DB]
    bl s_win_name
    cbz x0, .su_fail
    ldp x0, x1, [x19, #SU_JSONL]
    bl s_win_name
    cbz x0, .su_fail
#endif
    ADDR x9, SYM(g_opened)          // for refused_why. The first is the command's own
    ldr x10, [x9, #SU_DB]
    cbnz x10, 2f
    mov x11, #0
1:  ldr x10, [x19, x11]
    str x10, [x9, x11]
    add x11, x11, #8
    cmp x11, #SU_SIZE
    b.lo 1b
2:
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldr x9, [x20, #SC_OVERRIDE_DIR]
    cbnz x9, 1f
    mov x0, x19
    ldrb w1, [x20, #SC_FAST_OPEN_DISABLED]
    bl SYM(recover_startup)         // before that, a WAL whose index is lost
1:  mov x0, x19
    bl SYM(elsewhere_locks)
    cbnz x0, .su_keep_fault
    mov x0, x19
    ldrb w1, [x20, #SC_EMIT_FAULT]
    bl SYM(heal_startup)
    tbnz x0, #63, .su_heal_failed
    cmp x0, #1
    b.ne .su_ok_storage
.su_heal_nodb:
    mov w9, #1
    strb w9, [x20, #SC_NO_DB]
    strb w9, [x20, #SC_FELL_BACK]
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    orr x10, x10, #F_NO_DB
    str x10, [x9, #CTX_FLAGS]
    mov x0, #0
    b .su_ret
.su_heal_failed:
    // If heal_startup kept a fault, return NOT_MINE; else discard unkept output and let file_setup_fault check aged-DB faults
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, .su_fail
    str x26, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, .su_fail
    mov x24, #16                    // FSF_AFTER_MAKES_DB
    bl s_is_fixed_ro
    cbz x0, 145f
    orr x24, x24, #128
145: mov x3, x24
    ldrb w10, [x20, #SC_FAST_OPEN_DISABLED]
    cbz w10, 146f
    orr x3, x3, #1
146: mov x0, x19
    mov x1, x21
    mov x2, x22
    bl SYM(file_setup_fault)
    cmp x0, #2
    b.eq .su_heal_nodb
    b .su_fail
.su_ok_storage:
    ldp x10, x11, [sp, #192]        // the command, the flags
    mov x0, #0
    tbnz x11, #1, .su_ret           // F_NO_DB
    // If explicitly read-only (--no-auto-import && --no-auto-flush, NOT --allow-stale) on a pure read beside an existing DB,
    // let file_setup_fault check unindexed v19 DB before write_makes_db/wal.S (br emits unable_open, not busy_recovery).
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, 00f
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 00f
    ldrb w9, [x20, #SC_FAST_OPEN_DISABLED]
    cbnz w9, 00f                    // BR_DISABLE_READ_ONLY_FAST_OPEN=1 disables observational_startup on non-sync reads
    bl s_is_fixed_ro
    cbz x0, 00f
    ldr x0, [sp, #192]
    bl s_cmd_is_pure_read
    cbz x0, 00f
    mov x3, #144                    // FSF_AFTER_MAKES_DB (16) | FSF_FIXED_RO (128)
    ldrb w9, [x20, #SC_FAST_OPEN_DISABLED]
    cbz w9, 001f
    orr x3, x3, #1
001: mov x0, x19
    mov x1, x21
    mov x2, x22
    bl SYM(file_setup_fault)
    cmp x0, #2
    b.eq .su_heal_nodb
    cbnz x0, .su_fail
00: ldp x10, x11, [sp, #192]
    mov x0, #0
    cmp x10, #CMD_AUDIT_SUMMARY     // it opens the database, and doesn't take a changed file over
    b.ne 0f
    ldr w9, [x19, #SU_HAS_DB]
    cbnz w9, .su_ret
0:  ADDR x9, s_opens_storage
1:  ldrb w12, [x9], #1
    cmp x12, #0xff
    b.eq .su_ok_non_storage
    cmp x12, x10
    b.ne 1b
    bl SYM(setup_words_early)       // where nothing is imported, a line whose own words are wrong gets to them whatever the opening says,
    cbz x0, 21f
    mov x0, x19
    bl SYM(setup_words_wrong)
    cbz x0, 21f
    ldr w9, [x19, #SU_HAS_DB]
    cbnz w9, 20f
    mov x0, x19
    bl SYM(setup_words_opens)
    cbz x0, 20f
    ADDR x9, SYM(g_ctx)             // but that has made the database
    ldr x26, [x9, #CTX_OUT_LEN]
    mov x0, x19
    bl SYM(write_makes_db)
    ADDR x9, SYM(g_ctx)
    str x26, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
    str xzr, [x9, #CTX_FAULT]
20: mov x0, #0
    b .su_ret
21: ldr w9, [x19, #SU_HAS_DB]
    cbnz w9, 22f
    tbnz x22, #1, 22f
    mov x0, x19
    bl SYM(elsewhere_unopened)
    cbnz x0, 20b
22: ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    mov x0, x19
    bl SYM(write_makes_db)
    // If rows_open / write_makes_db failed with no fault kept yet, ask file_setup_fault!
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_ret
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, .su_ret
    ldr w10, [x19, #SU_HAS_DB]
    cbz w10, 18f
    ldr x10, [x19, #SU_OPENED]
    cbnz x10, .su_ret
    b 19f
18: cbz x0, .su_ret
19: mov x25, x0
    str x26, [x9, #CTX_OUT_LEN]     // discard any unkept hold_take output from failed import
    stp xzr, xzr, [x9, #CTX_NOTE]
    mov x24, #16                    // FSF_AFTER_MAKES_DB
    bl s_is_fixed_ro
    cbz x0, 195f
    orr x24, x24, #128              // FSF_FIXED_RO
195: mov x3, x24
    ldrb w10, [x20, #SC_FAST_OPEN_DISABLED]
    cbz w10, 2f
    orr x3, x3, #1                  // FSF_FAST_OPEN_DIS
2:  mov x0, x19
    mov x1, x21
    mov x2, x22
    bl SYM(file_setup_fault)
    cmp x0, #2
    b.eq .su_heal_nodb
    cbnz x0, .su_fail
    mov x0, x25
    b .su_ret

.su_ok_non_storage:
    // For CMD_SYNC beside an existing DB (!F_NO_DB), let file_setup_fault check unindexed / busy_recovery
    cmp x10, #CMD_SYNC
    b.ne .su_ret
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_ret
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, .su_ret
    mov x24, #16
    bl s_is_fixed_ro
    cbz x0, 25f
    orr x24, x24, #128
25: mov x3, x24
    ldrb w10, [x20, #SC_FAST_OPEN_DISABLED]
    cbz w10, 26f
    orr x3, x3, #1
26: mov x0, x19
    mov x1, x21
    mov x2, x22
    bl SYM(file_setup_fault)
    cbnz x0, .su_fail
    mov x0, #0
    b .su_ret

.su_fault_db_par_missing:
    // Missing DB parent dir without --no-db: take & drop .write.lock (HOLD_WRITE=1), then emit CONFIG_ERROR
    // "Could not canonicalize database lock authority parent for <database-authority sha256=...>: No such file or directory (os error 2)"
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    cmp x21, #CMD_WHERE             // these don't open the database for good, but br locks for them, too
    b.eq 1f
    cmp x21, #CMD_CONFIG_LIST
    b.eq 1f
    cmp x21, #CMD_CONFIG_GET
    b.eq 1f
    cmp x21, #CMD_CONFIG_SET
    b.eq 1f
    cmp x21, #CMD_CONFIG_EDIT
    b.eq 1f
    cmp x21, #CMD_CONFIG_DELETE
    b.eq 1f
    cmp x21, #CMD_INFO
    b.eq 1f
    cmp x21, #CMD_SYNC
    b.eq 1f
    cmp x21, #CMD_AUDIT_RECORD
    b.eq 1f
    cmp x21, #CMD_AUDIT_LABEL
    b.eq 1f
    mov x0, x21
    bl SYM(setup_cmd_opens_storage)
    cbz x0, .su_fail
1:  ldp x0, x1, [x20, #SC_DB_RAW_P]
    cbz x0, .su_fail
    add x2, sp, #128
    bl s_db_gone_words
    cbnz x0, .su_fail
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #128]
    bl SYM(error_config)
    cmp x0, #0
    b.le .su_restore_fail
    ldr x9, [x20, #SC_OVERRIDE_DIR]
    cbnz x9, .su_keep_fault         // parts.S takes them
    mov x25, x0
    mov x0, x19
    mov x1, #1                      // HOLD_WRITE (.beads/.write.lock ONLY!)
    bl s_touch_hold
    cbnz x0, .su_restore_fail
    mov x0, x25
    b .su_keep_fault

.su_fault_jsonl_traverse:
    mov x0, x19                     // with --no-db br looks where the ids lead before it looks at this file
    bl SYM(elsewhere_unseen)
    cbnz x0, .su_fail
    // Missing DB/JSONL parent dir with --db + --no-db: zero locks, emit CONFIG_ERROR
    // "Could not securely traverse JSONL source <external-path sha256=...>: No such file or directory (os error 2)"
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    mov x0, x21
    bl SYM(setup_cmd_opens_storage)
    cbz x0, .su_fail
    ldp x0, x1, [x19, #SU_JSONL]
    cbz x0, .su_fail
    ADDR x2, s_role_ext_path
    add x3, sp, #112                // desc STR
    bl s_desc_path
    ADDR x0, err_jsonl_trav_pre
    mov x1, #err_jsonl_trav_pre_len
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ADDR x2, err_colon_sp
    mov x3, #err_colon_sp_len
    add x4, sp, #112
    bl s_cat2
    mov x0, #-AT_ENOENT
    add x1, sp, #144
    bl SYM(error_os)
    cbnz x0, .su_fail
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [sp, #144]
    add x4, sp, #128
    bl s_cat2
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #128]
    bl SYM(error_config)
    b .su_keep_fault

.su_fault_cli_db_dir:
    // --db <dir> on storage-opening command:
    //   !F_NO_DB: INTERNAL_ERROR (dbpath_db_is_beads_dir)
    //   F_NO_DB pure-read (!show): sibling issues.jsonl outside .beads -> CONFIG_ERROR (dbpath_db_is_beads_dir_nodb)
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldp x0, x1, [sp, #192]          // x0 = cmd_id, x1 = ctx_flags
    tbnz x1, #1, .su_fault_cli_db_dir_nodb
    bl SYM(setup_cmd_opens_storage)
    cbz x0, .su_fail
    mov x0, x21                     // raw_cli_db
    add x1, sp, #112                // canon_dir STR
    bl SYM(file_canon_dir)
    tbnz x0, #63, .su_fail
    ADDR x0, su_hid_nonreg
    mov x1, #su_hid_nonreg_len
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #128]
    bl SYM(error_internal)
    b .su_keep_fault

.su_fault_cli_db_dir_nodb:
    cmp x0, #CMD_SHOW
    b.eq .su_fail
    bl s_cmd_is_pure_read
    cbz x0, .su_fail
    mov x0, x21                     // raw_cli_db
    add x1, sp, #112                // canon_dir STR
    bl SYM(file_canon_dir)
    tbnz x0, #63, .su_fail
    ldp x0, x1, [sp, #112]
    add x2, sp, #128                // parent STR
    add x3, sp, #144                // file STR
    bl s_split_parent_file
    cbz x0, .su_fail
    ldp x0, x1, [sp, #128]
    bl s_dup_z
    stp x0, x1, [sp, #128]
    ldp x2, x3, [x20, #SC_DIR_DEV]
    bl s_is_inside_dir
    cbnz x0, .su_fail               // parent is inside .beads -> not external
    // Build sibling issues.jsonl (or beads.jsonl if issues.jsonl not reg and beads.jsonl is reg)
    ldp x0, x1, [sp, #128]
    ADDR x2, mval_issues_jsonl
    mov x3, #12
    add x4, sp, #112
    bl s_path_join
    ldr x0, [sp, #112]
    bl s_stat_is_reg_follow
    cbnz x0, 1f
    ldp x0, x1, [sp, #128]
    ADDR x2, mval_beads_jsonl
    mov x3, #11
    add x4, sp, #144
    bl s_path_join
    ldr x0, [sp, #144]
    bl s_stat_is_reg_follow
    cbz x0, 1f
    ldp x0, x1, [sp, #144]
    stp x0, x1, [sp, #112]
1:  ldp x0, x1, [sp, #112]
    ADDR x2, s_role_ext_path
    add x3, sp, #112
    bl s_desc_path
    ldp x0, x1, [sp, #112]
    ADDR x2, err_outside_beads
    mov x3, #err_outside_beads_len
    add x4, sp, #128
    bl s_cat2
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #128]
    bl SYM(error_config)
    b .su_keep_fault

.su_fault_jsonl_outside:
    mov x0, x19                     // with --no-db br looks where the ids lead before it looks at this file
    bl SYM(elsewhere_unseen)
    cbnz x0, .su_fail
    // BEADS_JSONL outside SU_DIR on storage-opening or sync command.
    cmp x21, #CMD_SYNC
    b.eq .su_fault_sync_jsonl_outside
    // Non-sync storage-opening command:
    // CONFIG_ERROR "<external-path sha256=...> is outside .beads; pass --allow-external-jsonl to authorize it"
    // Takes HOLD_TWO on write commands (DB or --no-db) and on reads with !F_NO_DB && !SU_HAS_DB.
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    cmp x21, #CMD_SHOW
    b.ne 1f
    tbz x22, #1, 1f
    ldr x0, [x19, #SU_JSONL]        // show --no-db only emits outside-beads when file exists
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, .su_fail
1:  bl s_policy_first
    cbnz x0, .su_fail
    bl s_says_writes
    mov x27, x0                     // x27 = need_hold_two
    cbnz x27, 2f
    tbnz x22, #1, 3f                // pure read + F_NO_DB -> zero locks
    ldrb w9, [x20, #SC_DB_BAD]
    ldr w10, [x19, #SU_HAS_DB]
    orr w9, w9, w10
    cbz w9, 19f
    cmp x21, #CMD_CHANGELOG         // the one read that `br` opens to write
    b.ne 3f                         // pure read + SU_HAS_DB -> zero locks
19:
    mov x27, #1                     // pure read + !F_NO_DB + !SU_HAS_DB -> HOLD_TWO
2:  mov x0, x19
    mov x1, x21
    bl s_check_dirs_ok
    cbnz x0, .su_fail
3:  tbnz x22, #1, 31f               // F_NO_DB
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 31f
    bl SYM(setup_words_early)
    cbnz x0, 31f
    mov x0, x19                     // to look for something to import `br` opens the database to write
    add x1, sp, #112
    bl SYM(file_db_shut)
    cbnz x0, .su_fault_db_shut
31: bl s_warn_first
    cbnz x0, .su_fail
    ldp x0, x1, [x19, #SU_JSONL]    // raw BEADS_JSONL string (matches external_path_sha256)
    ADDR x2, s_role_ext_path
    add x3, sp, #112
    bl s_desc_path
    ldp x0, x1, [sp, #112]
    ADDR x2, err_outside_beads
    mov x3, #err_outside_beads_len
    add x4, sp, #128
    bl s_cat2
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #128]
    bl SYM(error_config)
    cmp x0, #0
    b.le .su_restore_fail
    mov x25, x0
    cbz x27, 4f
    mov x0, x19
    mov x1, #HOLD_TWO_BITS
    bl s_touch_hold
    cbnz x0, .su_restore_fail
4:  mov x0, x25
    b .su_keep_fault

.su_fault_sync_jsonl_outside:
    // CMD_SYNC (--status / --flush-only / --import-only, no --allow-external-jsonl, no --no-db):
    // CONFIG_ERROR "Refusing to use JSONL path outside .beads: <abs_path>.\nHint: pass --allow-external-jsonl if this is intentional."
    // --status takes zero locks; --flush-only / --import-only take HOLD_TWO.
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    mov w9, #1
    strb w9, [x20, #SC_SAYS_WHY]
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    bl s_sync_kind
    mov x27, #0                     // need_hold_two
    cmp x0, #SK_STATUS
    b.eq 1f
    cmp x0, #SK_WITNESS
    b.eq 2f
    cmp x0, #SK_PLAN
    b.eq 1f
    cbnz x0, 05f
    ADDR x0, opt_s_mig_src
    bl s_argv_has
    cbz x0, .su_fail
    ldrb w9, [x20, #SC_JSONL_EXT]
    cmp w9, #XJ_NODIR
    b.ne 12f
    tbnz x22, #1, 12f               // F_NO_DB
05: mov x27, #1
    tbnz x22, #1, 06f               // F_NO_DB
    ldrb w9, [x20, #SC_DB_EXISTS]
    cbz w9, 06f
    mov x0, x19                     // these open the database before they ask for the file
    add x1, sp, #112
    bl SYM(file_db_shut)
    cbnz x0, .su_fault_db_shut
    ldrb w9, [x20, #SC_DB_BAD]
    cbnz w9, .su_fail
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    str x0, [sp, #112]
    mov x1, x0
    ldr x0, [x19, #SU_DB]
    bl SYM(heal_open_any_schema)
    cbnz x0, 06f                    // of one that is no database they say nothing here
    ldr x9, [sp, #112]
    ldr w9, [x9, #DB_USER_VERSION]
    cmp w9, #19
    b.eq 06f
    b.lo .su_fail
    bl s_sync_kind
    cmp x0, #SK_MERGE
    b.eq 06f
    cmp x0, #SK_RECONCILE           // merge.S would ask for the file first
    b.eq .su_fail
    b .su_check_prefix
06: mov x0, x19
    mov x1, x21
    bl s_check_dirs_ok
    cbnz x0, .su_fail
1:  bl s_warn_first
    cbnz x0, .su_fail
12: ldp x0, x1, [x19, #SU_JSONL]
    cbz x1, .su_fail
    ldrb w9, [x0]
    CMP_ABS x0, w9
    b.ne 2f
    stp x0, x1, [sp, #112]
    b 3f
2:  ADDR x0, str_dot
    add x1, sp, #128
    bl SYM(path_real)
    cbnz x0, .su_fail
    ldp x0, x1, [sp, #128]
    ldp x2, x3, [x19, #SU_JSONL]
    add x4, sp, #112
    bl s_path_join
3:  ldrb w9, [x20, #SC_JSONL_EXT]
    cmp w9, #XJ_OUTSIDE
    b.eq 30f
    cbz w9, 30f
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [x19, #SU_JSONL]
    mov x4, x22
    add x5, sp, #128
    bl s_ext_words
    cbnz x0, .su_fail
    b 31f
30: ADDR x0, err_sync_ext_pre
    mov x1, #err_sync_ext_pre_len
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ADDR x2, err_sync_ext_suf
    mov x3, #err_sync_ext_suf_len
    add x4, sp, #128
    bl s_cat2
31: ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #128]
    bl SYM(error_config)
    cmp x0, #0
    b.le .su_restore_fail
    mov x25, x0
    ldrb w9, [x20, #SC_JSONL_EXT]
    cmp w9, #XJ_NODIR
    b.ne 32f
    tbnz x22, #1, 32f               // F_NO_DB
    ldr w9, [x19, #SU_HAS_DB]
    cbnz w9, 32f
    bl s_sync_kind
    cmp x0, #SK_WITNESS
    b.eq 32f
    mov x0, x19                     // `br` has made an empty database by then
    bl SYM(write_make_empty_db)
    cbnz x0, .su_restore_fail
    b 4f
32: cbz x27, 4f
    mov x0, x19
    mov x1, #HOLD_TWO_BITS
    bl s_touch_hold
    cbnz x0, .su_restore_fail
4:  mov x0, x25
    b .su_keep_fault

.su_fault_ext_no_ws:
    // External CLI --db PATH (no .beads component) and upward walk reached root without finding .beads:
    // NOT_INITIALIZED (status 2) with wrapper_context (v0.7.6:src/config/mod.rs:614-620). x21: the path that --db or a variable names, x22 its length
    mov w9, #1
    strb w9, [x20, #SC_SAYS_WHY]
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    mov x0, x21
    mov x1, x22
    bl SYM(k_utf8)
    cbz x0, .su_fail
    ADDR x0, su_ext_now_pre
    mov x1, #su_ext_now_pre_len
    mov x2, x21
    mov x3, x22
    add x4, sp, #112
    bl s_cat2
    ldp x0, x1, [sp, #112]
    ADDR x2, su_ext_now_suf
    mov x3, #su_ext_now_suf_len
    add x4, sp, #208                // [sp, #208] = wrapper_context STR
    bl s_cat2
    ldp x0, x1, [sp, #208]
    add x2, sp, #224                // quoted wrapper_context
    bl SYM(err_jtext)
    ADDR x9, su_wrapper
    str x9, [sp, #240]
    add x0, sp, #240
    add x1, sp, #224
    mov x2, #1
    add x3, sp, #248                // context JSON STR
    bl SYM(err_ctx_object)
    ldp x9, x10, [sp, #208]
    stp x9, x10, [sp, #280]
    ADDR x9, su_ext_now_msg
    mov x10, #su_ext_now_msg_len
    stp x9, x10, [sp, #296]
    ADDR x9, su_ext_now_hint
    mov x10, #su_ext_now_hint_len
    stp x9, x10, [sp, #312]
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ADDR x0, su_code_not_init
    add x1, sp, #280
    mov x2, #2
    add x3, sp, #312
    add x4, sp, #248
    bl SYM(error_put)
    b .su_keep_fault

// ---- Exact br error emissions via fault_keep (only when SC_EMIT_FAULT == 1)

.su_maybe_io_fault:
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    cmn x0, #E_ACCES
    b.eq 1f
    cmn x0, #E_ISDIR
    b.ne .su_fail
1:  mov x25, x0                     // -errno
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    mov x0, x25
    add x1, sp, #112                // os_msg STR
    bl SYM(error_os)
    cbnz x0, .su_fail
    ldp x0, x1, [sp, #112]
    bl SYM(error_io)
    b .su_keep_fault

.su_dir_shut:                       // a folder that may not be searched. With a database `br` looks for a torn WAL there when it starts, and says no more than that
    ldr x9, [x20, #SC_OVERRIDE_DIR]
    cbnz x9, .su_fail
    mov w9, #1
    strb w9, [x20, #SC_SAYS_WHY]
    cmp x21, #CMD_SYNC
    b.ne 0f
    bl s_sync_kind
    cmp x0, #SK_WITNESS
    b.eq 8f
0:  tbnz x22, #1, 2f                // F_NO_DB
    ldrb w0, [x20, #SC_FAST_OPEN_DISABLED]
    bl SYM(recover_looks)
    cbnz x0, 7f
1:  cmp x21, #CMD_SYNC
    b.ne 11f
    ADDR x0, opt_s_mig_src
    bl s_argv_has
    cbnz x0, 5f
11: mov x0, #-E_ACCES
    b .su_maybe_io_fault
2:  cmp x21, #CMD_HISTORY_LIST
    b.eq 1b
    cmp x21, #CMD_WHERE             // these ask for nothing in the folder
    b.eq .su_dir_shut_goes_on
    cmp x21, #CMD_INFO
    b.eq .su_dir_shut_goes_on
    cmp x21, #CMD_CONFIG_LIST
    b.eq .su_dir_shut_goes_on
    cmp x21, #CMD_CONFIG_GET
    b.eq .su_dir_shut_goes_on
    cmp x21, #CMD_SHOW
    b.ne 3f
    bl s_show_lacks_ids
    cbz x0, 1b
    b .su_fail
3:  cmp x21, #CMD_AUDIT_LOG
    b.eq 6f
    cmp x21, #CMD_AUDIT_SUMMARY
    b.eq 6f
    cmp x21, #CMD_AUDIT_RECORD
    b.eq 5f
    cmp x21, #CMD_AUDIT_LABEL
    b.eq 5f
    cmp x21, #CMD_AUDIT_COORDINATION
    b.eq 5f
    cmp x21, #CMD_CONFIG_SET
    b.eq 5f
    cmp x21, #CMD_CONFIG_EDIT
    b.eq 5f
    cmp x21, #CMD_CONFIG_DELETE
    b.eq 5f
    cmp x21, #CMD_HISTORY_PRUNE
    b.eq 5f
    cmp x21, #CMD_CAPACITY_EXEMPT
    b.eq 5f
    cmp x21, #CMD_CAPACITY_RENEW
    b.eq 5f
    cmp x21, #CMD_CAPACITY_REVOKE
    b.eq 5f
    cmp x21, #CMD_EPIC_CLOSE_ELIGIBLE
    b.eq 5f
    cmp x21, #CMD_INIT
    b.eq 5f
    cmp x21, #CMD_SYNC
    b.ne 4f
    bl s_sync_kind
    cmp x0, #SK_FLUSH
    b.eq 5f
    cmp x0, #SK_IMPORT
    b.eq 5f
    cmp x0, #SK_MERGE
    b.eq 5f
    cmp x0, #SK_STATUS
    b.eq 6f
    cmp x0, #SK_PLAN
    b.eq 6f
    b .su_dir_shut_fails
4:  bl s_says_opens
    cbz x0, .su_dir_shut_fails
    bl s_says_writes
    cbz x0, 6f
5:  mov x0, x19                     // who changes something asks for the database's file first
    add x1, sp, #112
    bl SYM(file_check_db_leaf_err)
    cbz x0, .su_dir_shut_fails
    b .su_fault_odd_db
6:  ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    mov x23, #2
    b .su_eacces_says
7:  ldrb w9, [x20, #SC_EMIT_FAULT]  // one that only looks isn't asked when it starts
    cbz w9, .su_fail
    bl s_warn_dir_shut
    cbnz x0, .su_fail
    b 5b
8:  ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    mov x0, x19
    add x1, sp, #112
    bl s_canon_jsonl_path
    cbnz x0, .su_fail
    ADDR x0, su_no_jsonl
    mov x1, #su_no_jsonl_len
    ldp x2, x3, [sp, #112]
    add x4, sp, #112
    bl s_cat2
    b .su_fault_odd_db
.su_dir_shut_fails:
    strb wzr, [x20, #SC_SAYS_WHY]
    b .su_fail
.su_dir_shut_goes_on:
    strb wzr, [x20, #SC_SAYS_WHY]
    b .su_ok

.su_fault_not_there:                // WHO not found or not a .beads directory: [sp, #112]
    mov w9, #1
    strb w9, [x20, #SC_SAYS_WHY]
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldp x0, x1, [x20, #SC_WHO]
    ADDR x2, su_not_there
    mov x3, #su_not_there_len
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    bl SYM(k_utf8)
    cbz x0, .su_fail
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #128]
    bl SYM(error_config)
    b .su_keep_fault

.su_fault_redir_emit:               // x25 = prefix ptr, x27 = prefix len, [sp, #112] = detail STR
    ldrb w9, [x20, #SC_SOURCE_NAMED]
    cbz w9, 1f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_WHERE              // it follows the redirect itself, and says only what is wrong with that
    b.ne .su_fault_redir_named
1:  mov x0, x25
    mov x1, x27
    ldp x2, x3, [sp, #112]
    add x4, sp, #128                // msg STR
    bl s_cat2
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #128]
    bl SYM(error_config)
    b .su_keep_fault

.su_fault_redir_named:              // named source: WHO is invalid: Configuration error: <prefix><detail>
    mov x0, x25
    mov x1, x27
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    add x0, x20, #SC_WHO
    add x1, sp, #128
    bl SYM(setup_who_error)
    b .su_keep_fault

.su_fault_redir_name:
    mov w9, #1
    strb w9, [x20, #SC_SAYS_WHY]
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldr x0, [x19, #SU_DIR]
    add x1, sp, #112                // canon_target STR
    bl SYM(policy_canonical_path)
    cbnz x0, .su_fail
    ADDR x25, err_redir_not_beads
    mov x27, #err_redir_not_beads_len
    b .su_fault_redir_emit

.su_fault_redir_gone:               // Redirect target not found: PATH (wrapped when SC_SOURCE_NAMED != 0)
    mov w9, #1
    strb w9, [x20, #SC_SAYS_WHY]
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldp x9, x10, [x19, #SU_DIR]
    stp x9, x10, [sp, #112]
    ADDR x25, err_redir_gone
    mov x27, #err_redir_gone_len
    b .su_fault_redir_emit

.su_fault_redir_long:               // Redirect file exceeds maximum size of 4096 bytes: PATH
    mov w9, #1
    strb w9, [x20, #SC_SAYS_WHY]
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldp x9, x10, [x19, #SU_DIR]
    stp x9, x10, [sp, #112]
    ADDR x25, err_redir_long
    mov x27, #err_redir_long_len
    b .su_fault_redir_emit

.su_fault_redir_words:              // all others: redirects_follow has the whole message
    mov w9, #1
    strb w9, [x20, #SC_SAYS_WHY]
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldp x0, x1, [x20, #SC_SOURCE_P]
    stp x0, x1, [sp, #128]
    ldrb w9, [x20, #SC_SOURCE_NAMED]
    cbnz w9, 2f                     // the folder as BEADS_DIR has it
    ldrb w9, [x0]
    CMP_ABS x0, w9
    b.eq 2f
    add x2, sp, #112                // else as br finds it, from the working folder up
    add x3, sp, #144
    bl s_split_parent_file
    cbz x0, .su_fail
    ldp x0, x1, [sp, #112]
    cbnz x1, 1f
    ADDR x0, str_dot
    mov x1, #1
1:  bl s_dup_z
    add x1, sp, #112
    bl SYM(policy_canonical_path)
    cbnz x0, .su_fail
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [sp, #144]
    add x4, sp, #128
    bl s_path_join
2:  add x0, sp, #128
    add x1, sp, #112
    bl SYM(redirects_follow)
    cmp x0, #7
    b.ne .su_fail
    ldp x25, x27, [sp, #112]
    stp xzr, xzr, [sp, #112]
    b .su_fault_redir_emit

.su_fault_redir_loop:               // Redirect loop detected: CUR -> NEXT
    mov w9, #1
    strb w9, [x20, #SC_SAYS_WHY]
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldp x9, x10, [x19, #SU_DIR]
    stp x9, x10, [sp, #112]
    ADDR x25, err_redir_loop
    mov x27, #err_redir_loop_len
    b .su_fault_redir_emit

.su_fault_not_init:
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    bl SYM(error_not_initialized)
    b .su_keep_fault

.su_fault_prefix:
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cmp w9, #1
    b.ne .su_fail
    mov x28, #0                     // x28 = sync lock bits (0 if non-sync or zero-lock sync --status --no-db)
    cmp x21, #CMD_SYNC
    b.eq .su_fp_sync
    bl s_says_opens
    cbz x0, .su_fail                // non-storage commands handle prefix/locks themselves
    bl s_policy_first
    cbnz x0, .su_fail
    bl s_says_writes
    mov x27, x0                     // x27 = is_write
    cbnz x27, 05f                   // write commands acquire locks even with --no-db
    tbnz x22, #1, 1f                // read + F_NO_DB -> no locks, skip dir check
    ldrb w9, [x20, #SC_DB_BAD]      // beside a database that can't be read `br` has only looked by then
    cbnz w9, 1f
05: mov x0, x19
    mov x1, x21
    bl s_check_dirs_ok
    cbnz x0, .su_fail
    b 1f
.su_fp_sync:
    bl s_sync_argv_flags
    and x0, x0, #31
    cmp x0, #2                      // sync --status alone
    b.eq .su_fp_s_status
    cmp x0, #1                      // sync --flush-only alone
    b.eq .su_fp_s_flush
    cmp x0, #4                      // sync --import-only alone
    b.eq .su_fp_s_import
    cmp x0, #12                     // sync --import-only --rename-prefix
    b.ne .su_fail
    tbnz x22, #1, .su_fail
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, .su_fail
    mov x28, #HOLD_THREE_OPEN_BITS  // .write.lock + .br-db-write + .br-jsonl-write + .br-db-openers
    b .su_fp_s_chk
.su_fp_s_status:
    tbnz x22, #1, 1f                // sync --status --no-db -> zero locks!
    mov x28, #HOLD_THREE_BITS       // sync --status (alone, !SU_HAS_DB) -> HOLD_THREE
    b .su_fp_s_chk
.su_fp_s_flush:
    mov x28, #HOLD_THREE_BITS       // sync --flush-only (alone or --no-db)
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, .su_fp_s_chk
    mov x28, #HOLD_THREE_OPEN_BITS
    b .su_fp_s_chk
.su_fp_s_import:
    tbnz x22, #1, .su_fp_s_imp_nodb
    mov x28, #HOLD_THREE_BITS       // sync --import-only (!SU_HAS_DB && !F_NO_DB)
    b .su_fp_s_chk
.su_fp_s_imp_nodb:
    mov x28, #HOLD_TWO_BITS         // sync --import-only --no-db -> HOLD_TWO (no jsonl lock!)
    b 1f
.su_fp_s_chk:
    tbnz x22, #1, 1f
    mov x0, x19
    mov x1, x21
    bl s_check_dirs_ok
    cbnz x0, .su_fail
1:  cmp x21, #CMD_SYNC
    b.eq 11f
    bl s_warn_first
    cbnz x0, .su_fail
11: ldp x0, x1, [x20, #SC_ISSUE_PFX_P]
    add x2, sp, #112                // quoted STR
    bl SYM(err_debug_quote)
    ADDR x0, err_pfx_pre
    mov x1, #err_pfx_pre_len
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ADDR x2, err_pfx_suf
    mov x3, #err_pfx_suf_len
    add x4, sp, #144
    bl s_cat2
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #144]
    bl SYM(error_config)
    cmp x0, #0
    b.le .su_restore_fail
    mov x25, x0                     // exit status
    cmp x21, #CMD_SYNC
    b.ne 12f
    cbz x28, 2f
    mov x0, x19
    mov x1, x28
    bl s_touch_hold
    cbnz x0, .su_restore_fail
    b 2f
12: // Write commands: HOLD_TWO with existing DB (!F_NO_DB), else HOLD_THREE (no DB or --no-db).
    // Read commands: HOLD_TWO only when !F_NO_DB && !SU_HAS_DB.
    cbz x27, 15f
    mov x1, #HOLD_THREE_BITS
    tbnz x22, #1, 13f               // F_NO_DB -> HOLD_THREE
    cmp x21, #CMD_AUDIT_RECORD      // these make no database
    b.eq 135f
    cmp x21, #CMD_AUDIT_LABEL
    b.eq 135f
    cmp x21, #CMD_AUDIT_COORDINATION
    b.eq 135f
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 14f                     // !SU_HAS_DB -> HOLD_THREE
    b 135f                          // SU_HAS_DB && !F_NO_DB -> HOLD_TWO
13: ADDR x9, s_prefix_two_locks
    bl s_in_list
    cbz x9, 14f
135: mov x1, #HOLD_TWO_BITS
14: mov x0, x19
    bl s_touch_hold
    cbnz x0, .su_restore_fail
    b 2f
15: tbnz x22, #1, 2f
    ADDR x9, SYM(g_su_config)
    ldr x9, [x9]
    cmp x9, #1                      // for an import
    b.eq 16f
    ldrb w9, [x20, #SC_DB_BAD]
    ldr w10, [x19, #SU_HAS_DB]
    orr w9, w9, w10
    cbnz w9, 2f
16: mov x0, x19
    mov x1, #HOLD_TWO_BITS
    bl s_touch_hold
    cbnz x0, .su_restore_fail
2:  mov x0, x25
    b .su_keep_fault

.su_fault_odd_db:                   // [sp, #112]: br's words for something else than a file in the place of beads.db. No lock
    mov w9, #1
    strb w9, [x20, #SC_SAYS_WHY]
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #112]
    bl SYM(error_config)
    b .su_keep_fault

.su_fault_jsonl_name:               // the name says that it isn't one of the tracker's files. The rest is as for a folder there
    ldrb w9, [x20, #SC_JSONL_NAME]
    orr w9, w9, #JN_SAYS
    strb w9, [x20, #SC_JSONL_NAME]
.su_fault_jsonl_nonreg:
    mov x0, x19                     // with --no-db br looks where the ids lead before it looks at this file
    bl SYM(elsewhere_unseen)
    cbnz x0, .su_fail
    mov w9, #1
    strb w9, [x20, #SC_SAYS_WHY]
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    cmp x21, #CMD_SYNC
    b.eq .su_fnr_sync
    bl s_says_opens
    cbz x0, .su_fail
    // show --no-db opens a folder there without a look at it, but not a file whose name can't be
    cmp x21, #CMD_SHOW
    b.ne 1f
    ldrb w9, [x20, #SC_JSONL_NAME]
    tst w9, #JN_SAYS
    b.ne 1f
    tbnz x22, #1, .su_fail
    ldrb w9, [x20, #SC_NO_AUTO_IMPORT]
    cbz w9, 1f
    ldr x9, [x20, #SC_OVERRIDE_DIR] // without an import br doesn't look at the file, not here and not where an id leads
    cbnz x9, .su_fail
    mov x0, x19
    bl SYM(routes_elsewhere)
    cbnz x0, .su_fail
1:  bl s_policy_first
    cbnz x0, .su_fail
    bl s_says_writes
    mov x27, x0                     // x27 = is_write
    mov x28, #0                     // x28 = need_empty_db
    tbnz x22, #1, 15f
    ldr w9, [x19, #SU_HAS_DB]
    cbnz w9, 15f
    ldrb w9, [x20, #SC_JSONL_NAME]
    tst w9, #JN_SAYS
    b.eq 14f
    mov x27, #1                     // a name that can't be is seen under the two locks, before there is a database
    b 18f
14: mov x28, #1                     // !F_NO_DB && !SU_HAS_DB: br creates empty beads.db before failing!
    ldrb w9, [x20, #SC_NO_AUTO_IMPORT]
    cbnz w9, .su_fail               // or goes on with that one: not ported
15: cbnz x27, 18f                   // write commands acquire HOLD_TWO even with --no-db
    cbnz x28, 18f                   // creating empty DB needs clean dirs/locks
    tbnz x22, #1, 2f
18: mov x0, x19
    mov x1, x21
    bl s_check_dirs_ok
    cbnz x0, .su_fail
    b 2f
.su_fnr_sync:
    mov x28, #0                     // CMD_SYNC never creates beads.db on non-reg JSONL
    mov x27, #0                     // what only looks -> zero locks!
    bl s_jn_leads_back
    cbz x0, 17f
    tbnz x22, #1, 17f               // F_NO_DB
    ldr w9, [x19, #SU_HAS_DB]
    cbnz w9, 17f
    mov x27, #1                     // without a database each mode has taken its lock by then,
    ldr x0, [x19, #SU_JSONL]
    add x1, sp, #448
    bl SYM(sys_stat)
    cbz x0, 2f
    mov x28, #1                     // and has made one, if the file isn't there
    b 2f
17: ADDR x0, opt_s_mig_src          // this one asks for the path before it locks anything
    bl s_argv_has
    cbnz x0, 2f
    bl s_sync_looks
    cbz x0, 19f
    bl s_warn_odd_db
    cbnz x0, .su_fail
    b 2f
19: mov x27, #1                     // what changes something -> HOLD_TWO!
2:  ldrb w9, [x20, #SC_JSONL_NAME]
    tbz w9, #5, 21f                 // JN_SAYS
    add x0, sp, #144
    bl s_jn_words
    cbnz x0, .su_fail
    b 23f
21: mov x0, x19
    add x1, sp, #112                // canon_jsonl STR
    bl s_canon_jsonl_path
    cbnz x0, .su_fail
    ADDR x0, err_path_pre
    mov x1, #err_path_pre_len
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ADDR x2, err_path_reg
    mov x3, #err_path_reg_len
    add x4, sp, #144
    bl s_cat2
23:
.su_fnr_say:
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    cbnz x28, 25f
    cbnz x27, 24f
    cmp x21, #CMD_SYNC
    b.eq 25f                        // sync --status -> zero locks
    tbnz x22, #1, 25f
24: mov x0, x19
    mov x1, #HOLD_TWO_BITS
    bl s_touch_hold
    cmp x0, #0
    b.gt .su_keep_fault             // somebody else has one of them: br waits for it first
    b.lt .su_restore_fail
25: ldp x0, x1, [sp, #144]
    bl SYM(error_config)
    cmp x0, #0
    b.le .su_restore_fail
    mov x25, x0
    cbz x28, 3f
    mov x0, x19
    bl SYM(write_make_empty_db)
    cbnz x0, .su_restore_fail
3:  mov x0, x25
    b .su_keep_fault
.su_sync_homeless:                  // where its folder isn't there either, these two have made an empty database before they find out. With one, their lock says it
    tbnz x22, #1, .su_no_jsonl      // F_NO_DB
    ldr w9, [x19, #SU_HAS_DB]
    ldrb w10, [x20, #SC_JSONL_EXT]
    orr w9, w9, w10
    cbnz w9, .su_no_jsonl
    ldrb w9, [x20, #SC_JSONL_NAME]
    cbnz w9, .su_no_jsonl
    bl s_sync_kind
    cmp x0, #SK_FLUSH
    b.eq 1f
    cmp x0, #SK_MERGE
    b.ne .su_no_jsonl
1:  mov x0, x19
    bl SYM(file_jsonl_homeless)
    cbz x0, .su_no_jsonl
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    mov x0, x19
    mov x1, x21
    bl s_check_dirs_ok
    cbnz x0, .su_fail
    ldr x0, [x19, #SU_DIR]
    add x1, sp, #112
    bl SYM(file_canon_dir)
    cbnz x0, .su_fail
    mov x0, x19
    add x1, sp, #112
    add x2, sp, #144
    bl s_jsonl_gone_words
    cbnz x0, .su_fail
    mov x27, #1
    mov x28, #1
    b .su_fnr_say

.su_fault_jsonl_leaf:
    mov x0, x19                     // with --no-db br looks where the ids lead before it looks at this file
    bl SYM(elsewhere_unseen)
    cbnz x0, .su_fail
    // "JSONL source leaf for <external-path sha256=...> must not be a symlink", no lock
    mov x23, #0
    cmp x21, #CMD_SHOW
    b.eq .su_fault_show_file
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    mov x0, x19
    add x1, sp, #112
    bl s_canon_jsonl_path           // the digest is over the whole path
    cbnz x0, .su_fail
    ldp x0, x1, [sp, #112]
    ADDR x2, s_role_ext_path
    add x3, sp, #112                // desc STR
    bl s_desc_path
    ADDR x0, err_jsonl_leaf_pre
    mov x1, #err_jsonl_leaf_pre_len
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ADDR x2, err_leaf_sym
    mov x3, #err_leaf_sym_len
    add x4, sp, #112
    bl s_cat2
    ldp x0, x1, [sp, #112]
    bl SYM(error_config)
    cmp x21, #CMD_SYNC
    b.ne .su_keep_fault
    cmp x0, #0
    b.le .su_restore_fail
    mov x25, x0
    bl s_sync_looks
    cbnz x0, 1f
    mov x0, x19                     // sync --import-only had its locks before
    mov x1, #HOLD_TWO_BITS
    bl s_touch_hold
    cbnz x0, .su_restore_fail
1:  mov x0, x25
    b .su_keep_fault

.su_fault_show_file:                // x23 = 1: a folder. 0: nothing
    // show --no-db reads the file by its name, where every other command goes the safe way
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    bl s_show_lacks_ids             // without an id it asks for that before it reads the file
    tbnz x0, #63, .su_fail
    cbz x0, 1f
    ADDR x0, su_ids
    ADDR x1, su_no_ids
    mov x2, #su_no_ids_len
    bl SYM(error_validation)
    b .su_keep_fault
1:  cbz x23, 2f
    mov x0, x19
    add x1, sp, #112
    bl s_canon_jsonl_path
    cbnz x0, .su_fail
    add x0, sp, #112
    mov x1, x0
    bl SYM(setup_opened_says)
    ldp x0, x1, [sp, #112]
    bl SYM(error_config)
    b .su_keep_fault
2:  mov x0, #-AT_ENOENT
    add x1, sp, #144
    bl SYM(error_os)
    cbnz x0, .su_fail
    ldp x0, x1, [sp, #144]
    bl SYM(error_io)
    b .su_keep_fault

.su_fault_jsonl_symlink:
    mov x0, x19                     // with --no-db br looks where the ids lead before it looks at this file
    bl SYM(elsewhere_unseen)
    cbnz x0, .su_fail
    mov w9, #1
    strb w9, [x20, #SC_SAYS_WHY]
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    cmp x21, #CMD_SYNC
    b.eq .su_fsym_sync
    cmp x21, #CMD_AUDIT_RECORD      // these change something, so br looks at the file before they begin
    b.eq 0f
    cmp x21, #CMD_AUDIT_COORDINATION
    b.eq 0f
    cmp x21, #CMD_AUDIT_LABEL
    b.eq 0f
    cmp x21, #CMD_CONFIG_DELETE
    b.eq 0f
    mov x0, x21
    bl SYM(setup_cmd_opens_storage)
    cbz x0, .su_fail
    b 1f
0:  mov x27, #1
    b 15f
1:  mov x0, x21
    bl SYM(setup_cmd_is_write)
    mov x27, x0                     // x27 = is_write
    cbnz x27, 15f
    tbnz x22, #1, 2f
15: mov x0, x19
    mov x1, x21
    bl s_check_dirs_ok
    cbnz x0, .su_fail
    b 2f
.su_fsym_sync:
    bl s_sync_looks
    mov x27, #1                     // what changes something -> HOLD_TWO
    cbz x0, 2f
    mov x27, #0                     // what only looks -> zero locks
    bl s_warn_odd_db
    cbnz x0, .su_fail
2:  mov x0, x19
    add x1, sp, #112                // canon_jsonl STR
    bl s_canon_jsonl_path
    cbnz x0, .su_fail
    ldr x0, [x19, #SU_DIR]
    add x1, sp, #128                // canon_dir STR
    bl SYM(policy_canonical_path)
    cbnz x0, .su_fail
    mov x0, #32
    bl SYM(arena_alloc)
    mov x23, x0
    mov x1, x0
    mov x0, x19
    bl SYM(file_dead_link_out)
    cbz x0, 24f
    ldp x9, x10, [x23, #16]
    stp x9, x10, [sp, #144]
    cmp x21, #CMD_SYNC
    b.ne .su_sym_out_words
    tbz x0, #0, .su_sym_out_words
    ldp x9, x10, [x23]
    stp x9, x10, [sp, #144]
    b .su_sym_out_sync
24: ldr x0, [x19, #SU_JSONL]
    add x1, sp, #144                // canon_tgt STR
    bl SYM(policy_canonical_path)
    cbnz x0, .su_fail
    // Is canon_tgt strictly inside canon_dir?
    ldp x23, x24, [sp, #128]        // canon_dir.p, canon_dir.n
    ldp x25, x26, [sp, #144]        // canon_tgt.p, canon_tgt.n
    cmp x26, x24
    b.ls .su_sym_out
    mov x0, x25
    mov x1, x24
    mov x2, x23
    mov x3, x24
    bl s_memeq
    cbz x0, .su_sym_out
    ldrb w9, [x25, x24]
    CMP_SEP w9
    b.ne .su_sym_out
    // Inside beads_dir -> Path '<canon_jsonl>' must be a regular file
    ADDR x0, err_path_pre
    mov x1, #err_path_pre_len
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ADDR x2, err_path_reg
    mov x3, #err_path_reg_len
    add x4, sp, #144
    bl s_cat2
    b .su_sym_emit
.su_sym_out:
    cmp x21, #CMD_SYNC
    b.eq .su_sym_out_sync
.su_sym_out_words:
    // Outside beads_dir (non-sync) -> Symlink '<canon_jsonl>' points outside beads directory to '<canon_tgt>'
    ADDR x0, err_sym_pre
    mov x1, #err_sym_pre_len
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ADDR x2, err_sym_mid
    mov x3, #err_sym_mid_len
    add x4, sp, #112
    bl s_cat2
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [sp, #144]          // canon_tgt
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ADDR x2, err_squote
    mov x3, #1
    add x4, sp, #144
    bl s_cat2
    b .su_sym_emit
.su_sym_out_sync:
    // Outside beads_dir (CMD_SYNC) -> Refusing to use JSONL path through symlink escaping .beads: <canon_jsonl> -> <canon_tgt>
    ADDR x0, err_sym_sync_pre
    mov x1, #err_sym_sync_pre_len
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ADDR x2, err_sym_arrow
    mov x3, #err_sym_arrow_len
    add x4, sp, #112
    bl s_cat2
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [sp, #144]          // canon_tgt
    add x4, sp, #144
    bl s_cat2
.su_sym_emit:
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    cbnz x27, 25f
    cmp x21, #CMD_SYNC
    b.eq 3f                         // sync --status -> zero locks
    tbnz x22, #1, 3f
25: mov x0, x19
    mov x1, #HOLD_TWO_BITS
    bl s_touch_hold
    cmp x0, #0
    b.gt .su_keep_fault             // somebody else has one of them: br waits for it first
    b.lt .su_restore_fail
3:  ldp x0, x1, [sp, #144]
    bl SYM(error_config)

.su_keep_fault:
    cmp x0, #0
    b.le .su_restore_fail
    mov x1, x26
    bl SYM(fault_keep)
    b .su_fail
.su_restore_fail:
    ADDR x9, SYM(g_ctx)
    str x26, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
.su_fail:
    mov x0, #NOT_MINE
.su_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #SO_FRAME
    ret

// ============================================================================
// Component 2B: YAML error diagnoser (doctordb.rt::diagnose_yaml_bytes)
// ============================================================================

// ============================================================================
// Component 7: Exported setup_* getters (api.h)
// ============================================================================

// int64_t setup_config_get(const char *key, STR *out): 1 if found in startup or runtime, else 0
FN(setup_config_get)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1                     // out STR*
    mov x20, x0                     // key C str
    bl s_c_len
    mov x1, x0
    mov x0, x20
    mov w2, #'-'
    mov w3, #'_'
    add x4, sp, #32                 // canon STR
    bl s_key_norm_buf
    cbz x0, 8f
    ADDR x0, SYM(g_setup_cfg)
    ldr x1, [sp, #32]
    mov x2, x19
    bl s_cfg_find_vec
    cbnz x0, 9f
    ADDR x0, SYM(g_setup_cfg)
    add x0, x0, #SC_RUN_P
    ldr x1, [sp, #32]
    mov x2, x19
    bl s_cfg_find_vec
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(setup_config_get)

// uint64_t setup_project(uint64_t i, STR *name, STR *path): the i-th project that the configuration names (external_projects.NAME: PATH), both without
// the blanks around them. 1 for a value of the start, 2 for one that counts more, or 0 if there is none any more
//   x19 a vector's entry  x20 how many are left  x21 i  x22 name  x23 path  x24 which vector
FN(setup_project)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x21, x0
    mov x22, x1
    mov x23, x2
    mov x24, #1
    ADDR x9, SYM(g_setup_cfg)
    ldp x19, x20, [x9, #YV_PTR]
1:  cbz x20, 3f
    ldp x0, x1, [x19, #YKV_KEY_P]
    ADDR x2, sp_ext_key
    bl s_starts_n
    cbz x0, 2f
    ldp x9, x10, [x19, #YKV_KEY_P]
    add x9, x9, #18
    sub x10, x10, #18
    stp x9, x10, [x22]
    mov x0, x22
    bl SYM(text_trim)
    ldr x9, [x22, #8]
    cbz x9, 2f                      // it has no name
    cbz x21, 7f
    sub x21, x21, #1
2:  add x19, x19, #YKV_SIZE
    sub x20, x20, #1
    b 1b
3:  mov x0, #0
    cmp x24, #2
    b.eq 9f
    mov x24, #2
    ADDR x9, SYM(g_setup_cfg)
    add x9, x9, #SC_RUN_P
    ldp x19, x20, [x9, #YV_PTR]
    b 1b
7:  ldp x9, x10, [x19, #YKV_VAL_P]
    stp x9, x10, [x23]
    mov x0, x23
    bl SYM(text_trim)
    mov x0, x24
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(setup_project)

// int64_t setup_external_projects(void): 1 if the configuration names the folder of another project
FN(setup_external_projects)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    mov x0, #0
    add x1, sp, #16
    add x2, sp, #32
    bl SYM(setup_project)
    cmp x0, #0
    cset x0, ne
    ldp x29, x30, [sp], #48
    ret
END(setup_external_projects)

// uint64_t setup_file_odd(const SETUP *setup): 1 if br, which takes the prefix from issues.jsonl before it looks where an id leads, may say something about that file: for its name or its
// place, or as it can't be read or isn't UTF-8
FN(setup_file_odd)
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32]: STR  [sp, #48]: STAT_STRUCT
    ldr x19, [x0, #SU_JSONL]
    cbz x19, 8f
    mov x0, x19
    add x1, sp, #48
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 8f
    cbnz x0, 7f
    add x9, sp, #48
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 8f                         // nothing that it reads
    ADDR x9, SYM(g_setup_cfg)
    ldrb w10, [x9, #SC_JSONL_OUTSIDE]
    cbnz w10, 7f
    ldrb w10, [x9, #SC_JSONL_NAME]
    tbz w10, #6, 1f                 // JN_DOTS
    tbz w10, #7, 7f                 // JN_INSIDE
    ldp x0, x1, [x9, #SC_JSONL_RAW]
    bl s_jsonl_name_kind            // with such dots the bits say nothing of the name itself
    mov w10, w0
1:  tbnz w10, #0, 7f                // JN_BAD
    mov x0, x19
    add x1, sp, #32
    bl SYM(file_map)
    cbnz x0, 7f
    ldp x0, x1, [sp, #32]
    bl SYM(k_utf8)
    cbnz x0, 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret
END(setup_file_odd)

FN(setup_no_db)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_NO_DB]
    ret
END(setup_no_db)

// uint64_t setup_fell_back(void): 1 if nobody asked for --no-db, but br goes on so, as the database's schema is too old
FN(setup_fell_back)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_FELL_BACK]
    ret
END(setup_fell_back)

FN(setup_no_auto_import)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_NO_AUTO_IMPORT]
    ret
END(setup_no_auto_import)

// void setup_leave_import(void): from now on as with --no-auto-import (autosync.S)
FN(setup_leave_import)
    ADDR x1, SYM(g_setup_cfg)
    mov w0, #1
    strb w0, [x1, #SC_NO_AUTO_IMPORT]
    ret
END(setup_leave_import)

FN(setup_no_auto_flush)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_NO_AUTO_FLUSH]
    ret
END(setup_no_auto_flush)

// uint64_t opens_twice(void): 1 if `br` has the line's database open twice while it writes: it opens it for the import before the command or the export behind it, and once
// more for the command. Without both it is open only once, and then it can make it anew
FN(opens_twice)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_NO_AUTO_FLUSH]
    cbz w0, 8f
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbnz x0, 1f
    bl SYM(setup_no_auto_import)
1:  cmp x0, #0
    cset x0, eq
    ldp x29, x30, [sp], #16
    ret
8:  mov x0, #1
    ret
END(opens_twice)

FN(setup_history_enabled)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_HISTORY_ENABLED]
    ret
END(setup_history_enabled)

FN(setup_lock_timeout)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w2, [x1, #SC_HAS_LOCK_TIMEOUT]
    cbz w2, 1f
    ldr x2, [x1, #SC_LOCK_TIMEOUT]
    str x2, [x0]
    mov x0, #1
    ret
1:  mov x0, #0
    ret
END(setup_lock_timeout)

FN(setup_actor)
    ADDR x1, SYM(g_setup_cfg)
    ldp x2, x3, [x1, #SC_ACTOR_P]
    cbz x2, 1f
    stp x2, x3, [x0]
    mov x0, #1
    ret
1:  stp xzr, xzr, [x0]
    mov x0, #0
    ret
END(setup_actor)

FN(setup_display_color)
    ADDR x1, SYM(g_setup_cfg)
    ldrsb x0, [x1, #SC_DISPLAY_COLOR]
    ret
END(setup_display_color)

FN(setup_retention_days)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w2, [x1, #SC_HAS_RETENTION]
    cbz w2, 1f
    ldr x2, [x1, #SC_RETENTION_DAYS]
    str x2, [x0]
    mov x0, #1
    ret
1:  mov x0, #0
    ret
END(setup_retention_days)

FN(setup_inherited_enabled)
    ADDR x1, SYM(g_elsewhere)       // br asks the line's own tracker, which doesn't have the issues of another one
    ldr x1, [x1]                    // EL_DIR
    cbnz x1, 8f
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_INHERITED_ENABLED]
    ret
8:  mov x0, #0
    ret
END(setup_inherited_enabled)

FN(setup_prefix_unusable)
    ADDR x1, SYM(g_su_words)        // it doesn't come to that
    ldr x1, [x1, #16]
    mov x0, #0
    cbnz x1, 1f
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_PREFIX_UNUSABLE]
1:  ret
END(setup_prefix_unusable)

FN(setup_has_configured_prefix)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_HAS_CONFIGURED_PFX]
    ret
END(setup_has_configured_prefix)

// int64_t setup_jsonl_named(void): 1 if BEADS_JSONL says where issues.jsonl is. `br` then spells it in its messages as it's spelled there
FN(setup_jsonl_named)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_JSONL_NAMED]
    ret
END(setup_jsonl_named)

// uint64_t setup_jsonl_by_db(void): 1 if it's the file beside the database of --db. `br` makes that folder's path whole, without its links
FN(setup_jsonl_by_db)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_JSONL_BY_DB]
    ret
END(setup_jsonl_by_db)

FN(setup_db_place)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_DB_PLACE]
    ret
END(setup_db_place)

// uint64_t setup_source(STR *out): the tracker's folder as it was found, before redirects and with its links. 1 if --db or a variable names it:
// then it's spelled as there. 0 if it was found on the way up from this folder
FN(setup_source)
    ADDR x1, SYM(g_setup_cfg)
    ldp x2, x3, [x1, #SC_SOURCE_P]
    stp x2, x3, [x0]
    ldrb w0, [x1, #SC_SOURCE_NAMED]
    ret
END(setup_source)

FN(setup_has_cli_db)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_HAS_CLI_DB]
    ret
END(setup_has_cli_db)

// s_jsonl_by_link(x0 = const SETUP *): 1 if a folder between the tracker's and issues.jsonl is a link
.p2align 2
s_jsonl_by_link:
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x9, x10, [x0, #SU_DIR]
    ldp x20, x21, [x0, #SU_JSONL]
    cmp x21, x10
    b.ls 8f
    mov x22, x10                    // for a file that isn't spelled below the folder every component counts
    ldrb w11, [x20, x10]
    CMP_SEP w11
    b.eq 1f
    mov x22, #0
1:  mov x0, x20
    mov x1, x21
    bl s_dup_z
    mov x20, x0
2:  add x22, x22, #1
    cmp x22, x21
    b.hs 8f
    ldrb w9, [x20, x22]
    CMP_SEP w9
    b.ne 2b
    strb wzr, [x20, x22]
    mov x0, #AT_FDCWD
    mov x1, x20
    add x2, sp, #64
    bl SYM(sys_statat)
    mov w9, #SEP
    strb w9, [x20, x22]
    cbnz x0, 2b
    add x9, sp, #64
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFLNK
    b.ne 2b
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret

// uint64_t path_climbs(const uint8_t *p, uint64_t n): 1 if a component of the path is "..", else 0
FN(path_climbs)
s_has_dots:                         // (leaf)
    add x2, x0, x1
1:  mov x3, #0                      // the component's length, and x4 = 1 while it has only points
    mov x4, #1
2:  cmp x0, x2
    b.hs 3f
    ldrb w9, [x0]
    add x0, x0, #1
    CMP_SEP w9
    b.eq 3f
    add x3, x3, #1
    cmp w9, #'.'
    b.eq 2b
    mov x4, #0
    b 2b
3:  cbz x4, 4f
    cmp x3, #2
    b.eq 5f
4:  cmp x0, x2
    b.lo 1b
    mov x0, #0
    ret
5:  mov x0, #1
    ret
END(path_climbs)

// s_has_git_comp(x0 = p, x1 = n): 1 if any '/'-separated component is ".git", else 0 (leaf)
.p2align 2
s_has_git_comp:
    add x2, x0, x1
1:  cmp x0, x2
    b.hs 8f
    ldrb w9, [x0]
    CMP_SEP w9
    b.ne 2f
    add x0, x0, #1
    b 1b
2:  mov x3, x0                      // comp start
3:  cmp x0, x2
    b.hs 4f
    ldrb w9, [x0]
    CMP_SEP w9
    b.eq 4f
    add x0, x0, #1
    b 3b
4:  sub x4, x0, x3
    cmp x4, #4
    b.ne 1b
    ldrb w9, [x3, #0]
    cmp w9, #'.'
    b.ne 1b
    ldrb w9, [x3, #1]
    cmp w9, #'g'
    b.ne 1b
    ldrb w9, [x3, #2]
    cmp w9, #'i'
    b.ne 1b
    ldrb w9, [x3, #3]
    cmp w9, #'t'
    b.ne 1b
    mov x0, #1
    ret
8:  mov x0, #0
    ret

// ============================================================================
// Read-only data & tables
// ============================================================================

RODATA
str_empty_lit:          .asciz ""
str_dot:                .asciz "."
str_dotdot:             .asciz ".."
str_beads:              .asciz ".beads"
str_under_beads:        .asciz "_beads"
str_git:                .asciz ".git"
str_gitdir_pfx:         .asciz "gitdir:"
str_commondir:          .asciz "commondir"
str_worktrees:          .asciz "worktrees"
str_redirect:           .asciz "redirect"
str_town:               .ascii "mayor" SEP_S "town.json\0"
str_policy_yaml:        .asciz "policy.yaml"
str_routes_jsonl:       .asciz "routes.jsonl"
str_metadata_json:      .asciz "metadata.json"
s_not_utf8:             .asciz "stream did not contain valid UTF-8"
str_config_yaml:        .asciz "config.yaml"
str_default_pfx:        .asciz "br"
str_home_legacy:        .ascii ".beads" SEP_S "config.yaml\0"
str_home_beads:         .ascii ".config" SEP_S "beads" SEP_S "config.yaml\0"
str_home_bd:            .ascii ".config" SEP_S "bd" SEP_S "config.yaml\0"

yaml_signs:             .asciz "-?:,[]{}#&*!|>'\"%@`"
y_lit_true:             .asciz "true"
y_lit_false:            .asciz "false"

mkey_database:          .asciz "database"
mkey_jsonl:             .asciz "jsonl_export"
mkey_backend:           .asciz "backend"
mkey_retention:         .asciz "deletions_retention_days"
mval_beads_db:          .asciz "beads.db"
mval_issues_jsonl:      .asciz "issues.jsonl"
mval_beads_jsonl:       .asciz "beads.jsonl"
lit_null:               .asciz "null"

ckey_issue_prefix:      .asciz "issue_prefix"
ckey_prefix:            .asciz "prefix"
ckey_inherited_context: .asciz "inherited_context"
ckey_enabled:           .asciz "enabled"
ck_no_db:               .asciz "no_db"
ck_no_dot_db:           .asciz "no.db"
ck_sync_ai:             .asciz "sync.auto_import"
ck_sync_a_dot_i:        .asciz "sync.auto.import"
ck_no_ai:               .asciz "no_auto_import"
ck_no_a_dot_i:          .asciz "no.auto.import"
ck_sync_af:             .asciz "sync.auto_flush"
ck_sync_a_dot_f:        .asciz "sync.auto.flush"
ck_no_af:               .asciz "no_auto_flush"
ck_no_a_dot_f:          .asciz "no.auto.flush"
ck_sync_he:             .asciz "sync.history_enabled"
ck_sync_h_dot_e:        .asciz "sync.history.enabled"
ck_no_hist:             .asciz "no_history"
ck_no_dot_hist:         .asciz "no.history"
ck_lock_timeout:        .asciz "lock_timeout"
ck_actor:               .asciz "actor"
ck_db:                  .asciz "db"
ck_disp_dot_col:        .asciz "display.color"
ck_disp_col:            .asciz "display_color"

env_bd:                 .asciz "BD_"
env_fsqlite:            .asciz "FSQLITE_"
env_fsqlite_db:         .asciz "FSQLITE_TRUSTED_UNIX_DATABASE="
env_fsqlite_gid:        .asciz "FSQLITE_TRUSTED_UNIX_GID="
env_home:               .asciz "HOME="
env_beads_dir:          .asciz "BEADS_DIR="
env_bd_db:              .asciz "BD_DB="
env_bd_database:        .asciz "BD_DATABASE="
env_beads_db:           .asciz "BEADS_DB="
env_beads_jsonl:        .asciz "BEADS_JSONL="
env_beads_cache:        .asciz "BEADS_CACHE_DIR="
env_br_fmt:             .asciz "BR_OUTPUT_FORMAT="
env_toon_fmt:           .asciz "TOON_DEFAULT_FORMAT="
env_br_inh:             .asciz "BR_INHERITED_CONTEXT="
env_br_fastopen:        .asciz "BR_DISABLE_READ_ONLY_FAST_OPEN="
env_br_scache:          .asciz "BR_STARTUP_CACHE="
env_no_color:           .asciz "NO_COLOR="
env_term:               .asciz "TERM="

env_a_flush:            .asciz "BEADS_FLUSH_DEBOUNCE="
key_a_flush:            .asciz "flush-debounce"
env_a_ident:            .asciz "BEADS_IDENTITY="
key_a_ident:            .asciz "identity"
env_a_remote:           .asciz "BEADS_REMOTE_SYNC_INTERVAL="
key_a_remote:           .asciz "remote-sync-interval"
env_a_daemon:           .asciz "BEADS_AUTO_START_DAEMON="
key_a_daemon:           .asciz "no-daemon"

sp_git:                 .asciz "git."
sp_routing:             .asciz "routing."
sp_validation:          .asciz "validation."
sp_directory:           .asciz "directory."
sp_sync:                .asciz "sync."
sp_display:             .asciz "display."
sp_ext_proj:            .asciz "external-projects."
sp_ext_key:             .asciz "external_projects."

se_no_db:               .asciz "no-db"
se_no_daemon:           .asciz "no-daemon"
se_no_af:               .asciz "no-auto-flush"
se_no_ai:               .asciz "no-auto-import"
se_no_hist:             .asciz "no-history"
se_json:                .asciz "json"
se_db:                  .asciz "db"
se_actor:               .asciz "actor"
se_identity:            .asciz "identity"
se_flush_deb:           .asciz "flush-debounce"
se_lock_to:             .asciz "lock-timeout"
se_rem_sync:            .asciz "remote-sync-interval"
se_no_git:              .asciz "no-git-ops"
se_no_push:             .asciz "no-push"
se_sync_br:             .asciz "sync-branch"
se_sync_dot_br:         .asciz "sync.branch"
se_ext_proj:            .asciz "external-projects"
se_hier_max:            .asciz "hierarchy.max-depth"

exj_1:                  .asciz "beads.base.jsonl"
exj_2:                  .asciz "deletions.jsonl"
exj_3:                  .asciz "interactions.jsonl"
exj_4:                  .asciz "routes.jsonl"
exj_5:                  .asciz "last-touched"
exj_6:                  .asciz "beads.left.jsonl"
exj_7:                  .asciz "beads.right.jsonl"
exj_8:                  .asciz "merge-artifacts.jsonl"

name_journal:           .asciz "-journal"
name_wal:               .asciz "-wal"
name_shm:               .asciz "-shm"
name_wal_cert:          .asciz "-wal-cert"
name_wal_cert_head:     .asciz "-wal-cert-head"
name_ns_gate:           .asciz "-fsqlite-ns-gate"
name_ns_use:            .asciz "-fsqlite-ns-use"
name_mig_state:         .asciz ".fsqlite-migration-state"
name_trans_suf:         .asciz ".transition.lock"
name_recovery:          .asciz ".br_recovery"
name_br:                .asciz ".br-"
name_br_db_write:       .asciz ".br-db-write-"
name_br_openers:        .asciz ".br-db-openers-"
name_write_lock:        .asciz ".write.lock"
s_sqlite_magic:         .ascii "SQLite format 3\0"
opt_s_status:           .asciz "--status"
opt_s_flush:            .asciz "--flush-only"
opt_s_import:           .asciz "--import-only"
opt_s_rename_pfx:       .asciz "--rename-prefix"
opt_s_merge:            .asciz "--merge"
opt_s_reconcile:        .asciz "--reconcile"
opt_s_rec_add:          .asciz "--reconcile-additive"
opt_s_additive: .asciz "--reconcile-additive"
opt_s_dry_run:          .asciz "--dry-run"
opt_s_witness:          .asciz "--witness"
opt_s_mig_src:          .asciz "--migrate-source-repo-path"
opt_s_apply:            .asciz "--apply"
opt_s_skip:             .asciz "--skip-invalid-records"
opt_s_allow_ext:        .asciz "--allow-external-jsonl"
TEXT_LIT err_sync_ext_pre, "Refusing to use JSONL path outside .beads: "
TEXT_LIT err_sync_ext_suf, ".\nHint: pass --allow-external-jsonl if this is intentional."
TEXT_LIT err_redir_not_beads, "Redirect target must be a .beads or _beads directory: "
TEXT_LIT err_redir_gone, "Redirect target not found: "
TEXT_LIT err_redir_long, "Redirect file exceeds maximum size of 4096 bytes: "
TEXT_LIT err_redir_loop, "Redirect loop detected: "
TEXT_LIT err_outside_beads, " is outside .beads; pass --allow-external-jsonl to authorize it"
TEXT_LIT su_ext_now_pre, "Cannot resolve the project .beads directory for database override '"
TEXT_LIT su_ext_now_suf, "'; run from the target workspace or set BEADS_DIR"
TEXT_LIT su_ext_now_msg, ": Beads not initialized: run 'br init' first"
TEXT_LIT su_ext_now_hint, "Run: br init"
su_code_not_init: .asciz "NOT_INITIALIZED"
TEXT_LIT su_who_db, "database override '"
TEXT_LIT su_who_end, "'"
TEXT_LIT su_who_dir, "BEADS_DIR"
TEXT_LIT su_not_there, " not found or not a .beads directory: "
TEXT_LIT su_is_invalid, " is invalid"
TEXT_LIT su_config_error, ": Configuration error: "
TEXT_LIT su_hid_nonreg, "schema migration family member is not a regular file: "
su_wrapper: .asciz "wrapper_context"
su_code_config: .asciz "CONFIG_ERROR"
TEXT_LIT err_pfx_pre,         "issue_prefix "
TEXT_LIT err_pfx_suf,         " contains no usable ASCII letters, digits, or separators"
TEXT_LIT err_path_pre,        "Path '"
TEXT_LIT err_path_reg,        "' must be a regular file"
TEXT_LIT err_opened_pre,      "Opened fd for "
TEXT_LIT err_opened_end,      " is not a regular file (possible TOCTOU swap after path validation)"
TEXT_LIT err_sym_pre,         "Symlink '"
TEXT_LIT err_sym_mid,         "' points outside beads directory to '"
TEXT_LIT err_sym_sync_pre,    "Refusing to use JSONL path through symlink escaping .beads: "
TEXT_LIT err_db_par_pre,      "Could not canonicalize database lock authority parent for "
TEXT_LIT err_jsonl_trav_pre,  "Could not securely traverse JSONL source "
TEXT_LIT err_jsonl_pin_pre,   "Could not open pinned JSONL leaf "
TEXT_LIT err_jsonl_leaf_pre,  "JSONL source leaf for "
TEXT_LIT err_leaf_sym,        " must not be a symlink"
TEXT_LIT err_colon_sp,        ": "
TEXT_LIT s_desc_mid,          " sha256="
su_ids: .asciz "ids"
TEXT_LIT su_no_ids, "no issue IDs provided and no last-touched issue"
s_role_db_auth:               .asciz "database-authority"
s_role_ext_path:              .asciz "external-path"
TEXT_LIT err_sym_arrow,       " -> "
err_squote:             .asciz "'"
yd_colon_sp:            .asciz ": "
yd_col:                 .asciz " column "
yd_int_pre:             .asciz "invalid type: integer `"
yd_int_u128:            .asciz "` as u128, expected any YAML value at line "
yd_int_i128:            .asciz "` as i128, expected any YAML value at line "
yd_mapval1:             .asciz "mapping values are not allowed in this context at line "
yd_tab_plain1:          .asciz "found a tab character that violates indentation at line "
yd_tab_plain2:          .asciz ", while scanning a plain scalar at line "
yd_tab_tok1:            .asciz "found character that cannot start any token at line "
yd_tab_tok2:            .asciz ", while scanning for the next token"
yd_dupkey1:             .asciz "duplicate entry with key \""
yd_flow1:               .asciz "did not find expected node content at line "
yd_flow2:               .asciz ", while parsing a flow node"
yd_seq1:                .asciz "did not find expected ',' or ']' at line "
yd_map1:                .asciz "did not find expected ',' or '}' at line "
yd_seq2:                .asciz ", while parsing a flow sequence"
yd_map2:                .asciz ", while parsing a flow mapping"
yd_quote1:              .asciz "found unexpected end of stream at line "
yd_quote2:              .asciz ", while scanning a quoted scalar"
yd_at_line:             .asciz " at line "
yd_flow_signs:          .asciz ",[]{}"
yd_flow_unsure:         .asciz "&*!|>%@`"

RELRO
.p2align 3
startup_prefixes:
    .quad sp_git
    .quad sp_routing
    .quad sp_validation
    .quad sp_directory
    .quad sp_sync
    .quad sp_display
    .quad sp_ext_proj
    .quad 0

startup_exact:
    .quad se_no_db
    .quad se_no_daemon
    .quad se_no_af
    .quad se_no_ai
    .quad se_no_hist
    .quad se_json
    .quad se_db
    .quad se_actor
    .quad se_identity
    .quad se_flush_deb
    .quad se_lock_to
    .quad se_rem_sync
    .quad se_no_git
    .quad se_no_push
    .quad se_sync_br
    .quad se_sync_dot_br
    .quad se_ext_proj
    .quad se_hier_max
    .quad 0

beads_env_aliases:
    .quad env_a_flush, key_a_flush
    .quad env_a_ident, key_a_ident
    .quad env_a_remote, key_a_remote
    .quad env_a_daemon, key_a_daemon
    .quad 0, 0

excluded_jsonl_names:
    .quad exj_1
    .quad exj_2
    .quad exj_3
    .quad exj_4
    .quad exj_5
    .quad exj_6
    .quad exj_7
    .quad exj_8
    .quad 0

NOTE_STACK
