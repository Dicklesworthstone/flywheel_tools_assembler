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
#define WW_LIST      224    // ISSUES: what is exported, with a database
#define WW_HOLD      240    // HOLD (H_SIZE = 128 bytes)
#define WW_SIZE      (240 + H_SIZE)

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

1:  // 2. Check -wal, -shm, -journal, -fsqlite-ns-gate, -fsqlite-ns-use, .fsqlite-migration-state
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
    mov x1, #HOLD_ALL_WRITE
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
    cbnz w9, 8f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 9f
    ldr x9, [x19, #SU_BAD_PREFIX]
    cbnz x9, 9f
    bl SYM(setup_prefix_unusable)
    cbnz x0, 9f
    bl SYM(setup_db_place)
    cbnz x0, 9f
    bl SYM(setup_no_auto_import)
    cbnz x0, 9f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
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
2:  mov x0, x19                     // without a place for the copy `br` leaves issues.jsonl as it is
    bl SYM(history_ready)
    cbnz x0, 9f
    mov x0, x19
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

    // Must be either --no-db (with SU_HAS_JSONL) or beside an existing DB + JSONL (SU_HAS_DB && SU_HAS_JSONL)
    cbnz x24, 2f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, .wo_not_mine            // no existing JSONL -> needs full DB export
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

    // Map old issues.jsonl if present
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 10f
    ldr x0, [x19, #SU_JSONL]
    add x1, x23, #WW_OLD
    bl SYM(file_map)
    tbnz x0, #63, .wo_drop_not_mine

10: str x19, [x23, #(WW_CHANGE + CH_SETUP)]
    cbz x24, .wo_reread_db

    // --no-db re-read: parse mapped old file, verify no wisps (S12.11), copy target issue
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
    ldr x9, [x23, #WW_NO_FLUSH]     // what follows is about the export alone
    cbnz x9, 16f
    // Refuse if close_metadata has any row (layout.h/export.S do not emit bypassed_policy yet)
    ldr w1, [x25, #DB_ROOT_CLOSE_META]
    cbz w1, 15f
    mov x0, x25
    ADDR x2, w_has_row_cb
    mov x3, #0
    bl SYM(tree_walk)
    cbnz x0, .wo_drop_not_mine
15: // needs_flush asks for all issues anew: not here yet
    str xzr, [sp, #104]
    mov x0, x25
    ldr w1, [x25, #DB_ROOT_METADATA]
    ADDR x2, w_meta_nflush_cb
    add x3, sp, #104
    bl SYM(tree_walk)
    tbnz x0, #63, .wo_drop_not_mine
    ldr x9, [sp, #104]
    cbnz x9, .wo_drop_not_mine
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
    ldr x9, [x23, #WW_NO_FLUSH]
    cbz x9, 36f
    add x0, x23, #WW_CHANGE
    mov x1, #0
    bl SYM(change_done)
    cbnz x0, .wo_drop_rc
    b .wo_step4
36:
    // Database export (S12.7): update changed issue line in place, then finalize DB metadata/caches
    str x20, [x23, #WW_ONE_PTR]
    mov x0, x19
    add x1, x23, #WW_ONE_PTR
    mov x2, #1
    add x3, x23, #WW_LIST
    bl SYM(write_dirty)
    cbnz x0, .wo_drop_rc
    add x0, x23, #WW_OLD
    ldp x1, x2, [x23, #WW_LIST]
    add x3, x23, #WW_NEW
    bl SYM(export_file)
    cbnz x0, .wo_drop_rc
    ldp x0, x1, [x23, #WW_NEW]
    add x2, x23, #WW_HASH
    bl SYM(jsonl_content_hash)
    add x0, x23, #WW_CHANGE
    add x1, x23, #WW_HASH
    bl SYM(change_done)
    cbnz x0, .wo_drop_rc

    // ---- Step 4: commit to disk (NO NOT_MINE from here on) ----
.wo_step4:
    ldr x9, [x23, #WW_NO_FLUSH]
    cbnz x9, 30f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 30f
    mov x0, x19
    add x1, x23, #WW_OLD
    add x2, x23, #(WW_CHANGE + CH_NOW)
    bl SYM(history_keep)
    cbnz x0, .wo_history_err

30: ldr x24, [sp, #96]              // is_no_db
    cbnz x24, 31f
    ldr x0, [x23, #(WW_CHANGE + CH_PAGER)]
    mov x1, x19
    add x2, x23, #WW_HOLD
    bl SYM(pager_commit)
    cbnz x0, .wo_commit_err
    ldr x9, [x23, #WW_NO_FLUSH]
    cbnz x9, 32f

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
#define WR_HEX64        272    // uint8_t[64]
#define WR_HOLD         336    // HOLD (H_SIZE = 128)
#define WR_SIZE         (336 + H_SIZE)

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
    mov x20, x1                     // flags (reserved, 0)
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
    cmp x24, #0
    csel x1, x10, x9, ne
    add x2, x23, #WR_HOLD
    bl SYM(hold_take)
    cbnz x0, .wr_ret

    // Invalidate pre-lock caches & snapshot
    str xzr, [x19, #SU_CACHE]
    str xzr, [x19, #SU_OPENED]
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]

    // Map old issues.jsonl if present (leave WR_OLD zeroed if SU_HAS_JSONL == 0)
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 10f
    ldr x0, [x19, #SU_JSONL]
    add x1, x23, #WR_OLD
    bl SYM(file_map)
    tbnz x0, #63, .wr_drop_not_mine

10: cbz x24, .wr_reread_db

    // --no-db re-read: parse mapped old file (or empty set if SU_HAS_JSONL == 0), note has_wisp
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 12f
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
    str xzr, [sp, #104]
    ldr x9, [x23, #(WR_WC + WC_NO_FLUSH)]
    cbnz x9, 18f                    // what follows is about the export alone

    // Determine DB export/flush readiness flags in [sp, #104]:
    //   bit 0 (1): needs_flush=="true"; bit 2 (4): dirty_issues has rows from before (br flushes both even on rc==0 no-ops!)
    //   bit 1 (2): SU_HAS_JSONL==0 or (--no-auto-import && hash mismatch) (only blocks nchanged > 0)
    str xzr, [sp, #104]
    mov x0, x25
    ldr w1, [x25, #DB_ROOT_DIRTY]
    ADDR x2, w_has_row_cb
    mov x3, #0
    bl SYM(tree_walk)
    tbnz x0, #63, .wr_drop_not_mine
    lsl x26, x0, #2
    mov x0, x25
    ldr w1, [x25, #DB_ROOT_METADATA]
    ADDR x2, w_meta_nflush_cb
    add x3, sp, #104
    bl SYM(tree_walk)
    tbnz x0, #63, .wr_drop_not_mine
    ldr x9, [sp, #104]
    orr x9, x9, x26
    str x9, [sp, #104]
15: ldr w9, [x19, #SU_HAS_JSONL]
    cbnz w9, 16f
    ldr x9, [sp, #104]
    orr x9, x9, #2
    str x9, [sp, #104]
    b 18f
16: // If --no-auto-import is active, verify WR_OLD hash matches DB jsonl_content_hash before allowing export
    bl SYM(setup_no_auto_import)
    cbz x0, 18f
    ldp x0, x1, [x23, #WR_OLD]
    add x2, x23, #WR_HASH
    bl SYM(jsonl_content_hash)
    add x0, x23, #WR_HASH
    add x1, x23, #WR_HEX64
    bl SYM(hex32)
    mov x0, x25
    ldr w1, [x25, #DB_ROOT_METADATA]
    ADDR x2, w_meta_hash_match_cb
    add x3, x23, #WR_HEX64
    bl SYM(tree_walk)
    cmp x0, #1
    b.eq 18f
    ldr x9, [sp, #104]
    orr x9, x9, #2
    str x9, [sp, #104]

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
    cbnz x25, 19f
    // 0 changes (no-op): in DB mode, refuse if pre-existing dirty_issues/needs_flush would trigger auto-flush!
    ldr x24, [sp, #96]
    cbnz x24, .wr_noop
    ldr x9, [sp, #104]
    tbnz x9, #0, .wr_drop_not_mine
    tbnz x9, #2, 19f                // others waited for an export: br makes it now
    b .wr_noop
19:

    ldr x24, [sp, #96]              // is_no_db
    cbz x24, .wr_export_db

    // --no-db write with changes: require JSONL and no wisps (S12.11)
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, .wr_drop_not_mine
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
    ldr x9, [x23, #(WR_WC + WC_NO_FLUSH)]
    cbz x9, 36f
    add x0, x23, #(WR_WC + WC_CHANGE)
    mov x1, #0
    bl SYM(change_done)
    cbnz x0, .wr_drop_rc
    b .wr_step4
36:
    // Verify single-line export is safe and no modified issue has a close_metadata row
    ldr x9, [sp, #104]
    tst x9, #3
    b.ne .wr_drop_not_mine
    mov x0, x19
    ldr x1, [x23, #(WR_WC + WC_CHANGED)]
    mov x2, x25
    add x3, x23, #WR_LIST
    bl SYM(write_dirty)
    cbnz x0, .wr_drop_rc
    ldr x26, [x23, #(WR_WC + WC_CHANGE + CH_DB)]
    ldr w1, [x26, #DB_ROOT_CLOSE_META]
    cbz w1, 25f
    mov x0, x26
    ldr x9, [x23, #(WR_LIST + 8)]
    ADDR x2, w_cm_changed_cb
    ADDR x10, w_has_row_cb          // with others in the list: any row there
    cmp x9, x25
    csel x2, x2, x10, eq
    add x3, x23, #WR_WC
    bl SYM(tree_walk)
    cbnz x0, .wr_drop_not_mine
25: add x0, x23, #WR_OLD
    ldp x1, x2, [x23, #WR_LIST]
    add x3, x23, #WR_NEW
    bl SYM(export_file)
    cbnz x0, .wr_drop_rc
    ldp x0, x1, [x23, #WR_NEW]
    add x2, x23, #WR_HASH
    bl SYM(jsonl_content_hash)
    add x0, x23, #(WR_WC + WC_CHANGE)
    add x1, x23, #WR_HASH
    bl SYM(change_done)
    cbnz x0, .wr_drop_rc

    // ---- Step 4: upgrade DB locks for actual disk commit, then history -> DB -> JSONL -> last-touched ----
.wr_step4:
    ldr x24, [sp, #96]              // is_no_db
    cbnz x24, 30f
    mov x0, x19
    mov x9, #(HOLD_ADD | HOLD_JSONL | HOLD_OPENERS_EX)
    mov x10, #(HOLD_ADD | HOLD_OPENERS_EX)
    ldr x11, [x23, #(WR_WC + WC_NO_FLUSH)]
    cmp x11, #0
    csel x1, x10, x9, ne
    add x2, x23, #WR_HOLD
    bl SYM(hold_take)
    cbnz x0, .wr_drop_rc

    ldr x9, [x23, #(WR_WC + WC_NO_FLUSH)]
    cbnz x9, 305f
30: mov x0, x19
    add x1, x23, #WR_OLD
    add x2, x23, #(WR_WC + WC_CHANGE + CH_NOW)
    bl SYM(history_keep)
    cbnz x0, .wr_history_err

305:
    ldr x24, [sp, #96]
    cbnz x24, 31f
    ldr x0, [x23, #(WR_WC + WC_CHANGE + CH_PAGER)]
    mov x1, x19
    add x2, x23, #WR_HOLD
    bl SYM(pager_commit)
    cbnz x0, .wr_commit_err
    ldr x9, [x23, #(WR_WC + WC_NO_FLUSH)]
    cbnz x9, .wr_noop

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
