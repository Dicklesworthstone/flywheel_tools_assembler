// write.S (arm64): shared write path for br (SPEC.md S12, S13.7, S77.6; api.h "Writing").
//   write_actor(SETUP *, const LINE *, STR *out): S12.4 actor (--actor, BD_ACTOR, config.yaml, USER, unknown).
//   write_one(SETUP *, ISSUE *, change_cb, void *more): the five steps around one change of one issue.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "page.h"
#include "hold.h"
#include "line.h"

// CHANGE struct offsets (matching api.h: { PAGER *pager; DB *db; SETUP *setup; STR actor; DATE now; })
#define CH_PAGER 0
#define CH_DB    8
#define CH_SETUP 16
#define CH_ACTOR 24
#define CH_NOW   40
#define CH_SIZE  64

// Write work frame allocated in arena by write_one
#define WW_CHANGE    0      // CHANGE (64)
#define WW_OLD       64     // STR: mapped old issues.jsonl
#define WW_NEW       80     // STR: new issues.jsonl from export_file
#define WW_TARGET    96     // STR: saved target issue id
#define WW_SET       112    // SET (64) for --no-db
#define WW_HASH      176    // uint8_t[32]: jsonl_content_hash
#define WW_ONE_PTR   208    // const ISSUE *[1] (8 bytes)
#define WW_NO_FLUSH  216    // u64: 1 if only the database is written (--no-auto-flush, or the configuration's)
#define WW_EMPTY     224    // STR {0, 0} (16 bytes), of --no-db
#define WW_HAS_JSONL 240    // u64: 1 if issues.jsonl exists under locks
#define WW_EX_OUT    248    // u64: WEX out bits (bit0=did_db_write, bit1=did_export)
#define WW_HOLD      256    // HOLD (H_SIZE = 128 bytes)
#define WW_SIZE      (256 + H_SIZE)

// Shared DB export call block for w_db_export (112 bytes)
#define WX_CHANGE    0      // CHANGE *
#define WX_CHANGED   8      // const ISSUE *const *
#define WX_NCHANGED  16     // uint64_t
#define WX_OLD       24     // STR (mapped old issues.jsonl; {0,0} if !has_jsonl)
#define WX_NEW       40     // STR (out: new issues.jsonl bytes if WX_OUT_EXPORT)
#define WX_HASH      56     // uint8_t[32]: jsonl_content_hash of new
#define WX_FLAGS     88     // u64 in: bit0=no_flush, bit1=has_jsonl
#define WX_OUT       96     // u64 out: bit0=did_db_write, bit1=did_export
#define WX_SIZE      112

// Metadata scan results for w_meta_scan (80 bytes)
#define WM_NFLUSH    0      // u64: 1 if needs_flush == "true"
#define WM_UNIMP     8      // u64: 1 if jsonl_unimported_source == "true"
#define WM_RVER_ONE  16     // u64: 1 if jsonl_row_receipt_version == "1"
#define WM_HASH      24     // STR: jsonl_content_hash
#define WM_OMITTED   40     // STR: import_omitted_ids
#define WM_PURGED    56     // STR: purged_ids_pending_export
#define WM_SEEN      72     // u64: bitmask of seen tracked keys
#define WM_SIZE      80

// JSONV constants (matching api.h & jsonv.S)
#define W_JV_STR     5
#define W_JV_ARRAY   6
#define W_JV_SIZE    24
#define W_JERR_SIZE  32

RODATA
w_env_user:     .asciz "USER="
w_env_rust_log: .asciz "RUST_LOG="
w_env_tmpdir:   .asciz "TMPDIR="
w_lit_tmp:      .asciz "/tmp"
w_sqlite_magic: .ascii "SQLite format 3\0"
w_sync_pend1:   .ascii "sync_merge_pending_v1"
w_sync_pend2:   .ascii "sync_merge_pending_v2"
w_lit_nflush:   .ascii "needs_flush"
w_lit_jchash:   .ascii "jsonl_content_hash"
w_lit_unknown:  .ascii "unknown"
w_lit_true:     .ascii "true"
w_lit_ext:      .ascii "external:"
TEXT_LIT w_mk_unimp,    "jsonl_unimported_source"
TEXT_LIT w_mk_rver,     "jsonl_row_receipt_version"
TEXT_LIT w_mk_omitted,  "import_omitted_ids"
TEXT_LIT w_mk_purged,   "purged_ids_pending_export"
TEXT_LIT w_lit_one,     "1"
TEXT_LIT w_lit_wisp,    "-wisp-"
TEXT_LIT w_lit_index,   "index"
TEXT_LIT w_lit_eh_idx,  "sqlite_autoindex_export_hashes_1"
TEXT_LIT w_empty_sha,   "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
w_pfx_db_dash:  .ascii "beads.db-"
w_pfx_openers:  .ascii ".br-db-openers-"
w_cert_magic:   .ascii "FSQLCERT\004\000"
w_suf_wal:      .asciz "-wal"
w_suf_shm:      .asciz "-shm"
w_suf_journal:  .asciz "-journal"
w_suf_cert:     .asciz "-wal-cert"
w_suf_chead:    .asciz "-wal-cert-head"
w_suf_ns_gate:  .asciz "-fsqlite-ns-gate"
w_suf_ns_use:   .asciz "-fsqlite-ns-use"
w_suf_mig:      .asciz ".fsqlite-migration-state"
TEXT_LIT w_hist_pre,  "History directory '"
TEXT_LIT w_hist_link, "/.br_history' must not be a symlink"
TEXT_LIT w_hist_dir,  "/.br_history' must be a directory"

RELRO
.p2align 3
w_beside:
    .quad w_suf_wal, w_suf_shm, w_suf_journal, w_suf_cert, w_suf_chead, w_suf_ns_gate, w_suf_ns_use, w_suf_mig, 0

TEXT

// w_c_len(x0 = C string) -> x0 = length. Clobbers x1, w2.
.p2align 2
w_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// w_eq_lower(x0 = p, x1 = n, x2 = lower_lit, x3 = lit_len) -> x0 = 1 if ASCII case-insensitive equal, else 0.
.p2align 2
w_eq_lower:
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
    cmp w5, w6
    b.ne 9f
    add x4, x4, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// w_starts_bytes(x0 = p, x1 = n, x2 = prefix, x3 = prefix_len) -> x0 = 1 if p starts with prefix, else 0.
.p2align 2
w_starts_bytes:
    cmp x1, x3
    b.lo 9f
    mov x4, #0
1:  cmp x4, x3
    b.hs 8f
    ldrb w5, [x0, x4]
    ldrb w6, [x2, x4]
    cmp w5, w6
    b.ne 9f
    add x4, x4, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// w_trim_utf8(x0 = p, x1 = n, x2 = STR *out): trims leading and trailing Unicode White_Space via white/skip_white.
.p2align 2
w_trim_utf8:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // p
    add x20, x0, x1                 // end
    mov x21, x2                     // out
    cbz x1, 5f
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
1:  cmp x19, x20
    b.hs 5f
    // Try trailing white width 3, 2, 1
    sub x9, x20, x19
    cmp x9, #3
    b.lo 2f
    sub x0, x20, #3
    mov x1, x20
    bl SYM(white)
    cmp x0, #3
    b.ne 2f
    sub x20, x20, #3
    b 1b
2:  sub x9, x20, x19
    cmp x9, #2
    b.lo 3f
    sub x0, x20, #2
    mov x1, x20
    bl SYM(white)
    cmp x0, #2
    b.ne 3f
    sub x20, x20, #2
    b 1b
3:  sub x0, x20, #1
    mov x1, x20
    bl SYM(white)
    cmp x0, #1
    b.ne 5f
    sub x20, x20, #1
    b 1b
5:  sub x9, x20, x19
    stp x19, x9, [x21]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// uint64_t write_is_blank(const uint8_t *p, uint64_t n): 1 if all Unicode White_Space (or empty), else 0.
FN(write_is_blank)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    cbz x1, 1f
    add x19, x0, x1
    mov x1, x19
    bl SYM(skip_white)
    cmp x0, x19
    cset x0, eq
    b 2f
1:  mov x0, #1
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(write_is_blank)

// void write_date_str(const DATE *d, STR *out): formats DATE via out_date into arena (NUL-terminated), restoring CTX_OUT_LEN.
FN(write_date_str)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x1                     // out
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]    // saved out_len
    bl SYM(out_date)
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x22, x9, x21                // len
    add x0, x22, #1
    bl SYM(arena_alloc)
    ldr x9, [x20, #CTX_OUT_PTR]
    add x9, x9, x21                 // src
    mov x10, #0
1:  cmp x10, x22
    b.hs 2f
    ldrb w11, [x9, x10]
    strb w11, [x0, x10]
    add x10, x10, #1
    b 1b
2:  strb wzr, [x0, x22]
    str x21, [x20, #CTX_OUT_LEN]
    stp x0, x22, [x19]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(write_date_str)

// int64_t write_layer_actor(SETUP *setup, const LINE *line, STR *out):
// S12.4 the actor that somebody set: --actor, else setup.S's, from BD_ACTOR and the configuration's files. Trimmed. Where the one that counts
// is blank, there is none. 0 if found, 1 if not. Behind setup_open.
FN(write_layer_actor)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x1                     // line (may be 0)
    mov x21, x2                     // out
    stp xzr, xzr, [x21]
    cbz x19, 1f
    mov x0, x19
    mov w1, #OPT_ACTOR
    bl SYM(line_value)
    cbnz x0, 2f
1:  mov w0, #OPT_ACTOR
    bl SYM(line_global)
    cbz x0, 3f
2:  mov x20, x0
    bl w_c_len
    mov x1, x0
    mov x0, x20
    mov x2, x21
    bl w_trim_utf8
    ldr x9, [x21, #8]
    cmp x9, #0
    cset x0, eq
    b 9f
3:  mov x0, x21
    bl SYM(setup_actor)
    eor x0, x0, #1
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(write_layer_actor)

// int64_t write_actor(SETUP *setup, const LINE *line, STR *out):
// S12.4 actor: layer_actor, else trimmed $USER, else "unknown". Returns NOT_MINE if odd config/env or contains \n/\r.
FN(write_actor)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x2                     // out
    bl SYM(write_layer_actor)
    cmn x0, #1
    b.eq 95f
    cbz x0, 30f                     // found in layer

    // Fallback: trimmed $USER
    ADDR x0, w_env_user
    bl SYM(env_find)
    cbz x0, 20f
    mov x20, x0
    bl w_c_len
    mov x21, x0
    mov x0, x20
    mov x1, x21
    bl SYM(k_utf8)
    cbz x0, 95f
    mov x0, x20
    mov x1, x21
    mov x2, x19
    bl w_trim_utf8
    ldr x9, [x19, #8]
    cbnz x9, 30f

20: ADDR x9, w_lit_unknown
    mov x10, #7
    stp x9, x10, [x19]

30: // Actors may contain \n/\r (export.S JSON-escapes created_by; file.S::last_touched omits line 2)
    mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(write_actor)

// w_count_nonblank_lines(x0 = p, x1 = n) -> x0 = count of lines having any byte not in {' ', '\t', '\r', '\n'}.
.p2align 2
w_count_nonblank_lines:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // cur
    add x20, x0, x1                 // end
    mov x21, #0                     // count
1:  cmp x19, x20
    b.hs 9f
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    add x22, x19, x0                // line_end
    mov x9, x19
2:  cmp x9, x22
    b.hs 4f
    ldrb w10, [x9], #1
    cmp w10, #' '
    b.eq 2b
    cmp w10, #'\t'
    b.eq 2b
    cmp w10, #'\r'
    b.eq 2b
    add x21, x21, #1
4:  mov x19, x22
    cmp x19, x20
    b.hs 9f
    add x19, x19, #1                // skip '\n'
    b 1b
9:  mov x0, x21
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// w_crc32c(x0 = p, x1 = n) -> w0 = CRC-32C (Castagnoli, poly 0x82f63b78), matching store.rt::crc. Leaf.
.p2align 2
w_crc32c:
    mov w2, #0xffffffff
    movz w5, #0x3b78
    movk w5, #0x82f6, lsl #16       // 0x82f63b78
    mov x3, #0
1:  cmp x3, x1
    b.hs 4f
    ldrb w4, [x0, x3]
    eor w2, w2, w4
    mov w6, #8
2:  tst w2, #1
    lsr w2, w2, #1
    b.eq 3f
    eor w2, w2, w5
3:  sub w6, w6, #1
    cbnz w6, 2b
    add x3, x3, #1
    b 1b
4:  mvn w0, w2
    ret

// w_cert_record_size(x0 = p, x1 = n) -> x0 = size of trailing v4 FSQLCERT record, or 0 if invalid (store.rt::record_size).
.p2align 2
w_cert_record_size:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // p
    mov x20, x1                     // n
    cmp x20, #24
    b.lo 9f
    // Trailing 4-byte LE size at p[n-4..n]
    sub x9, x20, #4
    ldrb w10, [x19, x9]
    ldrb w11, [x19, x9]             // dummy; load 4 bytes LE safely
    add x9, x19, x9
    ldrb w10, [x9]
    ldrb w11, [x9, #1]
    orr w10, w10, w11, lsl #8
    ldrb w11, [x9, #2]
    orr w10, w10, w11, lsl #16
    ldrb w11, [x9, #3]
    orr w10, w10, w11, lsl #24
    uxtw x21, w10                   // size
    cmp x21, #24
    b.lo 9f
    cmp x21, x20
    b.hi 9f
    sub x9, x20, x21
    add x22, x19, x9                // one = p + (n - size)
    // Check magic "FSQLCERT\x04\x00" (10 bytes)
    mov x0, x22
    ADDR x1, w_cert_magic
    mov x2, #10
    bl SYM(k_equal)
    cbz x0, 9f
    // Check LE u32 at one+10 == size
    ldrb w10, [x22, #10]
    ldrb w11, [x22, #11]
    orr w10, w10, w11, lsl #8
    ldrb w11, [x22, #12]
    orr w10, w10, w11, lsl #16
    ldrb w11, [x22, #13]
    orr w10, w10, w11, lsl #24
    uxtw x10, w10
    cmp x10, x21
    b.ne 9f
    // Check CRC-32C of one[0..size-8] == LE u32 at one[size-8]
    mov x0, x22
    sub x1, x21, #8
    bl w_crc32c
    sub x9, x21, #8
    add x9, x22, x9
    ldrb w10, [x9]
    ldrb w11, [x9, #1]
    orr w10, w10, w11, lsl #8
    ldrb w11, [x9, #2]
    orr w10, w10, w11, lsl #16
    ldrb w11, [x9, #3]
    orr w10, w10, w11, lsl #24
    cmp w0, w10
    b.ne 9f
    mov x0, x21
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// w_join_suffix(x0 = base_p, x1 = base_n, x2 = suf_cstr) -> x0 = NUL-terminated path in arena.
.p2align 2
w_join_suffix:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x21
    bl w_c_len
    add x0, x0, x20
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  add x11, x0, x20
    mov x12, x21
3:  ldrb w10, [x12], #1
    strb w10, [x11], #1
    cbnz w10, 3b
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// w_check_sidecar_rw(x0 = path, x1 = flags: bit0=require_empty, bit1=max40_nlink1, bit2=check_loose, x2 = db_mode)
// Returns 0 if absent or valid regular file (O_RDWR openable), NOT_MINE otherwise.
.p2align 2
w_check_sidecar_rw:
    stp x29, x30, [sp, #-(64 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // path
    mov x20, x1                     // flags
    mov x21, x2                     // db_mode
    mov x0, #AT_FDCWD
    mov x1, x19
    add x2, sp, #64
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 80f                        // absent -> ok
    tbnz x0, #63, 95f
    add x9, sp, #64
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
    ldrh w11, [x9, #STAT_LINKS_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
    ldr w11, [x9, #STAT_LINKS_OFF]  // u32 on arm64, and the low half of a u64 on x86-64
#endif
    and w12, w10, #0170000
    cmp w12, #0100000               // must be S_IFREG (no symlink, dir, FIFO)
    b.ne 95f
    ldr x22, [x9, #STAT_SIZE_OFF]
    tbz x20, #0, 1f
    cbnz x22, 95f                   // require_empty (-journal)
1:  tbz x20, #1, 2f
    cmp x11, #1
    b.ne 95f                        // nlink == 1 (-fsqlite-ns-*)
    cmp x22, #40
    b.hi 95f                        // size <= 40 (-fsqlite-ns-use)
2:  tbz x20, #2, 3f
    // Not looser than db_mode on group/other bits (conservative: require (mode & 077 & ~db_mode) == 0)
    and w12, w10, #077
    bic w12, w12, w21
    cbnz w12, 95f
3:  mov x0, x19
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 95f
    bl SYM(sys_close)
80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(64 + STAT_STRUCT)
    ret

// int64_t write_ready(SETUP *setup, const DB *db): 0 if a write may change this database: its side files are as `br` leaves them
// (S13.7, S21), its trees and its free pages are sound, and a copy can go into .br_history (where none can, `br` commits, says so, and
// leaves issues.jsonl as it is). Else NOT_MINE. Under the locks, behind store_ready.
FN(write_ready)
    stp x29, x30, [sp, #-(96 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR mapped cert / head
    // [sp, #80..87] = db_mode
    mov x19, x0                     // setup
    mov x20, x1                     // db

    ADDR x9, SYM(g_pending)         // one that is only in memory, where none was: there is no file to look at
    ldr x10, [x9, #PN_IMAGE]
    cbz x10, 1f
    ldr x10, [x9, #PN_HAD]
    cbz x10, 80f
1:  // 1. Check main DB: regular file, nlink == 1, O_RDWR openable, and is_of_one_format (main[18]==main[19] in {1,2})
    ldp x21, x22, [x19, #SU_DB]     // db_path.p, db_path.n
    mov x0, #AT_FDCWD
    mov x1, x21
    add x2, sp, #96
    bl SYM(sys_statat)
    tbnz x0, #63, 95f
    add x9, sp, #96
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
    ldrh w11, [x9, #STAT_LINKS_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
    ldr w11, [x9, #STAT_LINKS_OFF]  // u32 on arm64, and the low half of a u64 on x86-64
#endif
    and w12, w10, #0170000
    cmp w12, #0100000
    b.ne 95f
    cmp x11, #1
    b.ne 95f
    and w10, w10, #0777
    str x10, [sp, #80]              // save db_mode
    mov x0, x21
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 95f
    bl SYM(sys_close)

    // is_of_one_format: main[18] == main[19] && (main[18] == 1 || main[18] == 2)
    ldp x9, x10, [x20, #DB_MAIN]
    cmp x10, #20
    b.lo 95f
    ldrb w11, [x9, #18]
    ldrb w12, [x9, #19]
    cmp w11, w12
    b.ne 95f
    cmp w11, #1
    b.eq 1f
    cmp w11, #2
    b.ne 95f

1:  mov x0, x20
    bl SYM(rows_check)
    cbnz x0, 95f
    // 2. Check -wal, -shm, -journal, -fsqlite-ns-gate, -fsqlite-ns-use, .fsqlite-migration-state
    mov x0, x21
    mov x1, x22
    ADDR x2, w_suf_wal
    bl w_join_suffix
    mov x1, #0
    ldr x2, [sp, #80]
    bl w_check_sidecar_rw
    cbnz x0, 95f

    mov x0, x21
    mov x1, x22
    ADDR x2, w_suf_shm
    bl w_join_suffix
    mov x1, #0
    ldr x2, [sp, #80]
    bl w_check_sidecar_rw
    cbnz x0, 95f

    mov x0, x21
    mov x1, x22
    ADDR x2, w_suf_journal
    bl w_join_suffix
    mov x1, #1                      // require_empty
    ldr x2, [sp, #80]
    bl w_check_sidecar_rw
    cbnz x0, 95f

    mov x0, x21
    mov x1, x22
    ADDR x2, w_suf_ns_gate
    bl w_join_suffix
    mov x1, #6                      // nlink==1 + check_loose (not size<=40? ns-gate is 0 bytes anyway, <=40 ok)
    ldr x2, [sp, #80]
    bl w_check_sidecar_rw
    cbnz x0, 95f

    mov x0, x21
    mov x1, x22
    ADDR x2, w_suf_ns_use
    bl w_join_suffix
    mov x1, #6                      // nlink==1, size<=40, check_loose
    ldr x2, [sp, #80]
    bl w_check_sidecar_rw
    cbnz x0, 95f

    mov x0, x21
    mov x1, x22
    ADDR x2, w_suf_mig
    bl w_join_suffix
    mov x23, x0
    mov x0, #AT_FDCWD
    mov x1, x23
    add x2, sp, #96
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 2f
    tbnz x0, #63, 95f
    add x9, sp, #96
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #0170000
    cmp w10, #0100000
    b.ne 95f

2:  // 3. Check -wal-cert: absent, or regular R/W file that is empty or ends with a valid v4 FSQLCERT record
    mov x0, x21
    mov x1, x22
    ADDR x2, w_suf_cert
    bl w_join_suffix
    mov x23, x0
    mov x0, #AT_FDCWD
    mov x1, x23
    add x2, sp, #96
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 3f
    tbnz x0, #63, 95f
    add x9, sp, #96
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #0170000
    cmp w10, #0100000
    b.ne 95f
    mov x0, x23
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 95f
    bl SYM(sys_close)
    mov x0, x23
    add x1, sp, #64
    bl SYM(file_map)
    tbnz x0, #63, 95f
    ldp x0, x1, [sp, #64]
    cbz x1, 3f                      // empty cert is valid
    bl w_cert_record_size
    cbz x0, 95f                     // corrupt/flipped cert -> NOT_MINE

3:  // 4. Check -wal-cert-head: absent, or regular readable file whose entire contents is 1 valid v4 FSQLCERT record
    mov x0, x21
    mov x1, x22
    ADDR x2, w_suf_chead
    bl w_join_suffix
    mov x23, x0
    mov x0, #AT_FDCWD
    mov x1, x23
    add x2, sp, #96
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 80f
    tbnz x0, #63, 95f
    add x9, sp, #96
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #0170000
    cmp w10, #0100000
    b.ne 95f
    mov x0, x23
    add x1, sp, #64
    bl SYM(file_map)
    tbnz x0, #63, 95f
    ldp x0, x1, [sp, #64]
    mov x24, x1
    cbz x24, 95f                    // empty cert-head fails record_size(text) == Some(len)
    bl w_cert_record_size
    cmp x0, x24
    b.ne 95f

80: mov x0, x19
    bl SYM(history_ready)
    cbnz x0, 95f
    mov x0, x20
    mov x1, #1
    bl SYM(trees_check)
    b 99f
95: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(96 + STAT_STRUCT)
    ret
END(write_ready)

// w_has_row_cb(x0 = const DB_ROW *row, x1 = void *ctx) -> 1 (stops tree_walk on first row)
.p2align 2
w_has_row_cb:
    mov x0, #1
    ret

// w_dirty_cb(x0 = const DB_ROW *row, x1 = {STR *ids, count, room}): one more id of dirty_issues, copied. 0 or NOT_MINE.
.p2align 2
w_dirty_cb:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..71] = DB_VAL
    mov x19, x1
    mov x1, #0
    add x2, sp, #48
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(48 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x20, x21, [x19, #8]         // count, room
    cmp x20, x21
    b.lo 2f
    lsl x21, x21, #1
    mov x9, #32
    cmp x21, x9
    csel x21, x21, x9, hs
    lsl x0, x21, #4
    bl SYM(arena_alloc)
    ldr x9, [x19]
    mov x10, x20
    mov x11, x0
1:  cbz x10, 15f
    ldp x12, x13, [x9], #16
    stp x12, x13, [x11], #16
    sub x10, x10, #1
    b 1b
15: str x0, [x19]
    str x21, [x19, #16]
2:  ldr x0, [sp, #(48 + DV_LEN)]
    bl SYM(arena_alloc)
    ldp x9, x10, [sp, #(48 + DV_PTR)]
    ldr x11, [x19]
    add x11, x11, x20, lsl #4
    stp x0, x10, [x11]
    add x20, x20, #1
    str x20, [x19, #8]
3:  cbz x10, 4f
    ldrb w12, [x9], #1
    strb w12, [x0], #1
    sub x10, x10, #1
    b 3b
4:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// write_dirty(SETUP *, const ISSUE *const *changed, uint64_t count, ISSUES *out) as api.h says. br exports each issue that has a row in
// dirty_issues, and not only its own. One that has a row there and none in `issues` was deleted for good: that isn't here yet.
FN(write_dirty)
    stp x29, x30, [sp, #-256]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119] = the ids: pointer, count, room; [sp, #128] = STR file; [sp, #144] = its hash; [sp, #176] = that in hex
    mov x19, x0                     // setup
    mov x20, x1                     // changed
    mov x21, x2                     // count
    mov x22, x3                     // out
    stp x20, x21, [x22]
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    ldr x0, [x19, #SU_OPENED]       // as it was before this change
    cbz x0, 98f
    ldr w1, [x0, #DB_ROOT_DIRTY]
    cbz w1, 98f
    ADDR x2, w_dirty_cb
    add x3, sp, #96
    bl SYM(tree_walk)
    cbnz x0, 98f
    ldp x23, x24, [sp, #96]
    cbz x24, 97f                    // as it is nearly always
    ldr w9, [x19, #SU_HAS_JSONL]    // where the file isn't the one that the database knows, br leaves it alone and warns: not here yet
    cbz w9, 98f
    ldr x0, [x19, #SU_JSONL]
    add x1, sp, #128
    bl SYM(file_map)
    cbnz x0, 98f
    ldp x0, x1, [sp, #128]
    add x2, sp, #144
    bl SYM(jsonl_content_hash)
    add x0, sp, #144
    add x1, sp, #176
    bl SYM(hex32)
    ldr x0, [x19, #SU_OPENED]
    ldr w1, [x0, #DB_ROOT_METADATA]
    ADDR x2, w_meta_hash_match_cb
    add x3, sp, #176
    bl SYM(tree_walk)
    cmp x0, #1
    b.ne 98f
    add x0, x21, x24
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    mov x25, x0                     // the longer list
    mov x9, #0
1:  cmp x9, x21
    b.hs 2f
    ldr x10, [x20, x9, lsl #3]
    str x10, [x25, x9, lsl #3]
    add x9, x9, #1
    b 1b
2:  mov x26, x21                    // how many are in it
3:  cbz x24, 7f
    mov x27, #0                     // is it one of `changed`?
4:  cmp x27, x21
    b.hs 5f
    ldr x9, [x20, x27, lsl #3]
    ldp x0, x9, [x9, #I_ID]
    ldp x1, x2, [x23]
    add x27, x27, #1
    cmp x9, x2
    b.ne 4b
    bl SYM(k_equal)
    cbz x0, 4b
    b 6f
5:  mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x28, x0
    mov x3, x0
    mov x0, x19
    ldp x1, x2, [x23]
    bl SYM(issue_one)
    cbnz x0, 98f
    ldr w9, [x28, #I_BITS]
    tbnz w9, #2, 98f                // a wisp: it isn't in the file
    str x28, [x25, x26, lsl #3]
    add x26, x26, #1
6:  add x23, x23, #16
    sub x24, x24, #1
    b 3b
7:  stp x25, x26, [x22]
97: mov x0, #0
    b 99f
98: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #256
    ret
END(write_dirty)

// w_meta_nflush_cb(x0 = const DB_ROW *row, x1 = uint64_t *is_dirty) -> 0 (or 1 if needs_flush == "true")
.p2align 2
w_meta_nflush_cb:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // row
    mov x20, x1                     // is_dirty ptr
    mov x1, #0                      // col 0 = key
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x9, [sp, #(32 + DV_PTR)]
    cmp x9, #11
    b.ne 8f
    ADDR x1, w_lit_nflush
    mov x2, #11
    bl SYM(k_equal)
    cbz x0, 8f
    mov x0, x19
    mov x1, #1                      // col 1 = value
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x9, [sp, #(32 + DV_PTR)]
    cmp x9, #4
    b.ne 8f
    ADDR x1, w_lit_true
    mov x2, #4
    bl SYM(k_equal)
    cbz x0, 8f
    mov x9, #1
    str x9, [x20]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// w_meta_merge_cb(x0 = const DB_ROW *row, x1 = uint64_t *has_pending) -> 0 (or 1 to stop)
.p2align 2
w_meta_merge_cb:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55] = DB_VAL (24 bytes)
    mov x19, x1                     // has_pending ptr
    mov x1, #0                      // column 0 = key
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x20, x9, [sp, #(32 + DV_PTR)]
    cmp x9, #21
    b.ne 8f
    mov x0, x20
    ADDR x1, w_sync_pend1
    mov x2, #21
    bl SYM(k_equal)
    cbnz x0, 7f
    mov x0, x20
    ADDR x1, w_sync_pend2
    mov x2, #21
    bl SYM(k_equal)
    cbz x0, 8f
7:  mov x9, #1
    str x9, [x19]
    mov x0, #1                      // stop tree_walk
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// w_has_one_link(x0 = struct stat *): 1 or 0
.p2align 2
w_has_one_link:
#ifdef OS_MAC
    ldrh w9, [x0, #STAT_LINKS_OFF]
#else
    ldr w9, [x0, #STAT_LINKS_OFF]   // u32 on arm64, and the low half of a u64 on x86-64
#endif
    cmp w9, #1
    cset x0, eq
    ret

// w_check_nodb_db(x0 = SETUP *setup) -> 0 if --no-db may proceed beside SU_DB, else NOT_MINE.
// Even with --no-db, br requires an existing beads.db to be writable (O_RDWR, S12.11/write.rt).
// If SU_DB does not start with "SQLite format 3\0", br ignores its contents.
// If it is a SQLite DB, verify db_open succeeds, no sync_merge_pending_v1/v2 exists in metadata,
// and no existing beads.db-* / .br-db-openers-* sidecar is a symlink, dir, or unwritable.
.p2align 2
w_check_nodb_db:
    stp x29, x30, [sp, #-(96 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = 16-byte header buf
    // [sp, #80..87] = read_n / has_pending
    // [sp, #96..]   = STAT_STRUCT
    mov x19, x0                     // setup
    ldr x0, [x19, #SU_DB]
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 95f               // read-only / symlink / error -> NOT_MINE
    mov x20, x0                     // fd
    add x1, sp, #64
    mov x2, #16
    bl SYM(sys_read)
    str x0, [sp, #80]
    mov x0, x20
    add x1, sp, #96
    bl SYM(sys_fstat)
    mov x21, x0
    mov x0, x20
    bl SYM(sys_close)
    cbnz x21, 95f
    ldr x9, [sp, #80]
    tbnz x9, #63, 95f
    cmp x9, #16
    b.lo 80f                        // < 16 bytes -> not a SQLite DB, br ignores it
    add x0, sp, #64
    ADDR x1, w_sqlite_magic
    mov x2, #16
    bl SYM(k_equal)
    cbz x0, 80f                     // not SQLite magic -> br ignores it

    add x0, sp, #96                 // a database with a second name: `br` refuses it
    bl w_has_one_link
    cbz x0, 95f

    // Scan .beads/ directory for any beads.db-* or .br-db-openers-* entries: each must be a plain R/W file with one name
    ldr x0, [x19, #SU_DIR]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_DIRECTORY)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 95f
    mov x20, x0                     // dir_fd
    mov x0, #4096
    bl SYM(arena_alloc)
    mov x21, x0                     // dirent buf
10: mov x0, x20
    mov x1, x21
    mov x2, #4096
    bl SYM(sys_entries)
    tbnz x0, #63, 94f
    cbz x0, 20f
    mov x22, x21
    add x23, x21, x0
11: cmp x22, x23
    b.hs 10b
    add x24, x22, #DE_NAME
    mov x0, x24
    bl w_c_len
    mov x1, x0
    mov x0, x24
    ADDR x2, w_pfx_db_dash
    mov x3, #9
    bl w_starts_bytes
    cbnz x0, 12f
    mov x0, x24
    bl w_c_len
    mov x1, x0
    mov x0, x24
    ADDR x2, w_pfx_openers
    mov x3, #15
    bl w_starts_bytes
    cbz x0, 15f
12: // Check lstat on this sidecar/opener entry in dir_fd: must be regular file with owner R/W (0600)
    mov x0, x20
    mov x1, x24
    add x2, sp, #96
    bl SYM(sys_statat)
    tbnz x0, #63, 94f
    add x9, sp, #96
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w11, w10, #0170000
    cmp w11, #0100000               // S_IFREG (rejects symlinks, dirs, FIFOs)
    b.ne 94f
    and w11, w10, #0600
    cmp w11, #0600
    b.ne 94f
    add x0, sp, #96
    bl w_has_one_link
    cbz x0, 94f
15: ldrh w9, [x22, #DE_LENGTH]
    cbz w9, 94f
    add x22, x22, x9
    b 11b
20: mov x0, x20
    bl SYM(sys_close)

    // It IS a SQLite DB: open and check metadata for sync_merge_pending_v1/v2
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    ldr x0, [x19, #SU_DB]
    mov x1, x20
    bl SYM(db_open)
    cbnz x0, 95f
    mov x0, x20                     // `br` opens this one, too
    ldr w1, [x20, #DB_ROOT_SEQUENCE]
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, 95f
    str xzr, [sp, #80]
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_METADATA]
    ADDR x2, w_meta_merge_cb
    add x3, sp, #80
    bl SYM(tree_walk)
    tbnz x0, #63, 95f
    ldr x9, [sp, #80]
    cbnz x9, 95f
80: mov x0, #0
    b 99f
94: mov x0, x20
    bl SYM(sys_close)
95: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(96 + STAT_STRUCT)
    ret

// w_filter_deps(x0 = const SET *set, x1 = ISSUE *iss):
// S12.8.1: keeps only deps whose target is in `set` (non-wisp issue, including tombstones) or starts with "external:".
.p2align 2
w_filter_deps:
    ldr w9, [x1, #I_NDEPS]
    cbz w9, 99f
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0                     // set
    mov x20, x1                     // iss
    ldr x21, [x20, #I_DEPS]
    ldr w22, [x20, #I_NDEPS]
    mov x23, #0                     // i
    mov x24, #0                     // kept count
    mov x25, #0                     // dst array (lazy alloc on first drop)
1:  cmp x23, x22
    b.hs 8f
    add x9, x21, x23, lsl #7        // &deps[i]
    ldp x1, x2, [x9, #D_TARGET]
    mov x0, x19
    bl SYM(set_find)
    tbz x0, #63, 3f                 // found in set -> keep
    // Check "external:" exact prefix
    add x9, x21, x23, lsl #7
    ldp x0, x1, [x9, #D_TARGET]
    ADDR x2, w_lit_ext
    mov x3, #9
    bl w_starts_bytes
    cbnz x0, 3f
    // Dropping dep[i]: if dst not allocated yet, allocate and copy [0..kept)
    cbnz x25, 5f
    lsl x0, x22, #7
    bl SYM(arena_alloc)
    mov x25, x0
    mov x9, #0
2:  cmp x9, x24
    b.hs 5f
    add x10, x21, x9, lsl #7
    add x11, x25, x9, lsl #7
    ldp q0, q1, [x10]
    ldp q2, q3, [x10, #32]
    stp q0, q1, [x11]
    stp q2, q3, [x11, #32]
    ldp q0, q1, [x10, #64]
    ldp q2, q3, [x10, #96]
    stp q0, q1, [x11, #64]
    stp q2, q3, [x11, #96]
    add x9, x9, #1
    b 2b
3:  cbz x25, 4f
    add x10, x21, x23, lsl #7
    add x11, x25, x24, lsl #7
    ldp q0, q1, [x10]
    ldp q2, q3, [x10, #32]
    stp q0, q1, [x11]
    stp q2, q3, [x11, #32]
    ldp q0, q1, [x10, #64]
    ldp q2, q3, [x10, #96]
    stp q0, q1, [x11, #64]
    stp q2, q3, [x11, #96]
4:  add x24, x24, #1
5:  add x23, x23, #1
    b 1b
8:  cbz x25, 9f
    str x25, [x20, #I_DEPS]
    str w24, [x20, #I_NDEPS]
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
99: ret

// w_emit_io_err(x0 = int64_t rc) -> x0 = exit status (never NOT_MINE in step 4).
.p2align 2
w_emit_io_err:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    tbz x0, #63, 8f                 // already a positive br status
    add x1, sp, #16
    bl SYM(error_os)
    cbnz x0, 7f
    ldp x0, x1, [sp, #16]
    bl SYM(error_io)
    cmn x0, #1
    b.ne 8f
7:  mov x0, #1                      // IO_ERROR exit status fallback
8:  ldp x29, x30, [sp], #32
    ret

// w_put(x0 = to, x1 = from, x2 = n) -> x0 = to + n
w_put:
    cbz x2, 2f
1:  ldrb w9, [x1], #1
    strb w9, [x0], #1
    subs x2, x2, #1
    b.ne 1b
2:  ret

// int64_t history_failed(SETUP *setup, int64_t rc): `br`'s error for a history_keep that said `rc` with --no-db. -> the exit status
FN(history_failed)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR of .beads, as `br` says it: absolute
    mov x20, x0
    mov x19, x1
    ldr x0, [x0, #SU_DIR]
    add x1, sp, #48
    bl SYM(file_canon_dir)
    cbnz x0, 2f
    mov x0, x20
    bl SYM(history_ready)
    ADDR x21, w_hist_link
    mov x22, #w_hist_link_len
    cmp x0, #1
    b.eq 1f
    ADDR x21, w_hist_dir
    mov x22, #w_hist_dir_len
    cmp x0, #2
    b.eq 1f
2:  mov x0, x19
    bl w_emit_io_err
    b 9f
1:  ldr x0, [sp, #56]
    add x0, x0, #(w_hist_pre_len + w_hist_link_len + w_hist_dir_len)
    bl SYM(arena_alloc)
    mov x20, x0
    ADDR x1, w_hist_pre
    mov x2, #w_hist_pre_len
    bl w_put
    ldp x1, x2, [sp, #48]
    bl w_put
    mov x1, x21
    mov x2, x22
    bl w_put
    sub x1, x0, x20
    mov x0, x20
    bl SYM(error_config)
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(history_failed)

// uint64_t import_locks(const SETUP *): HOLD_* of an import before a command: that of issues.jsonl itself only where there is no database
// that this version of `br` can use as it is
FN(import_locks)
    sub sp, sp, #(16 + DB_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    ldr x0, [x0, #SU_DB]
    add x1, sp, #16
    mov x2, #0
    bl SYM(db_open_image)
    mov x9, #HOLD_ALL_WRITE
    mov x10, #(HOLD_TWO | HOLD_OPENERS_EX)
    cmp x0, #0
    csel x0, x10, x9, eq
    ldp x29, x30, [sp]
    add sp, sp, #(16 + DB_SIZE)
    ret
END(import_locks)

// int64_t pending_settle(void): writes the database that an import before the command made, if the command itself didn't write it. main.S calls
// this behind the last thing that can end with 97, and before the answer goes out. 0 or NOT_MINE.
FN(pending_settle)
    sub sp, sp, #(32 + H_SIZE + DB_SIZE + PG_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x20, SYM(g_pending)
    ldr x9, [x20, #PN_IMAGE]
    cbz x9, 8f
    ldr x19, [x20, #PN_SETUP]
    mov x0, x19
    bl SYM(import_locks)
    mov x1, x0
    mov x0, x19
    add x2, sp, #32
    bl SYM(hold_take)
    cbnz x0, 9f
    ldr x0, [x19, #SU_DB]
    add x1, sp, #(32 + H_SIZE)
    bl SYM(db_open)
    ldr x9, [x20, #PN_IMAGE]
    cbz x9, 7f                      // somebody else has made it meanwhile
    cbnz x0, 6f
    add x0, sp, #(32 + H_SIZE)
    add x1, sp, #(32 + H_SIZE + DB_SIZE)
    bl SYM(pager_open)
    cbnz x0, 6f
    add x0, sp, #(32 + H_SIZE + DB_SIZE)
    mov x1, x19
    add x2, sp, #32
    bl SYM(pager_commit)
    cbz x0, 7f
6:  add x0, sp, #32
    bl SYM(hold_drop)
    b 9f
7:  add x0, sp, #32
    bl SYM(hold_drop)
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + H_SIZE + DB_SIZE + PG_SIZE)
    ret
END(pending_settle)

// int64_t write_makes_db(SETUP *setup): in a tracker with issues.jsonl and no database `br` makes the database of the file at its start,
// before it looks at anything of the command, and leaves it also where the command then fails. Here it is pending until the command has its
// answer. 0 if there is one now (or was), NOT_MINE if this can't be done as `br` does it. Without --no-db, before the write's own locks.
FN(write_makes_db)
    stp x29, x30, [sp, #-(48 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 0f
    mov x0, x19                     // or takes over a file that has changed since. What else is wrong with it the command will find
    bl SYM(rows_open)
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, 9f
    b 8f
0:  ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 9f
    ldr x9, [x19, #SU_BAD_PREFIX]
    cbnz x9, 9f
    bl SYM(setup_prefix_unusable)
    cbnz x0, 9f
    ADDR x20, w_beside              // what a database that is gone left behind: `br` mends or fails, by what it is
1:  ldr x2, [x20], #8
    cbz x2, 2f
    ldp x0, x1, [x19, #SU_DB]
    bl w_join_suffix
    mov x1, x0
    mov x0, #AT_FDCWD
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 1b
    b 9f
2:  bl SYM(setup_only_reads)        // no copy of the file is made then
    cbnz x0, 21f
    mov x0, x19                     // without a place for the copy `br` leaves issues.jsonl as it is
    bl SYM(history_ready)
    cbnz x0, 9f
21: mov x0, x19
    mov x1, #0
    mov x2, #IMPF_IS_AUTO
    mov x3, #IMPO_DEFAULT
    mov x4, #0
    mov x5, #0
    bl SYM(import_jsonl_to_db)
    cbnz x0, 9f
    str xzr, [x19, #SU_CACHE]       // what was read of the file
    str xzr, [x19, #SU_OPENED]
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + STAT_STRUCT)
    ret
END(write_makes_db)

// ============================================================================
// Shared DB auto-flush / export path (used by both write_one and write_run)
// ============================================================================

// w_map_jsonl(x0 = SETUP *setup, x1 = STR *old_out, x2 = uint64_t *has_out) -> 0 or NOT_MINE.
// Under locks, checks whether issues.jsonl currently exists as a regular file and maps it if so.
.p2align 2
w_map_jsonl:
    stp x29, x30, [sp, #-(48 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // setup
    mov x20, x1                     // old_out
    mov x21, x2                     // has_out
    stp xzr, xzr, [x20]
    str xzr, [x21]

    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_JSONL]
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 8f                         // absent -> has_out = 0, old = {0,0}
    tbnz x0, #63, 9f
    add x9, sp, #48
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #0170000
    cmp w10, #0100000               // must be S_IFREG
    b.ne 9f
    ldr x0, [x19, #SU_JSONL]
    mov x1, x20
    bl SYM(file_map)
    tbnz x0, #63, 9f
    mov x9, #1
    str x9, [x21]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + STAT_STRUCT)
    ret

// w_meta_scan_cb(x0 = const DB_ROW *row, x1 = WMETA *wm) -> 0 or NOT_MINE.
.p2align 2
w_meta_scan_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..95] = DB_VAL[2] (48B)
    mov x19, x1                     // wm
    add x1, sp, #48
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(48 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x20, x21, [sp, #(48 + 0 * DV_SIZE + DV_PTR)]  // key.p, key.n

    // Refuse sync_merge_pending_v1 / v2
    cmp x21, #21
    b.ne 1f
    mov x0, x20
    ADDR x1, w_sync_pend1
    mov x2, #21
    bl SYM(k_equal)
    cbnz x0, 9f
    mov x0, x20
    ADDR x1, w_sync_pend2
    mov x2, #21
    bl SYM(k_equal)
    cbnz x0, 9f

1:  // needs_flush (len 11, bit 0)
    cmp x21, #11
    b.ne 2f
    mov x0, x20
    ADDR x1, w_lit_nflush
    mov x2, #11
    bl SYM(k_equal)
    cbz x0, 8f
    ldr x9, [x19, #WM_SEEN]
    tbnz x9, #0, 9f
    orr x9, x9, #1
    str x9, [x19, #WM_SEEN]
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x9, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    cmp x9, #4
    b.ne 8f
    ADDR x1, w_lit_true
    mov x2, #4
    bl SYM(k_equal)
    str x0, [x19, #WM_NFLUSH]
    b 8f

2:  // jsonl_unimported_source (len 23, bit 1)
    cmp x21, #23
    b.ne 3f
    mov x0, x20
    ADDR x1, w_mk_unimp
    mov x2, #23
    bl SYM(k_equal)
    cbz x0, 8f
    ldr x9, [x19, #WM_SEEN]
    tbnz x9, #1, 9f
    orr x9, x9, #2
    str x9, [x19, #WM_SEEN]
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x9, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    cmp x9, #4
    b.ne 8f
    ADDR x1, w_lit_true
    mov x2, #4
    bl SYM(k_equal)
    str x0, [x19, #WM_UNIMP]
    b 8f

3:  // jsonl_row_receipt_version (len 25, bit 2) & purged_ids_pending_export (len 25, bit 5)
    cmp x21, #25
    b.ne 4f
    mov x0, x20
    ADDR x1, w_mk_rver
    mov x2, #w_mk_rver_len
    bl SYM(k_equal)
    cbz x0, 35f
    ldr x9, [x19, #WM_SEEN]
    tbnz x9, #2, 9f
    orr x9, x9, #4
    str x9, [x19, #WM_SEEN]
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x9, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    cmp x9, #1
    b.ne 8f
    ldrb w10, [x0]
    cmp w10, #'1'
    cset x10, eq
    str x10, [x19, #WM_RVER_ONE]
    b 8f
35: mov x0, x20
    ADDR x1, w_mk_purged
    mov x2, #w_mk_purged_len
    bl SYM(k_equal)
    cbz x0, 8f
    ldr x9, [x19, #WM_SEEN]
    tbnz x9, #5, 9f
    orr x9, x9, #32
    str x9, [x19, #WM_SEEN]
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x9, x10, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x19, #WM_PURGED]
    b 8f

4:  // jsonl_content_hash (len 18, bit 3) & import_omitted_ids (len 18, bit 4)
    cmp x21, #18
    b.ne 8f
    mov x0, x20
    ADDR x1, w_lit_jchash
    mov x2, #18
    bl SYM(k_equal)
    cbz x0, 45f
    ldr x9, [x19, #WM_SEEN]
    tbnz x9, #3, 9f
    orr x9, x9, #8
    str x9, [x19, #WM_SEEN]
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x9, x10, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x19, #WM_HASH]
    b 8f
45: mov x0, x20
    ADDR x1, w_mk_omitted
    mov x2, #w_mk_omitted_len
    bl SYM(k_equal)
    cbz x0, 8f
    ldr x9, [x19, #WM_SEEN]
    tbnz x9, #4, 9f
    orr x9, x9, #16
    str x9, [x19, #WM_SEEN]
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x9, x10, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x19, #WM_OMITTED]

8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// w_parse_str_array(x0 = const STR *json, x1 = uint64_t strict_unique, x2 = STR **out, x3 = uint64_t *cnt_out)
// -> 0 or NOT_MINE. Parses JSON array of strings via jsonv_parse.
.p2align 2
w_parse_str_array:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..103]  = JSONV (24B)
    // [sp, #112..143] = JSONV_ERR (32B)
    mov x19, x1                     // strict_unique
    mov x20, x2                     // out
    mov x21, x3                     // cnt_out
    str xzr, [x20]
    str xzr, [x21]
    ldp x0, x1, [x0]
    cbz x0, 9f
    add x2, sp, #80
    add x3, sp, #112
    bl SYM(jsonv_parse)
    cbnz x0, 9f
    ldr x9, [sp, #80]
    cmp x9, #W_JV_ARRAY
    b.ne 9f
    ldp x22, x23, [sp, #88]         // elems (JSONV *), count
    cbz x23, 8f
    lsl x0, x23, #4
    bl SYM(arena_alloc)
    mov x24, x0                     // STR *arr
    mov x25, #0                     // i
1:  cmp x25, x23
    b.hs 7f
    mov x9, #W_JV_SIZE
    madd x10, x25, x9, x22
    ldr x11, [x10]
    cmp x11, #W_JV_STR
    b.ne 9f
    ldp x0, x1, [x10, #8]           // s.p, s.n
    add x11, x24, x25, lsl #4
    stp x0, x1, [x11]
    cbz x19, 4f
    bl SYM(write_is_blank)
    cbnz x0, 9f
    // Check duplicate in arr[0..i-1]
    mov x26, #0
2:  cmp x26, x25
    b.hs 4f
    add x9, x24, x26, lsl #4
    add x10, x24, x25, lsl #4
    ldp x0, x11, [x9]
    ldp x1, x12, [x10]
    cmp x11, x12
    b.ne 3f
    mov x2, x11
    bl SYM(k_equal)
    cbnz x0, 9f
3:  add x26, x26, #1
    b 2b
4:  add x25, x25, #1
    b 1b
7:  str x24, [x20]
    str x23, [x21]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// w_first_rowid_cb(x0 = const DB_ROW *row, x1 = { int64_t rowid; uint64_t cnt; } *ctx) -> 0 or NOT_MINE.
.p2align 2
w_first_rowid_cb:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..79] = DB_VAL[2] (48B), [sp, #80] = ncols
    mov x19, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    add x3, sp, #80
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #80]
    cmp x9, #2
    b.ne 9f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x10, [sp, #(32 + 1 * DV_SIZE + DV_INT)]
    ldr x11, [x19, #8]
    cbnz x11, 1f
    str x10, [x19, #0]
1:  add x11, x11, #1
    str x11, [x19, #8]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// w_find_nonwisp_db(x0 = const DB *view, x1 = const STR *id) -> 1 if non-wisp issue in DB, 0 if not, NOT_MINE err.
.p2align 2
w_find_nonwisp_db:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = { rowid, cnt }
    // [sp, #48..71] = DB_ROW (24B)
    // [sp, #72..95] = DB_VAL (24B)
    mov x19, x0                     // view
    mov x20, x1                     // id
    ldp x0, x1, [x20]
    ADDR x2, w_lit_wisp
    mov x3, #6
    bl SYM(k_has)
    cbnz x0, 7f                     // wisp id -> 0

    stp xzr, xzr, [sp, #32]
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_ISSUES_ID]
    ldp x2, x3, [x20]
    ADDR x4, w_first_rowid_cb
    add x5, sp, #32
    bl SYM(index_seek)
    cbnz x0, 9f
    ldr x9, [sp, #40]
    cbz x9, 7f
    cmp x9, #1
    b.ne 9f

    mov x0, x19
    ldr w1, [x19, #DB_ROOT_ISSUES]
    ldr x2, [sp, #32]
    add x3, sp, #48
    bl SYM(tree_seek)
    cbnz x0, 9f
    add x0, sp, #48
    mov x1, #33                     // ephemeral
    add x2, sp, #72
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(72 + DV_TYPE)]
    cbz x9, 8f                      // NULL -> non-ephemeral -> 1
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x9, [sp, #(72 + DV_INT)]
    cbnz x9, 7f                     // ephemeral != 0 -> 0
8:  mov x0, #1
    b 10f
7:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// w_eh_root_cb(x0 = const DB_ROW *row, x1 = uint32_t *root_out) -> 1 when sqlite_autoindex_export_hashes_1 found.
.p2align 2
w_eh_root_cb:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..151] = DB_VAL[5] (120B), [sp, #160] = ncols
    mov x19, x1
    add x1, sp, #32
    mov x9, #0
0:  str xzr, [x1, x9]
    add x9, x9, #8
    cmp x9, #120
    b.lo 0b
    mov x2, #5
    add x3, sp, #160
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x9, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    cmp x9, #5
    b.ne 8f
    ADDR x1, w_lit_index
    mov x2, #5
    bl SYM(k_equal)
    cbz x0, 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x9, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    cmp x9, #32
    b.ne 8f
    ADDR x1, w_lit_eh_idx
    mov x2, #32
    bl SYM(k_equal)
    cbz x0, 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x19]
    mov x0, #1
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// w_check_omitted(x0 = const DB *view, x1 = const STR *omitted_json) -> 0 ok, NOT_MINE refuse.
// Matches beads_rust ensure_full_export_preserves_imported_omissions (src/sync/mod.rs:12161).
.p2align 2
w_check_omitted:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #56] = STR *ids, [sp, #64] = cnt, [sp, #72] = u32 eh_root
    mov x19, x0                     // view
    ldr x9, [x1]
    cbz x9, 8f                      // metadata key absent -> ok

    mov x0, x1
    mov x1, #1                      // strict_unique = 1
    add x2, sp, #56
    add x3, sp, #64
    bl w_parse_str_array
    cbnz x0, 9f
    ldp x20, x21, [sp, #56]         // ids, cnt
    cbz x21, 8f

    // Locate sqlite_autoindex_export_hashes_1 rootpage
    str wzr, [sp, #72]
    mov x0, x19
    mov w1, #1
    ADDR x2, w_eh_root_cb
    add x3, sp, #72
    bl SYM(tree_walk)
    tbnz x0, #63, 9f
    ldr w22, [sp, #72]
    cbz w22, 9f

    mov x23, #0
1:  cmp x23, x21
    b.hs 8f
    mov x0, x19
    add x1, x20, x23, lsl #4
    bl w_find_nonwisp_db
    tbnz x0, #63, 9f
    cbz x0, 2f                      // not a non-wisp DB issue -> ok
    // Allowed if dirty_issues contains id OR export_hashes contains id
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_DIRTY_AUTO]
    add x9, x20, x23, lsl #4
    ldp x2, x3, [x9]
    ADDR x4, w_has_row_cb
    mov x5, #0
    bl SYM(index_seek)
    tbnz x0, #63, 9f
    cbnz x0, 2f                     // dirty -> ok
    mov x0, x19
    mov w1, w22
    add x9, x20, x23, lsl #4
    ldp x2, x3, [x9]
    ADDR x4, w_has_row_cb
    mov x5, #0
    bl SYM(index_seek)
    tbnz x0, #63, 9f
    cbz x0, 9f                      // omitted & !dirty & !exported -> REFUSE!
2:  add x23, x23, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// w_issues_has_id(x0 = const ISSUES *all, x1 = const STR *id) -> 1 found, 0 not.
.p2align 2
w_issues_has_id:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x19, x22, [x0]              // ptrs, hi
    mov x20, x1                     // id
    mov x21, #0                     // lo
1:  cmp x21, x22
    b.hs 8f
    add x23, x21, x22
    lsr x23, x23, #1
    ldr x0, [x19, x23, lsl #3]
    mov x1, x20
    bl SYM(k_compare)
    cbz x0, 7f
    tbz x0, #63, 2f
    add x21, x23, #1
    b 1b
2:  mov x22, x23
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// w_str_in_list(x0 = const STR *list, x1 = uint64_t cnt, x2 = const STR *target) -> 1 found, 0 not.
.p2align 2
w_str_in_list:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
1:  cmp x22, x20
    b.hs 8f
    add x9, x19, x22, lsl #4
    ldp x0, x10, [x9]
    ldp x1, x11, [x21]
    cmp x10, x11
    b.ne 2f
    mov x2, x10
    bl SYM(k_equal)
    cbnz x0, 7f
2:  add x22, x22, #1
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// w_db_export(x0 = WEX *wx) -> 0 or NOT_MINE.
// Shared DB auto-flush driver for write_one and write_run:
// handles --no-auto-flush, no-op check (pending_export_state), incremental export (export_file_db + change_done),
// and full export (automatic_full_export_previous_hash checks + safety checks + change_all + export_all + change_done_all).
.p2align 2
w_db_export:
    sub sp, sp, #384
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..175]  = WMETA wm (80B)
    // [sp, #176..191] = ISSUES list / all (16B)
    // [sp, #192..223] = uint8_t obs_hash[32]
    // [sp, #224..287] = uint8_t obs_hex[64]
    // [sp, #288..303] = { STR *old_ids, u64 old_cnt }
    // [sp, #304..319] = { STR *purged_ids, u64 purged_cnt }
    // [sp, #320]      = uint64_t days
    // [sp, #328]      = DB *view
    mov x19, x0                     // wx
    str xzr, [x19, #WX_OUT]
    stp xzr, xzr, [x19, #WX_NEW]
    ldr x20, [x19, #WX_CHANGE]      // CHANGE *ch
    ldr x21, [x20, #CH_SETUP]       // SETUP *setup
    ldr x22, [x19, #WX_FLAGS]       // bit0=no_flush, bit1=has_jsonl

    // ---- 1. --no-auto-flush / WRF_NO_EXPORT ----
    tbz x22, #0, 10f
    ldr x9, [x19, #WX_NCHANGED]
    cbz x9, .wde_ok                 // nothing written, nothing exported
    mov x0, x20
    mov x1, #0
    bl SYM(change_done)
    cbnz x0, .wde_fail
    mov x9, #1
    str x9, [x19, #WX_OUT]          // did_db_write = 1
    b .wde_ok

10: // ---- 2. Build live pager view & scan metadata ----
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x23, x0                     // DB *view
    str x23, [sp, #328]
    ldr x0, [x20, #CH_DB]
    ldr x1, [x20, #CH_PAGER]
    mov x2, x23
    bl SYM(export_pager_view)

    add x9, sp, #96
    stp xzr, xzr, [x9]
    stp xzr, xzr, [x9, #16]
    stp xzr, xzr, [x9, #32]
    stp xzr, xzr, [x9, #48]
    stp xzr, xzr, [x9, #64]
    mov x0, x23
    ldr w1, [x23, #DB_ROOT_METADATA]
    ADDR x2, w_meta_scan_cb
    add x3, sp, #96
    bl SYM(tree_walk)
    cbnz x0, .wde_fail

    // ---- 3. pending_export_state(view, has_jsonl) ----
    mov x0, x23
    ldr w1, [x23, #DB_ROOT_DIRTY]
    ADDR x2, w_has_row_cb
    mov x3, #0
    bl SYM(tree_walk)
    tbnz x0, #63, .wde_fail
    mov x24, x0                     // has_dirty
    ldr x25, [sp, #(96 + WM_NFLUSH)]  // needs_flush
    orr x26, x24, x25
    tbnz x22, #1, 15f               // has_jsonl == 1 -> skip count_issues
    mov x0, x23
    ldr w1, [x23, #DB_ROOT_ISSUES]
    ADDR x2, w_has_row_cb
    mov x3, #0
    bl SYM(tree_walk)
    tbnz x0, #63, .wde_fail
    orr x26, x26, x0                // db_newer |= (!has_jsonl && count_issues > 0)

15: cbnz x26, 20f
    // !db_newer: nothing to export!
    ldr x9, [x19, #WX_NCHANGED]
    cbz x9, .wde_ok                 // pure no-op: wx->out = 0
    mov x0, x20
    mov x1, #0
    bl SYM(change_done)
    cbnz x0, .wde_fail
    mov x9, #1
    str x9, [x19, #WX_OUT]          // did_db_write = 1
    b .wde_ok

20: // ---- 4. Branch: INCREMENTAL (!needs_flush && has_jsonl) vs FULL (needs_flush || !has_jsonl) ----
    cbnz x25, .wde_full
    tbz x22, #1, .wde_full

    // ---- Path A: INCREMENTAL AUTO-FLUSH ----
    ldr x9, [sp, #(96 + WM_UNIMP)]
    cbnz x9, .wde_fail
    bl SYM(setup_no_auto_import)
    cbz x0, 22f
    // Under --no-auto-import, verify old JSONL matches stored jsonl_content_hash
    ldp x0, x1, [x19, #WX_OLD]
    add x2, sp, #192
    bl SYM(jsonl_content_hash)
    add x0, sp, #192
    add x1, sp, #224
    bl SYM(hex32)
    ldp x0, x9, [sp, #(96 + WM_HASH)]
    cmp x9, #64
    b.ne .wde_fail
    add x1, sp, #224
    mov x2, #64
    bl SYM(k_equal)
    cbz x0, .wde_fail

22: mov x0, x21                     // setup
    ldr x1, [x19, #WX_CHANGED]
    ldr x2, [x19, #WX_NCHANGED]
    add x3, sp, #176                // ISSUES list
    bl SYM(write_dirty)
    cbnz x0, .wde_fail
    add x0, x19, #WX_OLD
    ldp x1, x2, [sp, #176]
    mov x3, x23                     // view
    add x4, x19, #WX_NEW
    bl SYM(export_file_db)
    cbnz x0, .wde_fail
    // No line changed -> br leaves file and skips history_keep/last_export_time (refuse for now)
    ldp x9, x10, [x19, #WX_OLD]
    ldp x11, x12, [x19, #WX_NEW]
    cmp x9, x11
    b.ne 23f
    cmp x10, x12
    b.eq .wde_fail
23: ldp x0, x1, [x19, #WX_NEW]
    add x2, x19, #WX_HASH
    bl SYM(jsonl_content_hash)
    mov x0, x20                     // ch
    add x1, x19, #WX_HASH
    bl SYM(change_done)
    cbnz x0, .wde_fail
    mov x9, #3                      // did_db_write | did_export
    str x9, [x19, #WX_OUT]
    b .wde_ok

    // ---- Path B: FULL AUTO-FLUSH ----
.wde_full:
    // Refusal Check 3: if needs_flush, ensure_full_export_preserves_imported_omissions
    cbz x25, 30f
    mov x0, x23
    add x1, sp, #(96 + WM_OMITTED)
    bl w_check_omitted
    cbnz x0, .wde_fail

30: // Refusal Check 4: jsonl_unimported_source == "true"
    ldr x9, [sp, #(96 + WM_UNIMP)]
    cbnz x9, .wde_fail

    // Refusal Checks 2, 5, 6 (only when has_jsonl == 1)
    stp xzr, xzr, [sp, #288]        // old_ids, old_cnt
    stp xzr, xzr, [sp, #304]        // purged_ids, purged_cnt
    tbz x22, #1, 40f

    // Check 5a: receipt_version != "1" && non-blank stored jsonl_content_hash -> refuse
    ldp x26, x27, [sp, #(96 + WM_HASH)]
    mov x28, #0                     // hash_nonblank = 0
    cbz x26, 32f
    mov x0, x26
    mov x1, x27
    bl SYM(write_is_blank)
    cbnz x0, 32f
    mov x28, #1
    ldr x9, [sp, #(96 + WM_RVER_ONE)]
    cbz x9, .wde_fail               // incomplete source receipt -> AUTO_FLUSH_FAILED -> NOT_MINE

32: // Check 5b: observed content_sha256(old) == expected_previous_hash (stored or SHA256(""))
    ldp x0, x1, [x19, #WX_OLD]
    add x2, sp, #192
    bl SYM(jsonl_content_hash)
    add x0, sp, #192
    add x1, sp, #224
    bl SYM(hex32)
    cbnz x28, 33f
    ADDR x26, w_empty_sha
    mov x27, #64
33: cmp x27, #64
    b.ne .wde_fail
    mov x0, x26
    add x1, sp, #224
    mov x2, #64
    bl SYM(k_equal)
    cbz x0, .wde_fail               // JSONL changed on disk -> AUTO_FLUSH_FAILED -> NOT_MINE

    // Check 2 + Check 6 parse: validate UTF-8, no conflict markers, valid JSON, unique IDs
    add x0, x19, #WX_OLD
    add x1, sp, #288
    add x2, sp, #296
    bl SYM(export_old_ids)
    cbnz x0, .wde_fail

    // Parse purged_ids_pending_export if present
    ldr x9, [sp, #(96 + WM_PURGED)]
    cbz x9, 40f
    add x0, sp, #(96 + WM_PURGED)
    mov x1, #0                      // strict_unique = 0
    add x2, sp, #304
    add x3, sp, #312
    bl w_parse_str_array
    cbnz x0, .wde_fail

40: // Hydrate all exportable issues (walking issues.id index, skipping wisps & expired tombstones)
    str xzr, [sp, #320]
    add x0, sp, #320
    bl SYM(setup_retention_days)
    ldr x1, [sp, #320]
    cmp x0, #0
    csel x1, x1, xzr, ne            // days (0 if unset)
    mov x0, x20                     // ch
    add x2, sp, #176                // ISSUES all
    bl SYM(change_all)
    cbnz x0, .wde_fail

    // Check 6a & 6b (when has_jsonl == 1): every old JSONL ID must be in db_ids (non-wisp) or purged_ids
    ldp x26, x27, [sp, #288]        // old_ids, old_cnt
    mov x28, #0
41: cmp x28, x27
    b.hs 45f
    add x0, sp, #176                // all
    add x1, x26, x28, lsl #4        // &old_ids[i]
    bl w_issues_has_id
    cbnz x0, 42f                    // present in exported all -> ok
    ldp x0, x1, [sp, #304]          // purged_ids, purged_cnt
    add x2, x26, x28, lsl #4
    bl w_str_in_list
    cbnz x0, 42f                    // intentionally purged -> ok
    mov x0, x23                     // view
    add x1, x26, x28, lsl #4
    bl w_find_nonwisp_db
    cmp x0, #1
    b.ne .wde_fail                  // missing from DB (or wisp in JSONL) -> AUTO_FLUSH_FAILED -> NOT_MINE
42: add x28, x28, #1
    b 41b

45: // Serialize all exportable issues from live view
    mov x0, x23                     // view
    add x1, sp, #176                // all
    add x2, x19, #WX_NEW
    bl SYM(export_all)
    cbnz x0, .wde_fail

    // Hash new JSONL and finalize full export in DB
    ldp x0, x1, [x19, #WX_NEW]
    add x2, x19, #WX_HASH
    bl SYM(jsonl_content_hash)
    mov x0, x20                     // ch
    add x1, x19, #WX_HASH
    add x2, x19, #WX_NEW
    add x3, sp, #176                // all
    bl SYM(change_done_all)
    cbnz x0, .wde_fail

    mov x9, #3                      // did_db_write | did_export
    str x9, [x19, #WX_OUT]
.wde_ok:
    mov x0, #0
    b .wde_ret
.wde_fail:
    mov x0, #NOT_MINE
.wde_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #384
    ret

// int64_t write_one(SETUP *setup, ISSUE *issue, int64_t (*change)(ISSUE *, CHANGE *, void *), void *more)
// Executes the 5 steps in api.h around one change of one issue.
// Returns 0 on success, NOT_MINE if anything before step 4 isn't ported yet (nothing touched on disk),
// or br's error status if an error was emitted.
FN(write_one)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = is_no_db (0 or 1)
    // [sp, #104] = idx (in SET for --no-db)
    mov x19, x0                     // setup
    mov x20, x1                     // issue
    mov x21, x2                     // change callback
    mov x22, x3                     // more

    // ---- Step 1: pre-lock checks (nothing touched on disk) ----
    // Refuse if RUST_LOG is set and non-empty (fta-fyk.1.5) or -v/--verbose or --db or --jsonl or --no-auto-flush
    ADDR x0, w_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .wo_not_mine
1:  mov w0, #OPT_VERBOSE
    bl SYM(line_global)
    cbnz x0, .wo_not_mine
    mov w0, #OPT_DB
    bl SYM(line_global)
    cbnz x0, .wo_not_mine
    mov w0, #OPT_PORT_JSONL
    bl SYM(line_global)
    cbnz x0, .wo_not_mine

    ADDR x23, SYM(g_ctx)
    ldr x9, [x23, #CTX_FLAGS]
    ubfx x24, x9, #1, #1            // x24 = is_no_db (bit 1 = F_NO_DB)
    str x24, [sp, #96]

    // Must be either --no-db (with SU_HAS_JSONL) or DB mode (SU_HAS_JSONL may be 0 -> full export creates it)
    cbnz x24, 2f
    b 3f
2:  ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, .wo_not_mine
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 3f
    mov x0, x19
    bl w_check_nodb_db
    cbnz x0, .wo_not_mine

3:  ldr x9, [x19, #SU_BAD_PREFIX]
    cbnz x9, .wo_not_mine

    // Validate clock: 0 <= sec <= 253402300799 (year 9999), ns < 1000000000
    ldp x25, x26, [x23, #CTX_NOW_SEC]
    tbnz x25, #63, .wo_not_mine
    movz x9, #0x417f
    movk x9, #0xfff4, lsl #16
    movk x9, #0x003a, lsl #32       // 253402300799 = 0x3afff4417f
    cmp x25, x9
    b.hi .wo_not_mine
    movz x9, #0xca00
    movk x9, #0x3b9a, lsl #16       // 1000000000
    cmp x26, x9
    b.hs .wo_not_mine

    // Check target issue ID is non-empty
    ldp x27, x28, [x20, #I_ID]
    cbz x27, .wo_not_mine
    cbz x28, .wo_not_mine

    // Allocate work struct WW
    mov x0, #WW_SIZE
    bl SYM(arena_alloc)
    mov x23, x0                     // x23 = WW *
    cbnz x24, 35f                   // with --no-db the file is all there is, and `br` writes it whatever the setting says
    bl SYM(setup_no_auto_flush)
    str x0, [x23, #WW_NO_FLUSH]
35:

    // Store CH_NOW and resolve CH_ACTOR before taking any lock
    str x25, [x23, #(WW_CHANGE + CH_NOW)]
    str w26, [x23, #(WW_CHANGE + CH_NOW + 8)]
    str wzr, [x23, #(WW_CHANGE + CH_NOW + 12)]
    mov x0, x19
    mov x1, #0
    add x2, x23, #(WW_CHANGE + CH_ACTOR)
    bl SYM(write_actor)
    cbnz x0, .wo_not_mine

    // Copy target_id into arena so it cannot alias re-mapped memory
    mov x0, x28
    bl SYM(arena_alloc)
    mov x9, #0
4:  cmp x9, x28
    b.hs 5f
    ldrb w10, [x27, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 4b
5:  stp x0, x28, [x23, #WW_TARGET]
    cbnz x24, 55f
    mov x0, x19
    bl SYM(write_makes_db)
    cbnz x0, .wo_not_mine
55:
    // ---- Step 2: hold_take, then re-read under locks ----
    mov x0, x19
    mov x9, #HOLD_ALL_WRITE
    mov x10, #(HOLD_TWO | HOLD_OPENERS_EX)
    ldr x11, [x23, #WW_NO_FLUSH]    // the file's lock is for an export
    cmp x11, #0
    csel x9, x10, x9, ne
    mov x10, #HOLD_NO_DB
    cmp x24, #0
    csel x1, x10, x9, ne
    add x2, x23, #WW_HOLD
    bl SYM(hold_take)
    cbnz x0, .wo_ret                // 0=ok, NOT_MINE or br error status

    // Invalidate pre-lock caches and snapshot
    str xzr, [x19, #SU_CACHE]
    str xzr, [x19, #SU_OPENED]
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]

    // Map old issues.jsonl if currently present as a regular file under locks
    mov x0, x19
    add x1, x23, #WW_OLD
    add x2, x23, #WW_HAS_JSONL
    bl w_map_jsonl
    cbnz x0, .wo_drop_not_mine

10: str x19, [x23, #(WW_CHANGE + CH_SETUP)]
    cbz x24, .wo_reread_db

    // --no-db re-read: requires existing issues.jsonl
    ldr x9, [x23, #WW_HAS_JSONL]
    cbz x9, .wo_drop_not_mine
    add x0, x23, #WW_OLD
    add x1, x23, #WW_SET
    bl SYM(jsonl_read)
    cbnz x0, .wo_drop_not_mine
    ldp x0, x1, [x23, #WW_OLD]
    bl w_count_nonblank_lines
    ldr x9, [x23, #(WW_SET + S_COUNT)]
    cmp x0, x9
    b.ne .wo_drop_not_mine          // wisp present in --no-db -> refuse (S12.11)
    add x9, x23, #WW_SET
    str x9, [x19, #SU_CACHE]

    add x0, x23, #WW_SET
    ldp x1, x2, [x23, #WW_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, .wo_drop_not_mine
    str x0, [sp, #104]              // save idx

    // Copy set.issues[idx] -> *issue (ISSUE_SIZE = 640 bytes)
    ldr x9, [x23, #(WW_SET + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    madd x9, x0, x10, x9
    mov x10, #0
11: add x11, x9, x10
    ldp q0, q1, [x11]
    add x11, x20, x10
    stp q0, q1, [x11]
    add x10, x10, #32
    cmp x10, #ISSUE_SIZE
    b.lo 11b
    b .wo_step3

.wo_reread_db:
    // Database re-read: open DB, verify store_ready, load target issue, open pager
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x25, x0                     // DB *db
    ldr x0, [x19, #SU_DB]
    mov x1, x25
    bl SYM(db_open)
    cbnz x0, .wo_drop_not_mine
    mov x0, x25
    mov x1, x19
    bl SYM(store_ready)
    cbnz x0, .wo_drop_not_mine
    ldr x9, [x19, #SU_BAD_PREFIX]
    cbnz x9, .wo_drop_not_mine
    // Validate DB & sidecars for write (-wal-cert, -wal-cert-head, -journal, -fsqlite-ns-*, O_RDWR, format)
    mov x0, x19
    mov x1, x25
    bl SYM(write_ready)
    cbnz x0, .wo_drop_not_mine
16: str x25, [x19, #SU_OPENED]

    mov x0, x19
    ldp x1, x2, [x23, #WW_TARGET]
    mov x3, x20
    bl SYM(issue_one)
    cbnz x0, .wo_drop_not_mine

    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x26, x0                     // PAGER *pager
    mov x0, x25
    mov x1, x26
    bl SYM(pager_open)
    cbnz x0, .wo_drop_not_mine
    str x26, [x23, #(WW_CHANGE + CH_PAGER)]
    str x25, [x23, #(WW_CHANGE + CH_DB)]

    // ---- Step 3: work out new issue, new file, new pages in memory ----
.wo_step3:
    mov x0, x20                     // issue
    add x1, x23, #WW_CHANGE         // CHANGE *
    mov x2, x22                     // more
    blr x21                         // change(issue, &ch, more)
    cbnz x0, .wo_drop_rc

    ldr x24, [sp, #96]              // is_no_db
    cbz x24, .wo_export_db

    // --no-db export (S12.11): filter dangling deps (S12.8.1) and export all issues sorted by id
    add x0, x23, #WW_SET
    mov x1, x20
    bl w_filter_deps
    ldr x25, [x23, #(WW_SET + S_COUNT)]
    lsl x0, x25, #3
    bl SYM(arena_alloc)
    mov x26, x0                     // const ISSUE **ptrs
    ldr x27, [x23, #(WW_SET + S_ISSUES)]
    ldr x28, [sp, #104]             // target idx
    mov x24, #0                     // i
20: cmp x24, x25
    b.hs 22f
    cmp x24, x28
    b.ne 21f
    str x20, [x26, x24, lsl #3]
    b 215f
21: mov x9, #ISSUE_SIZE
    madd x1, x24, x9, x27
    str x1, [x26, x24, lsl #3]
    add x0, x23, #WW_SET
    bl w_filter_deps
215:
    add x24, x24, #1
    b 20b
22: add x0, x23, #WW_EMPTY          // {0, 0} -> export all changed[] sorted by id
    mov x1, x26
    mov x2, x25
    add x3, x23, #WW_NEW
    bl SYM(export_file)
    cbnz x0, .wo_drop_rc
    b .wo_step4

.wo_export_db:
    mov x0, #WX_SIZE
    bl SYM(arena_alloc)
    mov x25, x0                     // WEX *
    add x9, x23, #WW_CHANGE
    str x9, [x25, #WX_CHANGE]
    str x20, [x23, #WW_ONE_PTR]
    add x9, x23, #WW_ONE_PTR
    str x9, [x25, #WX_CHANGED]
    mov x9, #1
    str x9, [x25, #WX_NCHANGED]
    ldp x9, x10, [x23, #WW_OLD]
    stp x9, x10, [x25, #WX_OLD]
    ldr x9, [x23, #WW_NO_FLUSH]
    ldr x10, [x23, #WW_HAS_JSONL]
    orr x9, x9, x10, lsl #1
    str x9, [x25, #WX_FLAGS]
    mov x0, x25
    bl w_db_export
    cbnz x0, .wo_drop_rc
    ldp x9, x10, [x25, #WX_NEW]
    stp x9, x10, [x23, #WW_NEW]
    ldr x9, [x25, #WX_OUT]
    str x9, [x23, #WW_EX_OUT]

    // ---- Step 4: commit to disk (NO NOT_MINE from here on) ----
.wo_step4:
    ldr x24, [sp, #96]              // is_no_db
    cbnz x24, 29f
    ldr x9, [x23, #WW_NO_FLUSH]
    cbnz x9, 28f
    mov x0, x19
    add x1, x23, #WW_HOLD
    bl SYM(sync_lock)
    cbnz x0, .wo_drop_not_mine
28: ldr x9, [x23, #WW_EX_OUT]
    tbz x9, #1, 30f                 // !did_export -> skip history_keep
    ldr x9, [x23, #WW_HAS_JSONL]
    cbz x9, 30f                     // no existing file -> no history copy
29: mov x0, x19
    add x1, x23, #WW_OLD
    add x2, x23, #(WW_CHANGE + CH_NOW)
    bl SYM(history_keep)
    cbnz x0, .wo_history_err

30: ldr x24, [sp, #96]              // is_no_db
    cbnz x24, 31f
    ldr x9, [x23, #WW_EX_OUT]
    tbz x9, #0, 32f                 // !did_db_write
    tbnz x9, #1, 305f               // did_export
    ldr x0, [x23, #(WW_CHANGE + CH_PAGER)]
    mov x1, x19
    add x2, x23, #WW_HOLD
    bl SYM(pager_commit)
    cbnz x0, .wo_commit_err
    b 32f
305: add x0, x23, #WW_CHANGE
    add x1, x23, #WW_HOLD
    add x2, x23, #WW_NEW
    add x3, x25, #WX_HASH
    bl SYM(commit_export)
    cbnz x0, .wo_commit_err
    b 32f

31: ldr x0, [x19, #SU_JSONL]
    ldp x1, x2, [x23, #WW_NEW]
    bl SYM(file_put)
    cbnz x0, .wo_commit_err

32: mov x0, x19
    ldp x1, x2, [x20, #I_ID]
    bl SYM(last_touched)

    // Clear read snapshot so main.S's store_unchanged() succeeds after our own commit
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]

    // ---- Step 5: hold_drop and return 0 ----
    add x0, x23, #WW_HOLD
    bl SYM(hold_drop)
    mov x0, #0
    b .wo_ret

.wo_history_err:
    mov x25, x0
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]
    add x0, x23, #WW_HOLD
    bl SYM(hold_drop)
    mov x0, x19
    mov x1, x25
    bl SYM(history_failed)
    b .wo_ret
.wo_commit_err:
    mov x25, x0
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]
    add x0, x23, #WW_HOLD
    bl SYM(hold_drop)
    mov x0, x25
    bl w_emit_io_err
    b .wo_ret

.wo_drop_not_mine:
    mov x25, #NOT_MINE
    b .wo_drop_common
.wo_drop_rc:
    mov x25, x0
.wo_drop_common:
    add x0, x23, #WW_HOLD
    bl SYM(hold_drop)
    mov x0, x25
    b .wo_ret

.wo_not_mine:
    mov x0, #NOT_MINE
.wo_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(write_one)

// WRITE_CTX offsets (128 bytes) passed to write_run callback
#define WC_SET          0      // SET * (re-read under locks)
#define WC_CHANGE       8      // CHANGE (64 bytes: pager, db, setup, actor, now)
#define WC_IS_NO_DB     72     // u64
#define WC_HAS_WISP     80     // u64
#define WC_CHANGED      88     // const ISSUE **
#define WC_NCHANGED     96     // u64
#define WC_TOUCHED      104    // STR (16 bytes)
#define WC_NO_FLUSH     120    // u64: as WW_NO_FLUSH
#define WC_SIZE         128

// write_run work frame (allocated in arena)
#define WR_WC           0      // WRITE_CTX (128)
#define WR_OLD          128    // STR (16)
#define WR_NEW          144    // STR (16)
#define WR_EMPTY        160    // STR (16), of --no-db
#define WR_LIST         160    // ISSUES: what is exported, with a database
#define WR_SET          176    // SET (64)
#define WR_HASH         240    // uint8_t[32]
#define WR_HAS_JSONL    272    // u64: 1 if issues.jsonl exists under locks
#define WR_EX_OUT       280    // u64: WEX out bits (bit0=did_db_write, bit1=did_export)
#define WR_HOLD         288    // HOLD (H_SIZE = 128)
#define WR_SIZE         (288 + H_SIZE)

// w_cm_changed_cb(x0 = const DB_ROW *row, x1 = const WRITE_CTX *wc) -> 1 if row[0] (issue_id) is in wc->changed, else 0.
.p2align 2
w_cm_changed_cb:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87] = DB_VAL (24 bytes)
    mov x19, x1                     // wc
    mov x1, #0                      // col 0 = issue_id
    add x2, sp, #64
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(64 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x20, x21, [sp, #(64 + DV_PTR)]
    ldr x22, [x19, #WC_CHANGED]
    ldr x23, [x19, #WC_NCHANGED]
    mov x24, #0
1:  cmp x24, x23
    b.hs 8f
    ldr x9, [x22, x24, lsl #3]
    ldp x0, x10, [x9, #I_ID]
    cmp x10, x21
    b.ne 2f
    mov x1, x20
    mov x2, x21
    bl SYM(k_equal)
    cbnz x0, 9f
2:  add x24, x24, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #1
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// w_meta_hash_match_cb(x0 = const DB_ROW *row, x1 = const uint8_t *hex64) -> 1 if metadata['jsonl_content_hash'] == hex64.
.p2align 2
w_meta_hash_match_cb:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55] = DB_VAL (24 bytes)
    mov x19, x0                     // row
    mov x20, x1                     // expected hex64
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x9, [sp, #(32 + DV_PTR)]
    cmp x9, #18
    b.ne 8f
    ADDR x1, w_lit_jchash
    mov x2, #18
    bl SYM(k_equal)
    cbz x0, 8f
    mov x0, x19
    mov x1, #1
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x9, [sp, #(32 + DV_PTR)]
    cmp x9, #64
    b.ne 8f
    mov x1, x20
    mov x2, #64
    bl SYM(k_equal)
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// w_has_temp() -> 1 if writable temp dir exists (S77.6), else 0.
.p2align 2
w_has_temp:
    stp x29, x30, [sp, #-(32 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x0, w_env_tmpdir
    bl SYM(env_find)
    cbz x0, 10f
    ldrb w9, [x0]
    cbnz w9, 1f
10: ADDR x0, w_lit_tmp
1:  NUMBER w1, (O_RDONLY | O_DIRECTORY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x19, x0
    add x1, sp, #32
    bl SYM(sys_fstat)
    mov x20, x0
    mov x0, x19
    bl SYM(sys_close)
    cbnz x20, 8f
    ldrh w9, [sp, #(32 + STAT_MODE_OFF)]
    and w10, w9, #0300
    cmp w10, #0300
    b.eq 2f
    and w10, w9, #3
    cmp w10, #3
    b.ne 8f
2:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(32 + STAT_STRUCT)
    ret

// int64_t write_run(SETUP *setup, uint64_t flags, int64_t (*cb)(WRITE_CTX *wc, void *more), void *more)
// flags: WRF_NO_EXPORT: a command that `br` exports nothing behind, not even what waited. WRF_EARLY: the command will fail before `br` gets to
// issues.jsonl, so that with --no-db its lock isn't taken.
// General 5-step write driver supporting multi-issue updates, no-ops (nchanged==0), optional last-touched,
// and exact lock staging (HOLD_TWO [+ HOLD_OPENERS_SH] initially; HOLD_ADD | HOLD_JSONL [+ HOLD_OPENERS_EX] only when nchanged > 0).
FN(write_run)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = is_no_db
    // [sp, #104] = scratch (nflush flag)
    mov x19, x0                     // setup
    mov x20, x1                     // flags
    mov x21, x2                     // cb
    mov x22, x3                     // more

    // ---- Step 1: pre-lock checks ----
    ADDR x0, w_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .wr_not_mine
1:  mov w0, #OPT_VERBOSE
    bl SYM(line_global)
    cbnz x0, .wr_not_mine
    mov w0, #OPT_DB
    bl SYM(line_global)
    cbnz x0, .wr_not_mine
    mov w0, #OPT_PORT_JSONL
    bl SYM(line_global)
    cbnz x0, .wr_not_mine

    ADDR x23, SYM(g_ctx)
    ldr x9, [x23, #CTX_FLAGS]
    ubfx x24, x9, #1, #1            // is_no_db
    str x24, [sp, #96]

    cbnz x24, 2f
    // DB mode: require existing DB; refuse --allow-stale (OPT_NO_AUTO_IMPORT & SU_HAS_JSONL==0 handled cleanly)
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbnz x0, .wr_not_mine
    b 3f
2:  // --no-db mode: require writable TMPDIR, and safe beads.db if present (SU_HAS_JSONL==0 -> empty issue set)
    bl w_has_temp
    cbz x0, .wr_not_mine
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 3f
    mov x0, x19
    bl w_check_nodb_db
    cbnz x0, .wr_not_mine

3:  ldr x9, [x19, #SU_BAD_PREFIX]
    cbnz x9, .wr_not_mine

    // Validate clock 0 <= sec <= 253402300799, ns < 1e9
    ldp x25, x26, [x23, #CTX_NOW_SEC]
    tbnz x25, #63, .wr_not_mine
    movz x9, #0x417f
    movk x9, #0xfff4, lsl #16
    movk x9, #0x003a, lsl #32
    cmp x25, x9
    b.hi .wr_not_mine
    movz x9, #0xca00
    movk x9, #0x3b9a, lsl #16
    cmp x26, x9
    b.hs .wr_not_mine

    mov x0, #WR_SIZE
    bl SYM(arena_alloc)
    mov x23, x0                     // WR *

    // Populate WC_CHANGE.now, WC_CHANGE.actor, WC_CHANGE.setup, WC_IS_NO_DB
    str x25, [x23, #(WR_WC + WC_CHANGE + CH_NOW)]
    str w26, [x23, #(WR_WC + WC_CHANGE + CH_NOW + 8)]
    str wzr, [x23, #(WR_WC + WC_CHANGE + CH_NOW + 12)]
    str x19, [x23, #(WR_WC + WC_CHANGE + CH_SETUP)]
    str x24, [x23, #(WR_WC + WC_IS_NO_DB)]
    cbnz x24, 35f                   // as in write_one
    bl SYM(setup_no_auto_flush)
    and x9, x20, #WRF_NO_EXPORT
    orr x0, x0, x9
    str x0, [x23, #(WR_WC + WC_NO_FLUSH)]
35:
    mov x0, x19
    mov x1, #0
    add x2, x23, #(WR_WC + WC_CHANGE + CH_ACTOR)
    bl SYM(write_actor)
    cbnz x0, .wr_not_mine
    cbnz x24, 35f
    mov x0, x19
    bl SYM(write_makes_db)
    cbnz x0, .wr_not_mine
35:
    // ---- Step 2: initial locks (HOLD_NO_DB for --no-db, HOLD_TWO | HOLD_OPENERS_SH for DB) ----
    mov x0, x19
    mov x9, #(HOLD_TWO | HOLD_OPENERS_SH)
    mov x10, #HOLD_NO_DB
    tbz x20, #1, 36f                // WRF_EARLY
    mov x10, #HOLD_TWO
36: cmp x24, #0
    csel x1, x10, x9, ne
    add x2, x23, #WR_HOLD
    bl SYM(hold_take)
    cbnz x0, .wr_ret

    // Invalidate pre-lock caches & snapshot
    str xzr, [x19, #SU_CACHE]
    str xzr, [x19, #SU_OPENED]
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]

    // Map old issues.jsonl if currently present as a regular file under locks
    mov x0, x19
    add x1, x23, #WR_OLD
    add x2, x23, #WR_HAS_JSONL
    bl w_map_jsonl
    cbnz x0, .wr_drop_not_mine

10: cbz x24, .wr_reread_db

    // --no-db re-read: parse mapped old file (or empty set if !has_jsonl), note has_wisp
    ldr x9, [x23, #WR_HAS_JSONL]
    cbz x9, 12f
    add x0, x23, #WR_OLD
    add x1, x23, #WR_SET
    bl SYM(jsonl_read)
    cbnz x0, .wr_drop_not_mine
    ldp x0, x1, [x23, #WR_OLD]
    bl w_count_nonblank_lines
    ldr x9, [x23, #(WR_SET + S_COUNT)]
    cmp x0, x9
    cset x10, ne
    str x10, [x23, #(WR_WC + WC_HAS_WISP)]
12: add x9, x23, #WR_SET
    str x9, [x19, #SU_CACHE]
    str x9, [x23, #(WR_WC + WC_SET)]
    b .wr_step3

.wr_reread_db:
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x25, x0                     // DB *db
    ldr x0, [x19, #SU_DB]
    mov x1, x25
    bl SYM(db_open)
    cbnz x0, .wr_drop_not_mine
    mov x0, x25
    mov x1, x19
    bl SYM(store_ready)
    cbnz x0, .wr_drop_not_mine
    ldr x9, [x19, #SU_BAD_PREFIX]
    cbnz x9, .wr_drop_not_mine
    mov x0, x19
    mov x1, x25
    bl SYM(write_ready)
    cbnz x0, .wr_drop_not_mine
18: str x25, [x19, #SU_OPENED]

    mov x0, x19
    add x1, x23, #WR_SET
    bl SYM(issue_all)
    cbnz x0, .wr_drop_not_mine
    add x9, x23, #WR_SET
    str x9, [x23, #(WR_WC + WC_SET)]

    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x26, x0                     // PAGER *
    mov x0, x25
    mov x1, x26
    bl SYM(pager_open)
    cbnz x0, .wr_drop_not_mine
    str x26, [x23, #(WR_WC + WC_CHANGE + CH_PAGER)]
    str x25, [x23, #(WR_WC + WC_CHANGE + CH_DB)]

    // ---- Step 3: invoke callback under locks ----
.wr_step3:
    add x0, x23, #WR_WC
    mov x1, x22                     // more
    blr x21                         // cb(wc, more)
    cbnz x0, .wr_drop_rc

    ldr x25, [x23, #(WR_WC + WC_NCHANGED)]
    ldr x24, [sp, #96]              // is_no_db
    cbz x24, .wr_export_db

    // --no-db write: 0 changes -> pure no-op; >0 changes requires JSONL and no wisps (S12.11)
    cbz x25, .wr_noop
    ldr x9, [x23, #WR_HAS_JSONL]
    cbz x9, .wr_drop_not_mine
    ldr x9, [x23, #(WR_WC + WC_HAS_WISP)]
    cbnz x9, .wr_drop_not_mine

    // Build full pointer list replacing each changed issue by ID and filtering dangling deps
    ldr x26, [x23, #(WR_SET + S_COUNT)]
    lsl x0, x26, #3
    bl SYM(arena_alloc)
    mov x27, x0                     // const ISSUE **all_ptrs
    ldr x28, [x23, #(WR_SET + S_ISSUES)]
    mov x24, #0                     // i = 0..count-1
20: cmp x24, x26
    b.hs 24f
    mov x9, #ISSUE_SIZE
    madd x1, x24, x9, x28           // default &set.issues[i]
    str x1, [x27, x24, lsl #3]
    // Check if any changed[k] has same I_ID
    ldr x10, [x23, #(WR_WC + WC_CHANGED)]
    mov x11, #0
21: cmp x11, x25
    b.hs 23f
    ldr x12, [x10, x11, lsl #3]     // changed[k]
    ldp x13, x14, [x1, #I_ID]
    ldp x15, x16, [x12, #I_ID]
    cmp x14, x16
    b.ne 22f
    mov x17, #0
215:
    cmp x17, x14
    b.hs 218f
    ldrb w0, [x13, x17]
    ldrb w2, [x15, x17]
    cmp w0, w2
    b.ne 22f
    add x17, x17, #1
    b 215b
218:
    mov x1, x12
    str x1, [x27, x24, lsl #3]
    b 23f
22: add x11, x11, #1
    b 21b
23: add x0, x23, #WR_SET
    bl w_filter_deps
    add x24, x24, #1
    b 20b

24: add x0, x23, #WR_EMPTY
    mov x1, x27
    mov x2, x26
    add x3, x23, #WR_NEW
    bl SYM(export_file)
    cbnz x0, .wr_drop_rc
    b .wr_step4

.wr_export_db:
    mov x0, #WX_SIZE
    bl SYM(arena_alloc)
    mov x26, x0                     // WEX *
    add x9, x23, #(WR_WC + WC_CHANGE)
    str x9, [x26, #WX_CHANGE]
    ldr x9, [x23, #(WR_WC + WC_CHANGED)]
    str x9, [x26, #WX_CHANGED]
    str x25, [x26, #WX_NCHANGED]
    ldp x9, x10, [x23, #WR_OLD]
    stp x9, x10, [x26, #WX_OLD]
    ldr x9, [x23, #(WR_WC + WC_NO_FLUSH)]
    ldr x10, [x23, #WR_HAS_JSONL]
    orr x9, x9, x10, lsl #1
    str x9, [x26, #WX_FLAGS]
    mov x0, x26
    bl w_db_export
    cbnz x0, .wr_drop_rc
    ldp x9, x10, [x26, #WX_NEW]
    stp x9, x10, [x23, #WR_NEW]
    ldr x9, [x26, #WX_OUT]
    str x9, [x23, #WR_EX_OUT]
    cbz x9, .wr_noop                // nothing written to DB and nothing exported

    // ---- Step 4: upgrade DB locks for actual disk commit, then history -> DB -> JSONL -> last-touched ----
.wr_step4:
    ldr x24, [sp, #96]              // is_no_db
    cbnz x24, 30f
    mov x0, x19
    mov x9, #(HOLD_ADD | HOLD_JSONL | HOLD_OPENERS_EX)
    mov x10, #(HOLD_ADD | HOLD_OPENERS_EX)
    ldr x11, [x23, #WR_EX_OUT]
    tst x11, #2                     // did_export?
    csel x1, x9, x10, ne
    add x2, x23, #WR_HOLD
    bl SYM(hold_take)
    cbnz x0, .wr_drop_rc
    ldr x9, [x23, #(WR_WC + WC_NO_FLUSH)]
    cbnz x9, 29f
    mov x0, x19
    add x1, x23, #WR_HOLD
    bl SYM(sync_lock)
    cbnz x0, .wr_drop_not_mine

29: ldr x11, [x23, #WR_EX_OUT]
    tbz x11, #1, 305f               // !did_export -> skip history_keep
    ldr x11, [x23, #WR_HAS_JSONL]
    cbz x11, 305f                   // no existing file -> no history copy
30: mov x0, x19
    add x1, x23, #WR_OLD
    add x2, x23, #(WR_WC + WC_CHANGE + CH_NOW)
    bl SYM(history_keep)
    cbnz x0, .wr_history_err

305:
    ldr x24, [sp, #96]
    cbnz x24, 31f
    ldr x11, [x23, #WR_EX_OUT]
    tbnz x11, #1, 307f              // did_export
    ldr x0, [x23, #(WR_WC + WC_CHANGE + CH_PAGER)]
    mov x1, x19
    add x2, x23, #WR_HOLD
    bl SYM(pager_commit)
    cbnz x0, .wr_commit_err
    b .wr_noop
307: add x0, x23, #(WR_WC + WC_CHANGE)
    add x1, x23, #WR_HOLD
    add x2, x23, #WR_NEW
    add x3, x26, #WX_HASH
    bl SYM(commit_export)
    cbnz x0, .wr_commit_err
    b .wr_noop

31: ldr x0, [x19, #SU_JSONL]
    ldp x1, x2, [x23, #WR_NEW]
    bl SYM(file_put)
    cbnz x0, .wr_commit_err

.wr_noop:
    ldp x1, x2, [x23, #(WR_WC + WC_TOUCHED)]
    cbz x2, 32f
    mov x0, x19
    bl SYM(last_touched)

32: ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]
    add x0, x23, #WR_HOLD
    bl SYM(hold_drop)
    mov x0, #0
    b .wr_ret

.wr_history_err:
    mov x25, x0
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]
    add x0, x23, #WR_HOLD
    bl SYM(hold_drop)
    mov x0, x19
    mov x1, x25
    bl SYM(history_failed)
    b .wr_ret
.wr_commit_err:
    mov x25, x0
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]
    add x0, x23, #WR_HOLD
    bl SYM(hold_drop)
    mov x0, x25
    bl w_emit_io_err
    b .wr_ret

.wr_drop_not_mine:
    mov x25, #NOT_MINE
    b .wr_drop_common
.wr_drop_rc:
    mov x25, x0
    // Clear F_TOON on non-zero error exit so main.S does not TOON-convert error JSON
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
.wr_drop_common:
    add x0, x23, #WR_HOLD
    bl SYM(hold_drop)
    mov x0, x25
    b .wr_ret

.wr_not_mine:
    mov x0, #NOT_MINE
.wr_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(write_run)

NOTE_STACK
