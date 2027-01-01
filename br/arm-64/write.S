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
#include "inplace.h"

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
#define WW_EX_OUT    248    // u64: WEX out bits (0=db_write, 1=export, 2=af_failed, 3=af_need_hist)
#define WW_WARN      256    // STR: pre-formatted AUTO_FLUSH_FAILED stderr line
#define WW_HAS_WISP  272    // u64: 1 if issues.jsonl has lines dropped on import (wisps)
#define WW_HOLD      288    // HOLD (H_SIZE = 128 bytes)
#define WW_SIZE      (288 + H_SIZE)

// Shared DB export call block for w_db_export (128 bytes)
#define WX_CHANGE    0      // CHANGE *
#define WX_CHANGED   8      // const ISSUE *const *
#define WX_NCHANGED  16     // uint64_t
#define WX_OLD       24     // STR (mapped old issues.jsonl; {0,0} if !has_jsonl)
#define WX_NEW       40     // STR (out: new issues.jsonl bytes if WX_OUT & 2)
#define WX_HASH      56     // uint8_t[32]: jsonl_content_hash of new
#define WX_FLAGS     88     // u64 in: bit0=no_flush, bit1=has_jsonl
#define WX_OUT       96     // u64 out: bit0=did_db_write, bit1=did_export, bit2=af_failed, bit3=af_need_hist, bit4=af_need_jsonl_lock, bit5=af_sync_failed
#define WX_WARN      104    // STR (out: pre-formatted AUTO_FLUSH_FAILED stderr bytes if WX_OUT & 4)
#define WX_SIZE      128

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
w_env_tdb:      .asciz "FSQLITE_TRUSTED_UNIX_DATABASE="
w_env_tgid:     .asciz "FSQLITE_TRUSTED_UNIX_GID="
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
TEXT_LIT w_s_eacces, "I/O error: Permission denied (os error 13)"
w_suf_wal:      .asciz "-wal"
w_suf_shm:      .asciz "-shm"
w_suf_journal:  .asciz "-journal"
w_suf_cert:     .asciz "-wal-cert"
w_suf_chead:    .asciz "-wal-cert-head"
w_suf_ns_gate:  .asciz "-fsqlite-ns-gate"
w_suf_ns_use:   .asciz "-fsqlite-ns-use"
w_suf_mig:      .asciz ".fsqlite-migration-state"
w_rec_dir_name: .asciz ".br_recovery"
w_fwr_code_cfg: .asciz "CONFIG_ERROR"
w_fwr_k_wctx:   .asciz "wrapper_context"
w_fwr_ns_head:  .ascii "FSQLNS01\001\001"
TEXT_LIT w_fwr_o1,      "automatic database recovery failed after "
TEXT_LIT w_fwr_lbl_add, "comment add"
TEXT_LIT w_fwr_lbl_lab, "label add"
TEXT_LIT w_fwr_lbl_def, "defer"
TEXT_LIT w_fwr_o2,      " write"
TEXT_LIT w_fwr_o_id1,   " for issue '"
TEXT_LIT w_fwr_o_id2,   "'"
TEXT_LIT w_fwr_o3,      "; original write error: Database error: "
TEXT_LIT w_fwr_sep,     ": "
TEXT_LIT w_fwr_i1,      "Automatic database recovery failed (Configuration error: WAL checkpoint skipped: another br process has the database open (FrankenSQLite checkpoints are only safe for a sole opener)); original database restore from '"
TEXT_LIT w_fwr_i2,      "' also failed: Refusing database-family restore because claimed recovery backup '"
TEXT_LIT w_fwr_i3,      "/."
TEXT_LIT w_fwr_i4,      "-shm."
TEXT_LIT w_fwr_i5,      ".bak.restore-staging."
TEXT_LIT w_fwr_i6,      "-"
TEXT_LIT w_fwr_i7,      ".2.bak' no longer matches its recorded fingerprint; the live database was left untouched: Configuration error: Recovery backup verification failed for '"
TEXT_LIT w_fwr_i8,      "': expected RecoveryArtifactFingerprint { kind: \"file\", size_bytes: Some("
TEXT_LIT w_fwr_i9,      "), sha256: Some(\""
TEXT_LIT w_fwr_i10,     "\"), symlink_target: None }, found RecoveryArtifactFingerprint { kind: \"file\", size_bytes: Some("
TEXT_LIT w_fwr_i11,     "\"), symlink_target: None }"
TEXT_LIT w_fwr_i7_end,  ".2.bak"
TEXT_LIT w_fwr_mig1,    "{\n  \"last_upgrade_version\": 1,\n  \"last_run_at\": "
TEXT_LIT w_fwr_mig2,    ",\n  \"repairs_applied\": []\n}"
TEXT_LIT w_hist_pre,  "History directory '"
TEXT_LIT w_hist_link, SEP_S ".br_history' must not be a symlink"
TEXT_LIT w_hist_dir,  SEP_S ".br_history' must be a directory"

// AUTO_FLUSH_FAILED warning & error templates (exact v0.7.6 src/cli/commands/mod.rs & src/sync/mod.rs)
TEXT_LIT w_af_j1,     "{\"warning\":{\"code\":\"AUTO_FLUSH_FAILED\",\"message\":\"Mutation succeeded, but automatic JSONL export failed. Fix the export problem, run `br sync --flush-only`, then commit the updated .beads/issues.jsonl.\",\"beads_dir\":"
TEXT_LIT w_af_j2,     ",\"jsonl_path\":"
TEXT_LIT w_af_j3,     ",\"error\":"
TEXT_LIT w_af_j4,     ",\"recovery\":\"Run br sync --flush-only after fixing the export problem before committing .beads/issues.jsonl\"}}\n"
TEXT_LIT w_af_h1,     "Warning: Mutation succeeded, but automatic JSONL export failed. Fix the export problem, run `br sync --flush-only`, then commit the updated .beads/issues.jsonl. JSONL path: "
TEXT_LIT w_af_h2,     ". Error: "
TEXT_LIT w_af_nl,     "\n"
TEXT_LIT w_afe_cfg,   "Configuration error: "
TEXT_LIT w_afe_io,    "I/O error: "
TEXT_LIT w_afe_eperm, "I/O error: Permission denied (os error 13)"
TEXT_LIT w_afe_omitted, "Sync conflict: Full export would republish rows omitted by the imported JSONL. Run `br sync --merge` to reconcile branch-local issues and peer purges"
TEXT_LIT w_afe_unimp, "Sync conflict: JSONL contains unimported peer changes; refusing full automatic export. Run `br sync --merge` first"
TEXT_LIT w_afe_receipt, "Sync conflict: JSONL has no complete source receipt; import or merge before automatic export"
TEXT_LIT w_afe_stale_file, "Sync conflict: JSONL changed on disk since the exporting session loaded it; refusing a stale atomic replacement"
TEXT_LIT w_afe_row1,  "Sync conflict: JSONL changed for issue '"
TEXT_LIT w_afe_row2,  "'; refusing automatic export. Run `br sync --merge` to preserve local and peer changes"
TEXT_LIT w_afe_emp1,  "Configuration error: Refusing to export empty database over non-empty JSONL file.\nDatabase has 0 issues, JSONL has "
TEXT_LIT w_afe_emp2,  " lines.\nThis would result in data loss!\nHint: Use --force to override this safety check."
TEXT_LIT w_afe_stl1,  "Configuration error: Refusing to export stale database that would lose issues.\nDatabase has "
TEXT_LIT w_afe_stl2,  " issues, JSONL has "
TEXT_LIT w_afe_stl3,  " unique issues.\nExport would lose "
TEXT_LIT w_afe_stl4,  " issue(s): "
TEXT_LIT w_afe_stl_c, ", "
TEXT_LIT w_afe_stl_m1, " ... and "
TEXT_LIT w_afe_stl_m2, " more"
TEXT_LIT w_afe_stl5,  "\nHint: Run import first, or use --force to override."
TEXT_LIT w_afe_sl_held1, "Configuration error: Automatic JSONL export skipped because sync lock at "
TEXT_LIT w_afe_sl_held2, " is held by another process"
TEXT_LIT w_afe_sl_open1, "Configuration error: Failed to open sync lock at "
TEXT_LIT w_afe_sl_sep,   ": "
w_sync_name:  .ascii SEP_S ".sync.lock\0"
w_sync_cmds:
    .byte CMD_Q, CMD_UPDATE, CMD_CLOSE, CMD_REOPEN, CMD_DEFER, CMD_UNDEFER, CMD_DELETE, CMD_COMMENTS_ADD, CMD_DEP_ADD, CMD_DEP_REMOVE
    .byte CMD_DEP_IMPORT, CMD_LABEL_ADD, CMD_LABEL_REMOVE, CMD_LABEL_RENAME, CMD_ORPHANS, CMD_EPIC_CLOSE_ELIGIBLE, 0xff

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

// w_cert_record_at(x0 = p, x1 = n, x2 = at) -> x0 = size of whole v4 FSQLCERT record at offset `at`, or 0 (store.rt::record_at).
.p2align 2
w_cert_record_at:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    cmp x2, x1
    b.hs 9f
    sub x19, x1, x2                 // rem = n - at
    add x20, x0, x2                 // rest = p + at
    cmp x19, #16
    b.lo 9f
    mov x0, x20
    ADDR x1, w_cert_magic
    mov x2, #10
    bl SYM(k_equal)
    cbz x0, 9f
    ldrb w10, [x20, #10]
    ldrb w11, [x20, #11]
    orr w10, w10, w11, lsl #8
    ldrb w11, [x20, #12]
    orr w10, w10, w11, lsl #16
    ldrb w11, [x20, #13]
    orr w10, w10, w11, lsl #24
    uxtw x21, w10                   // size
    cmp x21, #156
    b.lo 9f
    cmp x21, x19
    b.hi 9f
    // Footer LE u32 at rest[size - 4] == size
    sub x9, x21, #4
    add x9, x20, x9
    ldrb w10, [x9]
    ldrb w11, [x9, #1]
    orr w10, w10, w11, lsl #8
    ldrb w11, [x9, #2]
    orr w10, w10, w11, lsl #16
    ldrb w11, [x9, #3]
    orr w10, w10, w11, lsl #24
    uxtw x10, w10
    cmp x10, x21
    b.ne 9f
    // CRC-32C of rest[0..size-8] == LE u32 at rest[size-8]
    mov x0, x20
    sub x1, x21, #8
    bl w_crc32c
    sub x9, x21, #8
    add x9, x20, x9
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
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// w_cert_is_torn(x0 = p, x1 = n) -> x0 = 1 if zero or more whole v4 records followed by a torn trailing v4 record (store.rt::is_torn_cert).
.p2align 2
w_cert_is_torn:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, #0                     // at = 0
1:  mov x0, x19
    mov x1, x20
    mov x2, x21
    bl w_cert_record_at
    cbz x0, 2f
    add x21, x21, x0
    b 1b
2:  cmp x21, x20
    b.hi 9f
    sub x22, x20, x21               // rem = n - at
    add x19, x19, x21               // rest = p + at
    cmp x22, #8
    b.hs 3f
    cbnz x21, 8f                    // at > 0 && rem < 8 -> torn
    cbz x22, 8f
    mov x0, x19
    ADDR x1, w_cert_magic
    mov x2, x22
    bl SYM(k_equal)
    b 10f
3:  cmp x22, #156
    b.hs 9f
    mov x0, x19
    ADDR x1, w_cert_magic
    mov x2, #8
    bl SYM(k_equal)
    cbz x0, 9f
    cmp x22, #10
    b.lo 8f
    ldrb w9, [x19, #8]
    cmp w9, #4
    b.ne 9f
    ldrb w9, [x19, #9]
    cbnz w9, 9f
    cmp x22, #14
    b.lo 8f
    ldrb w10, [x19, #10]
    ldrb w11, [x19, #11]
    orr w10, w10, w11, lsl #8
    ldrb w11, [x19, #12]
    orr w10, w10, w11, lsl #16
    ldrb w11, [x19, #13]
    orr w10, w10, w11, lsl #24
    uxtw x10, w10
    cmp x10, x22
    cset x0, hi
    b 10f
8:  mov x0, #1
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
1:  tbz x20, #1, 15f
    cmp x11, #1
    b.ne 95f                        // nlink == 1 (-fsqlite-ns-*)
15: tbz x20, #3, 2f
    cmp x22, #40
    b.hi 95f                        // size <= 40 (-fsqlite-ns-use only, NOT -fsqlite-ns-gate)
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
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x2, #1
    mov x3, #TREES_NOTE
    bl w_db_ready
    cmp x0, #0
    csetm x0, ne
    ldp x29, x30, [sp], #16
    ret
END(write_ready)

// int64_t write_ready_rows(SETUP *setup, const DB *db): the same for the rows of `metadata` alone: no copy goes into .br_history, and the other
// tables' first pages don't matter. 0, -2 if only the certificate of a settled database is damaged, or another number
FN(write_ready_rows)
    mov x2, #0
    mov x3, #0
    b w_db_ready
END(write_ready_rows)

// int64_t write_ready_settled(SETUP *setup, const DB *db, HOLD *hold):
// Like write_ready, plus handles settled-DB corrupt-cert recovery (KEEP_REBUILT) for CMD_UPDATE's u_exec_txn path.
FN(write_ready_settled)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // setup
    mov x21, x1                     // db
    mov x20, x2                     // hold
    mov x2, #1
    mov x3, #TREES_NOTE
    bl w_db_ready
    cbz x0, 9f
    cmn x0, #2                      // W_CERT_SETTLED_BAD?
    b.ne 65f
    mov x0, x19
    mov x1, x20
    mov x2, x21                     // DB *db_out
    mov x3, #0
    bl w_handle_settled_cert
    b 9f
65: cmn x0, #5                      // W_TREE_DAMAGED?
    b.ne 7f
    ADDR x9, SYM(g_pending)
    ldr x9, [x9, #PN_IMAGE]
    cbnz x9, 8f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 8f
    mov x0, x21
    bl SYM(damage_is_single_opener_root_bad)
    cbz x0, 8f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, #0
    bl w_handle_settled_cert
    b 9f
7:  cmn x0, #3                      // W_CERT_HEAD_EACCES?
    b.ne 75f
    bl w_emit_cert_head_eacces
    b 9f
75: cmn x0, #4                      // W_BAD_FORMAT_VER?
    b.ne 8f
    mov x0, x19
    mov x1, #1                      // DMG_LOCKED
    bl SYM(damage_open_failed)
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(write_ready_settled)

// w_emit_cert_head_eacces() -> NOT_MINE (emits br's exact DATABASE_ERROR Permission denied + fault_keep under HOLD_TWO).
.p2align 2
w_emit_cert_head_eacces:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, 9f
    ldr x19, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_eacces
    mov x1, #w_s_eacces_len
    bl SYM(error_database)
    cmn x0, #1
    b.eq 9f
    mov x1, x19
    bl SYM(fault_keep)
9:  mov x0, #NOT_MINE
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

FN(write_ready_import)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x3, #2
    mov x9, #3
    cmp x2, #0
    csel x3, x9, x3, ne             // has_links ? 3 : 2
    mov x2, #0                      // no history check during auto-import
    bl w_db_ready
    cmp x0, #0
    csetm x0, ne
    ldp x29, x30, [sp], #16
    ret
END(write_ready_import)

// w_db_ready(x0 = SETUP *setup, x1 = const DB *db, x2 = uint64_t check_hist, x3 = uint64_t tree_mode) -> 0, NOT_MINE,
// or -2 (W_CERT_SETTLED_BAD) if only the certificate of a settled database is damaged.
.p2align 2
w_db_ready:
    stp x29, x30, [sp, #-(112 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR mapped cert / head
    // [sp, #80..87] = db_mode
    // [sp, #88..95] = check_hist
    // [sp, #96..103] = tree_mode
    mov x19, x0                     // setup
    mov x20, x1                     // db
    str x2, [sp, #88]               // check_hist
    str x3, [sp, #96]               // tree_mode
    str xzr, [sp, #104]             // cert_bad: only -wal-cert or -wal-cert-head is damaged, beside a settled database

    ADDR x9, SYM(g_pending)         // one that is only in memory, where none was: there is no file to look at
    ldr x10, [x9, #PN_IMAGE]
    cbz x10, 1f
    ldr x10, [x9, #PN_HAD]
    cbz x10, 80f
1:  // 1. Check main DB: regular file, nlink == 1, O_RDWR openable, and is_of_one_format (main[18]==main[19] in {1,2})
    ldp x21, x22, [x19, #SU_DB]     // db_path.p, db_path.n
    mov x0, #AT_FDCWD
    mov x1, x21
    add x2, sp, #112
    bl SYM(sys_statat)
    tbnz x0, #63, 95f
    add x9, sp, #112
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
    b.ne 94f
    cmp w11, #1
    b.eq 1f
    cmp w11, #2
    b.ne 94f

1:  ldr x9, [sp, #96]
    cbz x9, 12f                     // rows of `metadata` alone
    mov x0, x20
    cmp x9, #TREES_NOTE
    b.eq 11f
    bl SYM(rows_check)
    cbnz x0, 95f
    b 12f
11: bl SYM(rows_check_noted)
    cbnz x0, 95f
12: // 2. Check -wal, -shm, -journal, -fsqlite-ns-gate, -fsqlite-ns-use, .fsqlite-migration-state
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
    mov x23, x0
    add x1, sp, #112
    bl SYM(sys_stat)                // follow symlinks: dangling symlink & FIFO tolerated; reg must be 0B R/W
    cmn x0, #E_NOENT
    b.eq 15f
    tbnz x0, #63, 95f
    add x9, sp, #112
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #0170000
    cmp w10, #0010000               // S_IFIFO
    b.eq 15f
    cmp w10, #0100000               // S_IFREG
    b.ne 95f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbnz x10, 95f
    mov x0, x23
    NUMBER w1, (O_RDWR | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 95f
    bl SYM(sys_close)
15:
    mov x0, x21
    mov x1, x22
    ADDR x2, w_suf_ns_gate
    bl w_join_suffix
    mov x1, #2                      // nlink==1 (loose mode repaired in commit_tighten_ns)
    ldr x2, [sp, #80]
    bl w_check_sidecar_rw
    cbnz x0, 95f

    mov x0, x21
    mov x1, x22
    ADDR x2, w_suf_ns_use
    bl w_join_suffix
    mov x1, #10                     // nlink==1 && size<=40 (loose mode repaired in commit_tighten_ns)
    ldr x2, [sp, #80]
    bl w_check_sidecar_rw
    cbnz x0, 95f

    // .fsqlite-migration-state: br/fsqlite tolerates any type (dir/symlink/dead link) when DB exists!
2:  // 3. Check -wal-cert: absent, dangling symlink with writable parent (store.rt::is_cert_open), or regular R/W file (following symlinks)
    //    that is empty, ends with a valid v4 FSQLCERT record, or has a torn trailing v4 record. Read via wal_take (never mmap certs).
    mov x0, x21
    mov x1, x22
    ADDR x2, w_suf_cert
    bl w_join_suffix
    mov x23, x0
    mov x0, x23
    add x1, sp, #112
    bl SYM(sys_stat)
    cmn x0, #E_NOENT
    b.ne 21f
    mov x0, x23
    bl w_cert_dangling_ok
    cbz x0, 95f
    b 3f
21: tbnz x0, #63, 95f
    add x9, sp, #112
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #0170000
    cmp w10, #0040000               // directory -wal-cert on settled DB -> settled-cert recovery/failure
    b.eq 28f
    cmp w10, #0100000
    b.ne 95f
    mov x0, x23
    NUMBER w1, (O_RDWR | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 95f
    mov x24, x0                     // fd
    add x1, sp, #112
    bl SYM(sys_fstat)
    tbnz x0, #63, 29f
    add x9, sp, #112
    ldr x10, [x9, #STAT_SIZE_OFF]
    str x10, [sp, #72]              // cert size
    cbnz x10, 22f
    mov x0, x24
    bl SYM(sys_close)
    b 3f                            // empty cert is valid
22: mov x0, x24
    mov x1, x10
    bl SYM(wal_take)                // reads & closes fd
    tbnz x0, #63, 95f
    str x0, [sp, #64]               // cert ptr
    ldr x1, [sp, #72]
    bl w_cert_record_size
    cbnz x0, 3f
    ldp x0, x1, [sp, #64]
    bl w_cert_is_torn               // S40.5 / S42.2: torn trailing v4 cert record is tolerated on write
    cbnz x0, 3f
28: // Corrupt/dir -wal-cert: only record cert_bad when on-disk DB is settled (PN_IMAGE == 0 && DB_WAL_TABLE == 0)
    ADDR x9, SYM(g_pending)
    ldr x9, [x9, #PN_IMAGE]
    cbnz x9, 95f
    ldr x9, [x20, #DB_WAL_TABLE]
    cbnz x9, 95f
    mov x9, #1
    str x9, [sp, #104]
    b 80f
29: mov x0, x24
    bl SYM(sys_close)
    b 95f

3:  // 4. Check -wal-cert-head ONLY when WAL is settled on disk (PN_IMAGE == 0 && DB_WAL_TABLE == 0).
    // When g_pending (PN_IMAGE != 0) came from import_jsonl_to_db, on-disk sidecars were already validated before pending_set;
    // when active WAL frames exist (DB_WAL_TABLE != 0), br ignores -wal-cert-head (add_db_wal_cert_head_*).
    ADDR x9, SYM(g_pending)
    ldr x9, [x9, #PN_IMAGE]
    cbnz x9, 80f
    ldr x9, [x20, #DB_WAL_TABLE]
    cbnz x9, 80f
    mov x0, x21
    mov x1, x22
    ADDR x2, w_suf_chead
    bl w_join_suffix
    mov x23, x0
    add x1, sp, #112
    bl SYM(sys_stat)                // follow symlinks on -wal-cert-head
    cmn x0, #E_NOENT
    b.eq 80f                        // absent or dangling symlink -> br treats as absent
    tbnz x0, #63, 95f
    add x9, sp, #112
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #0170000
    cmp w10, #0100000
    b.ne 38f
    mov x0, x23
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #E_ACCES
    b.eq 93f
    tbnz x0, #63, 95f
    mov x24, x0
    add x1, sp, #112
    bl SYM(sys_fstat)
    tbnz x0, #63, 29b
    add x9, sp, #112
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbnz x10, 32f
    mov x0, x24
    bl SYM(sys_close)
    b 38f                           // empty cert-head fails record_size(text) == Some(len)
32: str x10, [sp, #72]
    mov x0, x24
    mov x1, x10
    bl SYM(wal_take)
    tbnz x0, #63, 95f
    ldr x24, [sp, #72]
    mov x1, x24
    bl w_cert_record_size
    cmp x0, x24
    b.eq 80f
38: mov x9, #1
    str x9, [sp, #104]

80: ldr x9, [sp, #88]
    cbz x9, 81f
    mov x0, x19
    bl SYM(history_ready)
    cbnz x0, 95f
81: // If schema has user-added indexes, allow writes ONLY when safe:
    // - tree_mode == 0 (metadata alone): check !DBF_ADDED_ADD_UNSAFE
    // - tree_mode == 2 || 3 (Use::Import): check !DBF_ADDED_FLUSH_UNSAFE && !DBF_ADDED_ADD_UNSAFE (tb_schema_cb guards mutated tables)
    // - CMD_COMMENTS_ADD: check !DBF_ADDED_ADD_UNSAFE
    ldr w9, [x20, #DB_FLAGS]
    tbz w9, #4, 815f                // DBF_ADDED_IDX
    ldr x9, [sp, #96]
    cbz x9, 812f                    // rows of `metadata` alone
    cmp x9, #2
    b.eq 811f
    cmp x9, #3
    b.eq 811f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS_ADD
    b.ne 95f
    b 812f
811: ldr w9, [x20, #DB_FLAGS]
    tbnz w9, #8, 95f                // DBF_ADDED_FLUSH_UNSAFE
812: ldr w9, [x20, #DB_FLAGS]
    tbnz w9, #7, 95f                // DBF_ADDED_ADD_UNSAFE
815: mov x0, x20
    ldr x1, [sp, #96]               // tree_mode
    bl SYM(trees_check)
    cbnz x0, 95f
    ldr x9, [sp, #96]
    cmp x9, #TREES_NOTE
    b.ne 816f
    mov x0, x19
    mov x1, x20
    bl SYM(hurt_decide)
    cbnz x0, 95f
816: ldr x9, [sp, #104]
    cbz x9, 99f
    mov x0, #-2                     // W_CERT_SETTLED_BAD
    b 99f
92: mov x0, #-5                     // W_TREE_DAMAGED
    b 99f
93: mov x0, #-3                     // W_CERT_HEAD_EACCES
    b 99f
94: mov x0, #-4                     // W_BAD_FORMAT_VER
    b 99f
96: mov x0, #-6                     // W_ROWS_BAD
    b 99f
95: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(112 + STAT_STRUCT)
    ret

// w_rebuild_from_jsonl(x0 = SETUP *su, x1 = HOLD *hold, x2 = DB *db_out) -> 0 or NOT_MINE.
// Single-opener recovery: verifies .br_recovery is absent or writable dir, builds fresh schema-19 DB from issues.jsonl,
// commits with KEEP_REBUILT (moving old DB family to .br_recovery), and re-opens clean DB into *db_out.
.p2align 2
w_rebuild_from_jsonl:
    sub sp, sp, #(144 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]   = STR jsonl_raw
    // [sp, #80..95]   = DATE now
    // [sp, #96..111]  = STR pfx
    // [sp, #144..]    = STAT_STRUCT
    mov x19, x0                     // su
    mov x20, x1                     // hold
    mov x21, x2                     // db_out
    cbz x21, 9f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 9f

    // Build <db_parent>/.br_recovery and verify absent or writable directory (read-only)
    ldp x0, x1, [x19, #SU_DB]
    mov x9, x1
1:  cbz x9, 2f
    sub x9, x9, #1
    ldrb w10, [x0, x9]
    CMP_SEP w10
    b.ne 1b
    mov x22, x9
    cbnz x22, 15f
    mov x22, #1
15: add x0, x22, #14
    bl SYM(arena_alloc)
    mov x10, x0
    ldr x1, [x19, #SU_DB]
    mov x11, #0
16: cmp x11, x22
    b.hs 17f
    ldrb w12, [x1, x11]
    strb w12, [x10, x11]
    add x11, x11, #1
    b 16b
17: cmp x22, #1
    b.ne 18f
    ldrb w12, [x10]
    CMP_SEP w12
    b.ne 18f
    mov x22, #0
18: add x11, x10, x22
    mov w12, #SEP
    strb w12, [x11], #1
    b 25f
2:  mov x0, #16
    bl SYM(arena_alloc)
    mov x10, x0
    mov x11, x10
    mov w12, #'.'
    strb w12, [x11], #1
    mov w12, #SEP
    strb w12, [x11], #1
25: ADDR x12, w_rec_dir_name
26: ldrb w9, [x12], #1
    strb w9, [x11], #1
    cbnz w9, 26b
    mov x22, x10
    mov x0, #AT_FDCWD
    mov x1, x22
    add x2, sp, #144
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 4f
    tbnz x0, #63, 9f
    add x9, sp, #144
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w11, w10, #0170000
    cmp w11, #0040000
    b.ne 9f
    bl SYM(sys_geteuid)
    cbz x0, 4f
    add x9, sp, #144
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    tst w10, #0200
    b.eq 9f

4:  ldr x0, [x19, #SU_JSONL]
    add x1, sp, #64                 // &jsonl_raw
    bl SYM(file_map)
    cbnz x0, 9f

    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    cbnz x10, 41f
    add x0, sp, #80
    bl SYM(sys_clock)
    b 42f
41: str x10, [sp, #80]
    str w11, [sp, #88]
    str wzr, [sp, #92]

42: add x0, x19, #SU_PREFIX
    ldr x1, [x19, #SU_DIR]
    add x2, sp, #64
    add x3, sp, #96                 // &pfx
    bl SYM(newdb_bootstrap_prefix)
    cbnz x0, 9f

    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x23, x0                     // fresh_pager
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x24, x0                     // fresh_db
    add x0, sp, #64                 // &jsonl_raw
    add x1, sp, #80                 // &now
    add x2, sp, #96                 // &pfx
    add x3, x19, #SU_JSONL
    mov x4, x23                     // pager_out
    mov x5, x24                     // db_out
    mov x6, #0                      // res_out
    bl SYM(import_build_fresh)
    cbnz x0, 9f

    mov x0, x19
    mov x1, #(HOLD_ADD | HOLD_JSONL)
    mov x2, x20
    bl SYM(hold_take)
    cbnz x0, 9f

    ADDR x9, SYM(g_keep)
    mov x10, #KEEP_REBUILT
    stp x10, xzr, [x9]
    mov x0, x23
    mov x1, x19
    mov x2, x20
    bl SYM(pager_commit)
    mov x24, x0
    ADDR x9, SYM(g_keep)
    stp xzr, xzr, [x9]
    cbnz x24, 9f

    str xzr, [x19, #SU_CACHE]
    str xzr, [x19, #SU_OPENED]
    ldr x0, [x19, #SU_DB]
    mov x1, x21
    bl SYM(db_open)
    cbnz x0, 9f
    mov x0, #0
    b 10f

9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(144 + STAT_STRUCT)
    ret

// w_handle_settled_cert(x0 = SETUP *su, x1 = HOLD *hold, x2 = DB *db_out, x3 = const STR *target_id_or_0)
// -> 0 (rebuilt from JSONL via KEEP_REBUILT & re-opened into db_out) or NOT_MINE (with CTX_FAULT kept for multi-opener failed_write_recovery).
// Matches br v0.7.6 retry_mutation_with_jsonl_recovery:
// - Single-opener commands (create/update/close): rebuilds schema-19 DB via KEEP_REBUILT and continues cleanly.
// - Multi-opener commands (comments add/defer/label add): moves family to .br_recovery, writes fresh DB+WAL+ns+migration-state,
//   and emits exact CONFIG_ERROR (doctordb.rt::failed_write_recovery).
.p2align 2
w_handle_settled_cert:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // su
    mov x20, x1                     // hold
    mov x21, x2                     // db_out
    mov x22, x3                     // target_id_or_0
    bl SYM(line_cmd_id)
    cmp x0, #CMD_CREATE
    b.eq 4f
    cmp x0, #CMD_UPDATE
    b.eq 4f
    cmp x0, #CMD_CLOSE
    b.eq 4f
    cmp x0, #CMD_COMMENTS_ADD
    b.eq 35f
    cmp x0, #CMD_DEFER
    b.eq 35f
    cmp x0, #CMD_LABEL_ADD
    b.ne 9f
35: mov x0, x19
    mov x1, x20
    mov x2, x22
    bl w_failed_write_recovery_cert
    b 9f
4:  mov x0, x19
    mov x1, x20
    mov x2, x21
    bl w_rebuild_from_jsonl
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// w_write_new_file(x0 = const char *path, x1 = const uint8_t *p, x2 = uint64_t n, x3 = uint64_t mode_or_0) -> 0 or -errno
.p2align 2
w_write_new_file:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // path
    mov x20, x1                     // p
    mov x21, x2                     // n
    mov x22, x3                     // mode_or_0
    NUMBER w1, (O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0666
    cbz x22, 1f
    mov x2, x22
1:  bl SYM(sys_open)
    tbnz x0, #63, 9f
    mov x23, x0                     // fd
    cbz x22, 2f
    mov x0, x19
    mov x1, x22
    bl SYM(sys_chmod)
2:  cbz x21, 3f
    mov x0, x23
    mov x1, x20
    mov x2, x21
    bl SYM(write_all)
    tbnz x0, #63, 8f
3:  mov x0, x23
    bl SYM(sys_fsync)
    mov x0, x23
    bl SYM(sys_close)
    mov x0, #0
    b 9f
8:  mov x19, x0
    mov x0, x23
    bl SYM(sys_close)
    mov x0, x19
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// w_first_label_id(x0 = STR *out): extracts first non-flag positional arg after "label add" from g_ctx.CTX_ARGV.
.p2align 2
w_first_label_id:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    stp xzr, xzr, [x19]
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_ARGC]
    ldr x11, [x9, #CTX_ARGV]
    ldr x12, [x9, #CTX_CMD]
    add x12, x12, #2                // skip "label" and "add"
1:  cmp x12, x10
    b.hs 9f
    ldr x13, [x11, x12, lsl #3]
    ldrb w14, [x13]
    cmp w14, #'-'
    b.ne 5f
    add x12, x12, #1
    b 1b
5:  mov x14, #0
6:  ldrb w15, [x13, x14]
    cbz w15, 7f
    add x14, x14, #1
    b 6b
7:  stp x13, x14, [x19]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// w_failed_write_recovery_cert(x0 = SETUP *su, x1 = HOLD *hold, x2 = const STR *target_id_or_0) -> NOT_MINE
// Diagnoses settled -wal-cert / -wal-cert-head error body and delegates recoverable errors to w_failed_write_recovery_body.
.p2align 2
w_failed_write_recovery_cert:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63] = cause_body STR
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldp x0, x1, [x19, #SU_DB]
    add x2, sp, #48
    bl SYM(wal_diagnose_cert_commit)
    cbz x0, 9f
    // Only recoverable damage triggers failed_write_recovery ("WAL file is corrupt..." or "I/O error: Is a directory..."), not EACCES.
    ldp x9, x10, [sp, #48]
    cbz x10, 9f
    ldrb w11, [x9]
    cmp w11, #'W'
    b.eq 1f
    cmp w11, #'I'
    b.ne 9f
    cmp x10, #12
    b.lo 9f
    ldrb w11, [x9, #11]
    cmp w11, #'I'
    b.ne 9f
1:  mov x0, x19
    mov x1, x20
    mov x2, x21
    add x3, sp, #48
    bl w_failed_write_recovery_body
9:  mov x0, #NOT_MINE
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// w_failed_write_recovery_body(x0 = SETUP *su, x1 = HOLD *hold, x2 = const STR *target_id_or_0, x3 = const STR *cause_body) -> NOT_MINE
// Exact port of beads_rattle doctordb.rt::failed_write_recovery + exact br v0.7.6 RecoveryArtifactFingerprint tail
// on multi-opener write commands (comments add, defer, label add).
.p2align 2
w_failed_write_recovery_body:
    sub sp, sp, #(624 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Stack slots:
    //   [sp, #96..111]  cause_body STR
    //   [sp, #112..127] canon_db STR
    //   [sp, #128..143] jsonl_raw STR
    //   [sp, #144..159] now DATE
    //   [sp, #160..175] pfx STR
    //   [sp, #176..191] db_bytes STR
    //   [sp, #192..207] wal_bytes STR
    //   [sp, #208..223] rec_dir STR
    //   [sp, #224..239] base STR
    //   [sp, #240..255] stamp STR
    //   [sp, #256..271] target_id STR (copy or extracted for label add)
    //   [sp, #272..287] outer STR
    //   [sp, #288..303] inner STR
    //   [sp, #304..319] quoted_outer STR
    //   [sp, #320..335] ctx_json STR
    //   [sp, #336..343] keys[1]
    //   [sp, #344..383] ns_use[40]
    //   [sp, #384..391] saved_out_len
    //   [sp, #392..399] cmd_id
    //   [sp, #400..407] shm_sz
    //   [sp, #408..423] staging STR
    //   [sp, #424..455] sha_raw[32]
    //   [sp, #456..519] exp_hex[64]
    //   [sp, #520..583] found_hex[64]
    //   [sp, #624..]    STAT_STRUCT
    mov x19, x0                     // su
    mov x20, x1                     // hold
    mov x21, x2                     // target_id_or_0
    stp xzr, xzr, [sp, #96]         // cause_body STR (0,0 = unwrapped add_db_odd_key mode)
    cbz x3, 10f
    ldp x9, x10, [x3]
    stp x9, x10, [sp, #96]          // cause_body STR
    cbz x10, .Lfwr_nm
10:

    // 0. Must have regular SU_DB and regular SU_JSONL
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, .Lfwr_nm
    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_DB]
    add x2, sp, #624
    bl SYM(sys_statat)
    tbnz x0, #63, .Lfwr_nm
    add x9, sp, #624
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #0170000
    cmp w10, #0100000
    b.ne .Lfwr_nm
    ldr x0, [x19, #SU_JSONL]
    add x1, sp, #624
    bl SYM(sys_stat)
    tbnz x0, #63, .Lfwr_nm
    add x9, sp, #624
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #0170000
    cmp w10, #0100000
    b.ne .Lfwr_nm

    // 2. Canonicalize DB path & resolve target_id for command
    bl SYM(line_cmd_id)
    str x0, [sp, #392]
    stp xzr, xzr, [sp, #256]
    cmp x0, #CMD_COMMENTS_ADD
    b.ne 21f
    cbz x21, 22f
    ldp x9, x10, [x21]
    stp x9, x10, [sp, #256]
    b 22f
21: cmp x0, #CMD_LABEL_ADD
    b.ne 22f
    add x0, sp, #256
    bl w_first_label_id
22: ldr x0, [x19, #SU_DB]
    add x1, sp, #112                // &canon_db
    bl SYM(path_real)
    cbnz x0, .Lfwr_nm

    // 3. Read issues.jsonl and build fresh schema-19 DB + uncheckpointed WAL in memory BEFORE moving anything!
    ldr x0, [x19, #SU_JSONL]
    add x1, sp, #128                // &jsonl_raw
    bl SYM(file_map)
    cbnz x0, .Lfwr_nm
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    cbnz x10, 31f
    add x0, sp, #144
    bl SYM(sys_clock)
    b 32f
31: str x10, [sp, #144]
    str w11, [sp, #152]
    str wzr, [sp, #156]
32: add x0, x19, #SU_PREFIX
    ldr x1, [x19, #SU_DIR]
    add x2, sp, #128
    add x3, sp, #160                // &pfx
    bl SYM(newdb_bootstrap_prefix)
    cbnz x0, .Lfwr_nm
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x22, x0                     // fresh_pager
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x23, x0                     // fresh_db
    add x0, sp, #128
    add x1, sp, #144
    add x2, sp, #160
    add x3, x19, #SU_JSONL
    mov x4, x22
    mov x5, x23
    mov x6, #0
    bl SYM(import_build_fresh)
    cbnz x0, .Lfwr_nm
    mov x0, x22
    add x1, sp, #176                // &db_bytes
    bl SYM(commit_pager_bytes)
    cbnz x0, .Lfwr_nm
    ldp x0, x1, [sp, #176]
    ldr w2, [sp, #144]              // salt1 = now.sec & 0xffffffff
    ldr w3, [sp, #152]              // salt2 = now.nsec
    add x4, sp, #192                // &wal_bytes
    bl SYM(wal_build_of_pages)
    cbnz x0, .Lfwr_nm

    // 3b. Snapshot original <canon_db>-shm sha256 + size BEFORE moving family (exact br expected fingerprint!)
    mov x9, #32768
    str x9, [sp, #400]              // default shm_sz = 32768
    ldp x0, x1, [sp, #112]
    ADDR x2, w_suf_shm
    bl w_join_suffix
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 35f
    mov x24, x0                     // shm fd
    add x1, sp, #624
    bl SYM(sys_fstat)
    tbnz x0, #63, 34f
    add x9, sp, #624
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #0170000
    cmp w10, #0100000
    b.ne 34f
    ldr x25, [x9, #STAT_SIZE_OFF]
    cbz x25, 34f
    mov x0, x24
    mov x1, x25
    bl SYM(wal_take)                // reads & closes fd
    tbnz x0, #63, 35f
    str x25, [sp, #400]             // exact shm_sz
    mov x1, x25
    add x2, sp, #424
    bl SYM(sha256)
    add x0, sp, #424
    add x1, sp, #456                // exp_hex[64]
    bl SYM(hex32)
    b 36f
34: mov x0, x24
    bl SYM(sys_close)
35: // No existing regular -shm -> fallback exp_hex = sha256(db_bytes)
    ldp x0, x1, [sp, #176]
    add x2, sp, #424
    bl SYM(sha256)
    add x0, sp, #424
    add x1, sp, #456
    bl SYM(hex32)
36: // found_hex = sha256(wal_bytes)
    ldp x0, x1, [sp, #192]
    add x2, sp, #424
    bl SYM(sha256)
    add x0, sp, #424
    add x1, sp, #520                // found_hex[64]
    bl SYM(hex32)

    // 4. Acquire HOLD_JSONL (matching br's recover_database_from_jsonl) and move old DB family to .br_recovery/<base><suf>.<stamp>.bak
    mov x0, x19
    mov x1, #(HOLD_ADD | HOLD_JSONL)
    mov x2, x20
    bl SYM(hold_take)
    cbnz x0, .Lfwr_nm
    ldp x0, x1, [sp, #112]          // canon_db
    add x2, sp, #208                // &rec_dir
    add x3, sp, #224                // &base
    add x4, sp, #240                // &stamp
    bl SYM(commit_move_family)
    cbnz x0, .Lfwr_nm
    bl SYM(mend_clear)              // old DB is gone; prevent mend_settle from re-opening the recovered uncheckpointed DB

    // 5. Write fresh <canon_db> (0600), -wal, -fsqlite-ns-gate (0600), -fsqlite-ns-use (0600), .fsqlite-migration-state
    ldr x0, [sp, #112]
    ldp x1, x2, [sp, #176]
    mov x3, #0600
    bl w_write_new_file
    cbnz x0, 6f
    ldp x0, x1, [sp, #112]
    ADDR x2, w_suf_wal
    bl w_join_suffix
    ldp x1, x2, [sp, #192]
    mov x3, #0
    bl w_write_new_file
    cbnz x0, 6f
    ldp x0, x1, [sp, #112]
    ADDR x2, w_suf_ns_gate
    bl w_join_suffix
    mov x1, #0
    mov x2, #0
    mov x3, #0600
    bl w_write_new_file
    cbnz x0, 6f
    // Build 40-byte ns_use from stat(canon_db)
    ldr x0, [sp, #112]
    add x1, sp, #624
    bl SYM(sys_stat)
    cbnz x0, 6f
    add x24, sp, #344
    stp xzr, xzr, [x24, #0]
    stp xzr, xzr, [x24, #16]
    str xzr, [x24, #32]
    ADDR x9, w_fwr_ns_head
    ldr x10, [x9]
    ldrh w11, [x9, #8]
    str x10, [x24, #0]
    strh w11, [x24, #8]
    add x9, sp, #624
#ifdef OS_MAC
    ldrsw x12, [x9, #0]             // st_dev
#else
    ldr x12, [x9, #0]
#endif
    ldr x10, [x9, #STAT_INO_OFF]
    rev x12, x12
    rev x10, x10
    add x11, x24, #10
    str x12, [x11, #0]
    str x10, [x11, #8]
    ldp x0, x1, [sp, #112]
    ADDR x2, w_suf_ns_use
    bl w_join_suffix
    add x1, sp, #344
    mov x2, #40
    mov x3, #0600
    bl w_write_new_file
    // Write .fsqlite-migration-state
    ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]
    ADDR x0, w_fwr_mig1
    mov x1, #w_fwr_mig1_len
    bl SYM(out_bytes)
    ldr x0, [sp, #144]
    bl SYM(out_u64)
    ADDR x0, w_fwr_mig2
    mov x1, #w_fwr_mig2_len
    bl SYM(out_bytes)
    mov x0, x25
    add x1, sp, #272                // temp STR for mig json
    bl SYM(out_taken)
    ldp x0, x1, [sp, #112]
    ADDR x2, w_suf_mig
    bl w_join_suffix
    ldp x1, x2, [sp, #272]
    mov x3, #0
    bl w_write_new_file

6:  // 6. Emit exact CONFIG_ERROR with wrapper_context + RecoveryArtifactFingerprint + fault_keep!
    ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]
    str x25, [sp, #384]             // saved_out_len

    // Build outer STR:
    //   wrapped (cause_body.n > 0): "automatic database recovery failed after <cmd> write [for issue '<id>']; original write error: Database error: <cause_body>"
    //   unwrapped (cause_body.n == 0, add_db_odd_key): "Automatic database recovery failed (...); original database restore from '<rec_dir>' also failed"
    ldr x9, [sp, #104]
    cbnz x9, 60f
    ADDR x0, w_fwr_i1
    mov x1, #w_fwr_i1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #208]          // rec_dir
    bl SYM(out_bytes)
    ADDR x0, w_fwr_i2
    mov x1, #13                     // "' also failed"
    bl SYM(out_bytes)
    ldr x0, [sp, #384]
    add x1, sp, #272                // &outer
    bl SYM(out_taken)
    b 65f
60: ADDR x0, w_fwr_o1
    mov x1, #w_fwr_o1_len
    bl SYM(out_bytes)
    ldr x9, [sp, #392]
    cmp x9, #CMD_COMMENTS_ADD
    b.eq 61f
    cmp x9, #CMD_LABEL_ADD
    b.eq 62f
    ADDR x0, w_fwr_lbl_def
    mov x1, #w_fwr_lbl_def_len
    b 63f
61: ADDR x0, w_fwr_lbl_add
    mov x1, #w_fwr_lbl_add_len
    b 63f
62: ADDR x0, w_fwr_lbl_lab
    mov x1, #w_fwr_lbl_lab_len
63: bl SYM(out_bytes)
    ADDR x0, w_fwr_o2
    mov x1, #w_fwr_o2_len
    bl SYM(out_bytes)
    ldr x9, [sp, #264]              // target_id.n
    cbz x9, 64f
    ADDR x0, w_fwr_o_id1
    mov x1, #w_fwr_o_id1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #256]
    bl SYM(out_bytes)
    ADDR x0, w_fwr_o_id2
    mov x1, #w_fwr_o_id2_len
    bl SYM(out_bytes)
64: ADDR x0, w_fwr_o3
    mov x1, #w_fwr_o3_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #96]           // cause_body
    bl SYM(out_bytes)
    ldr x0, [sp, #384]
    add x1, sp, #272                // &outer
    bl SYM(out_taken)

65: // Build staging path STR = <rec_dir>/.<base>-shm.<stamp>.bak.restore-staging.<pid>-<stamp>.2.bak
    ldp x0, x1, [sp, #208]
    bl SYM(out_bytes)
    ADDR x0, w_fwr_i3
    mov x1, #w_fwr_i3_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #224]
    bl SYM(out_bytes)
    ADDR x0, w_fwr_i4
    mov x1, #w_fwr_i4_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #240]
    bl SYM(out_bytes)
    ADDR x0, w_fwr_i5
    mov x1, #w_fwr_i5_len
    bl SYM(out_bytes)
    bl SYM(sys_getpid)
    bl SYM(out_u64)
    ADDR x0, w_fwr_i6
    mov x1, #w_fwr_i6_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #240]
    bl SYM(out_bytes)
    ADDR x0, w_fwr_i7_end
    mov x1, #w_fwr_i7_end_len
    bl SYM(out_bytes)
    ldr x0, [sp, #384]
    add x1, sp, #408                // &staging
    bl SYM(out_taken)

    // Build inner STR with exact RecoveryArtifactFingerprint tail
    ldr x9, [sp, #104]
    cbnz x9, 66f
    ADDR x0, w_fwr_i2
    add x0, x0, #15                 // "Refusing database-family restore because claimed recovery backup '"
    mov x9, #w_fwr_i2_len
    sub x1, x9, #15
    bl SYM(out_bytes)
    b 67f
66: ADDR x0, w_fwr_i1
    mov x1, #w_fwr_i1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #208]          // rec_dir
    bl SYM(out_bytes)
    ADDR x0, w_fwr_i2
    mov x1, #w_fwr_i2_len
    bl SYM(out_bytes)
67: ldp x0, x1, [sp, #408]          // staging
    bl SYM(out_bytes)
    ADDR x0, w_fwr_i7
    mov x1, #w_fwr_i7_len
    add x0, x0, #6                  // skip ".2.bak" (already in staging)
    sub x1, x1, #6
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #408]          // staging
    bl SYM(out_bytes)
    ADDR x0, w_fwr_i8
    mov x1, #w_fwr_i8_len
    bl SYM(out_bytes)
    ldr x0, [sp, #400]              // shm_sz
    bl SYM(out_u64)
    ADDR x0, w_fwr_i9
    mov x1, #w_fwr_i9_len
    bl SYM(out_bytes)
    add x0, sp, #456                // exp_hex[64]
    mov x1, #64
    bl SYM(out_bytes)
    ADDR x0, w_fwr_i10
    mov x1, #w_fwr_i10_len
    bl SYM(out_bytes)
    ldr x0, [sp, #400]              // shm_sz
    bl SYM(out_u64)
    ADDR x0, w_fwr_i9
    mov x1, #w_fwr_i9_len
    bl SYM(out_bytes)
    add x0, sp, #520                // found_hex[64]
    mov x1, #64
    bl SYM(out_bytes)
    ADDR x0, w_fwr_i11
    mov x1, #w_fwr_i11_len
    bl SYM(out_bytes)
    ldr x0, [sp, #384]
    add x1, sp, #288                // &inner
    bl SYM(out_taken)

    // Build wrapper_context JSON & emit via error_put + fault_keep
    ldp x0, x1, [sp, #272]          // outer
    add x2, sp, #304                // &quoted_outer
    bl SYM(err_jtext)
    ADDR x9, w_fwr_k_wctx
    str x9, [sp, #336]
    add x0, sp, #336
    add x1, sp, #304
    mov x2, #1
    add x3, sp, #320                // &ctx_json
    bl SYM(err_ctx_object)
    mov x0, #48
    bl SYM(arena_alloc)
    mov x26, x0
    ldp x9, x10, [sp, #272]
    stp x9, x10, [x26, #0]
    ADDR x9, w_fwr_sep
    mov x10, #w_fwr_sep_len
    stp x9, x10, [x26, #16]
    ldp x9, x10, [sp, #288]
    stp x9, x10, [x26, #32]
    ADDR x0, w_fwr_code_cfg
    mov x1, x26
    mov x2, #3
    mov x3, #0
    add x4, sp, #320
    bl SYM(error_put)
    cmp x0, #0
    b.le .Lfwr_nm
    ldr x1, [sp, #384]
    bl SYM(fault_keep)

.Lfwr_nm:
    mov x0, #NOT_MINE
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(624 + STAT_STRUCT)
    ret

// w_precheck_ready(x0 = SETUP *su) -> NOT_MINE, before any lock, if a certificate beside the settled database is damaged and this command isn't one
// that mends it (create, update, close). Else 0: whatever else is wrong with the database is looked at, and said, under the locks.
.p2align 2
w_precheck_ready:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x1, [x19, #SU_OPENED]
    cbz x1, 8f
    mov x3, #1
    mov x0, x19
    ldr x1, [x19, #SU_OPENED]
    mov x2, #0
    bl w_db_ready
    cmn x0, #2                      // W_CERT_SETTLED_BAD?
    b.ne 8f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_Q                  // br says what is wrong with it, under its locks, and so does this port
    b.eq 8f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 9f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_CREATE
    b.eq 8f
    cmp x0, #CMD_UPDATE
    b.eq 8f
    cmp x0, #CMD_CLOSE
    b.eq 8f
    cmp x0, #CMD_COMMENTS_ADD
    b.eq 8f
    cmp x0, #CMD_DEFER
    b.eq 8f
    cmp x0, #CMD_LABEL_ADD
    b.eq 8f
9:  mov x0, #NOT_MINE
    b 10f
8:  mov x0, #0
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// w_cert_dangling_ok(x0 = const char *path) -> 1 if path is absent OR a dangling symlink whose target parent dir is writable, else 0.
// Matches store.rt::is_cert_open (br opens -wal-cert with O_CREAT following symlinks).
.p2align 2
w_cert_dangling_ok:
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // path
    mov x0, #AT_FDCWD
    mov x1, x19
    add x2, sp, #64
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 7f                         // truly absent -> OK
    tbnz x0, #63, 8f
    add x9, sp, #64
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #0170000
    cmp w10, #0120000               // S_IFLNK
    b.ne 8f
    mov x0, #4096
    bl SYM(arena_alloc)
    mov x20, x0                     // tgt buf
    mov x0, x19
    mov x1, x20
    mov x2, #4095
    bl SYM(sys_readlink)
    cmp x0, #0
    b.le 8f
    cmp x0, #4095
    b.hs 8f
    mov x21, x0                     // tgt_len
    strb wzr, [x20, x21]
    // Resolve relative to path's parent if tgt[0] != '/'
    ldrb w9, [x20]
    CMP_ABS x20, w9
    b.eq 2f
    // Find last '/' in x19
    mov x10, #0
    mov x11, #-1
1:  ldrb w12, [x19, x10]
    cbz w12, 11f
    CMP_SEP w12
    csel x11, x10, x11, eq
    add x10, x10, #1
    b 1b
11: cmn x11, #1
    b.eq 2f                         // no '/' in path -> relative to "."
    add x22, x11, #1                // prefix_len (includes '/')
    add x0, x22, x21
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x12, x0
    // Copy prefix[0..x22)
    mov x10, #0
12: cmp x10, x22
    b.hs 13f
    ldrb w9, [x19, x10]
    strb w9, [x12, x10]
    add x10, x10, #1
    b 12b
13: // Copy tgt[0..x21] (including NUL)
    mov x10, #0
14: cmp x10, x21
    b.hi 15f
    ldrb w9, [x20, x10]
    add x11, x22, x10
    strb w9, [x12, x11]
    add x10, x10, #1
    b 14b
15: mov x20, x12                    // resolved
    add x21, x22, x21               // resolved_len
2:  // Extract parent directory of resolved (x20, len x21)
    mov x10, x21
21: cbz x10, 22f
    sub x10, x10, #1
    ldrb w9, [x20, x10]
    CMP_SEP w9
    b.ne 21b
    cbz x10, 23f                    // parent is "/"
    mov x22, x10                    // save parent_len across arena_alloc
    add x0, x22, #1
    bl SYM(arena_alloc)
    mov x19, x0
    mov x11, #0
211: cmp x11, x22
    b.hs 212f
    ldrb w9, [x20, x11]
    strb w9, [x19, x11]
    add x11, x11, #1
    b 211b
212: strb wzr, [x19, x22]
    b 3f
22: mov x0, #2
    bl SYM(arena_alloc)
    mov x19, x0
    mov w9, #'.'
    strb w9, [x19, #0]
    strb wzr, [x19, #1]
    b 3f
23: mov x0, #2
    bl SYM(arena_alloc)
    mov x19, x0
    mov w9, #SEP
    strb w9, [x19, #0]
    strb wzr, [x19, #1]
3:  // stat(parent): must be S_IFDIR and writable by euid
    mov x0, x19
    add x1, sp, #64
    bl SYM(sys_stat)
    tbnz x0, #63, 8f
    add x9, sp, #64
#ifdef OS_MAC
    ldrh w20, [x9, #STAT_MODE_OFF]
#else
    ldr w20, [x9, #STAT_MODE_OFF]
#endif
    and w10, w20, #0170000
    cmp w10, #0040000               // S_IFDIR
    b.ne 8f
    bl SYM(sys_geteuid)
    cbz x0, 7f
    tst w20, #0200                  // S_IWUSR
    b.eq 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret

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
    tbnz w9, #2, 6f                 // a wisp: it isn't in the file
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

// w_check_nodb_db(x0 = SETUP *setup, x1 = uint64_t is_locked) -> 0 if --no-db may proceed beside SU_DB, else NOT_MINE.
// Even with --no-db, br requires an existing beads.db to be writable (O_RDWR, S12.11/write.rt).
// If SU_DB is absent or does not start with "SQLite format 3\0", br ignores its contents.
// If it is a SQLite DB, verify:
//   - FSQLITE_TRUSTED_UNIX_DATABASE / FSQLITE_TRUSTED_UNIX_GID are unset (store.rt::is_shared)
//   - beads.db has nlink == 1
//   - .br-db-openers-<hash>.lock (if present) is S_IFREG, O_RDWR|O_NOFOLLOW openable, and LOCK_SH-lockable (nlink not restricted; .transition.lock & -wal-cert* ignored)
//   - db_open succeeds (wal.S validates -journal, -fsqlite-ns-*, -shm, -wal), sqlite_sequence root is sound,
//     and idx_metadata_key has no sync_merge_pending_v1/v2 (matching br's indexed pending check; phantom-empty OK, 0x00 fails).
.p2align 2
w_check_nodb_db:
    sub sp, sp, #(128 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]   = 16-byte header buf / STR real_db
    // [sp, #80..95]   = STR opener_path
    // [sp, #96..103]  = is_locked (0 or 1)
    // [sp, #104..111] = read_n
    // [sp, #128..]    = STAT_STRUCT
    mov x19, x0                     // setup
    str x1, [sp, #96]               // is_locked

    // Reject FSQLITE_TRUSTED_UNIX_DATABASE / FSQLITE_TRUSTED_UNIX_GID (store.rt::is_shared)
    ADDR x0, w_env_tdb
    bl SYM(env_find)
    cbnz x0, 95f
    ADDR x0, w_env_tgid
    bl SYM(env_find)
    cbnz x0, 95f

    ldr x0, [x19, #SU_DB]
    cbz x0, 80f
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #E_NOENT
    b.eq 80f                        // DB absent -> ok
    tbnz x0, #63, 95f               // read-only / symlink / error -> NOT_MINE
    mov x20, x0                     // fd
    add x1, sp, #64
    mov x2, #16
    bl SYM(sys_read)
    str x0, [sp, #104]
    mov x0, x20
    add x1, sp, #128
    bl SYM(sys_fstat)
    mov x21, x0
    mov x0, x20
    bl SYM(sys_close)
    cbnz x21, 95f
    ldr x9, [sp, #104]
    tbnz x9, #63, 95f
    cmp x9, #16
    b.lo 80f                        // < 16 bytes -> not a SQLite DB, br ignores it
    add x0, sp, #64
    ADDR x1, w_sqlite_magic
    mov x2, #16
    bl SYM(k_equal)
    cbz x0, 80f                     // not SQLite magic -> br ignores it

    add x0, sp, #128                // a database with a second name: `br` refuses it
    bl w_has_one_link
    cbnz x0, 1f
    ldp x0, x1, [x19, #SU_DB]
    bl SYM(recover_ours)
    cbz x0, 945f
1:

    // Check .br-db-openers-<hash>.lock (write.rt::is_opener_shut(name, false)):
    // absent is fine; if present, must be S_IFREG (not symlink/dir/FIFO), O_RDWR|O_NOFOLLOW openable, and LOCK_SH-lockable (hard link allowed).
    ldr x0, [x19, #SU_DB]
    add x1, sp, #64                 // real_db
    bl SYM(path_real)
    cbnz x0, 945f
    add x0, sp, #64
    add x1, sp, #80                 // opener_path
    bl SYM(lease_path)
    cbnz x0, 945f
    mov x0, #AT_FDCWD
    ldr x1, [sp, #80]
    add x2, sp, #128
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 20f
    tbnz x0, #63, 945f
    add x9, sp, #128
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w11, w10, #0170000
    cmp w11, #0100000               // must be S_IFREG
    b.ne 945f
    ldr x0, [sp, #80]
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 945f
    mov x20, x0                     // opener fd
    mov x1, #(LOCK_SH | LOCK_NB)
    bl SYM(sys_flock)
    mov x21, x0
    mov x0, x20
    bl SYM(sys_close)
    tbnz x21, #63, 945f

20: // It IS a SQLite DB: open and check sqlite_sequence + indexed pending sync-merge state
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    ldr x0, [x19, #SU_DB]
    mov x1, x20
    bl SYM(db_open)
    cbnz x0, 945f
    mov x0, x20                     // `br` opens sqlite_sequence during schema reload
    ldr w1, [x20, #DB_ROOT_SEQUENCE]
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, 945f
    // Check 0x00 root pages on metadata / idx_metadata_key -> OpenRead failed (conflict.rt:1199)
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_METADATA]
    bl SYM(damage_is_zero_page)
    cbnz x0, 945f
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_IDX_METADATA_KEY]
    bl SYM(damage_is_zero_page)
    cbnz x0, 945f
    // Phantom-empty idx_metadata_key (e.g. 0xff) -> 0 pending rows (dmgr_phantom_both_meta_nodb_add_text)
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_IDX_METADATA_KEY]
    bl SYM(damage_is_phantom_empty)
    cbnz x0, 80f
    // Seek sync_merge_pending_v2 and sync_merge_pending_v1 via idx_metadata_key (matching br's indexed query;
    // tolerates damaged `metadata` table when neither pending key exists in idx_metadata_key!)
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_IDX_METADATA_KEY]
    ADDR x2, w_sync_pend2
    mov x3, #21
    ADDR x4, w_has_row_cb
    mov x5, #0
    bl SYM(index_seek)
    cbnz x0, 945f
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_IDX_METADATA_KEY]
    ADDR x2, w_sync_pend1
    mov x3, #21
    ADDR x4, w_has_row_cb
    mov x5, #0
    bl SYM(index_seek)
    cbnz x0, 945f
80: mov x0, #0
    b 99f
945: mov x0, x19
    ldr x1, [sp, #96]               // 0 -> DMG_NO_DB (2); 1 -> DMG_NO_DB | DMG_LOCKED (3)
    orr x1, x1, #2
    bl SYM(damage_open_failed)
95: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(128 + STAT_STRUCT)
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

// uint64_t import_locks(const SETUP *): HOLD_* of an import before a command: that of issues.jsonl itself only where there is an issues.jsonl
// and no database that this version of `br` can use as it is; an empty beads.db is one
FN(import_locks)
    sub sp, sp, #(32 + DB_SIZE + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 1f                      // no issues.jsonl: br creates empty DB without locking .br-jsonl-write
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 15f
    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_DB]
    add x2, sp, #(32 + DB_SIZE)
    bl SYM(sys_statat)
    tbnz x0, #63, 15f
    add x9, sp, #(32 + DB_SIZE)
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #0170000
    cmp w10, #0100000
    b.ne 15f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbz x10, 1f                     // an empty one gets its tables in its place, and only an export locks issues.jsonl
15: ldr x0, [x19, #SU_DB]
    add x1, sp, #32
    mov x2, #0
    bl SYM(db_open_image)
    mov x9, #(HOLD_ALL_WRITE | HOLD_OPENERS_TRY)
    mov x10, #(HOLD_TWO | HOLD_OPENERS_EX | HOLD_OPENERS_TRY)
    cmp x0, #0
    csel x0, x10, x9, eq
    b 2f
1:  mov x0, #(HOLD_TWO | HOLD_OPENERS_EX | HOLD_OPENERS_TRY)
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + DB_SIZE + STAT_STRUCT)
    ret
END(import_locks)

// w_has_orphan(x0 = const SETUP *su): 1 if any of the 8 sidecars in w_beside exists via lstat, else 0.
w_has_orphan:
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ADDR x20, w_beside
1:  ldr x2, [x20], #8
    cbz x2, 8f
    ldp x0, x1, [x19, #SU_DB]
    bl w_join_suffix
    mov x1, x0
    mov x0, #AT_FDCWD
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 1b
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret

// void write_prep_orphan_rebuild(const SETUP *setup):
// Sets g_keep = KEEP_REBUILT when !SU_HAS_DB && SU_HAS_JSONL and any orphan sidecar exists (for cmd_sync rebuilds).
FN(write_prep_orphan_rebuild)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr w9, [x19, #SU_HAS_DB]
    cbnz w9, 9f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 9f
    mov x0, x19
    bl w_has_orphan
    cbz x0, 9f
    ADDR x9, SYM(g_keep)
    mov x10, #KEEP_REBUILT
    str x10, [x9]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(write_prep_orphan_rebuild)

// int64_t write_orphans_refused(SETUP *setup): before a command that makes a database where none is takes its locks: 0, or NOT_MINE where br refuses, since what
// lies beside the missing one may hold unsaved work. br's error is kept then
FN(write_orphans_refused)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr w9, [x19, #SU_HAS_DB]
    cbnz w9, 8f
    bl w_check_orphans_ok
    cbz x0, 8f
    bl SYM(line_cmd_id)
    mov x1, x0
    mov x0, x19
    ADDR x9, SYM(g_ctx)
    ldr x2, [x9, #CTX_FLAGS]
    mov x3, #(16 | 512)             // as behind write_makes_db, and it opens the storage
    bl SYM(file_setup_fault)
    mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(write_orphans_refused)

// int64_t write_orphans_aside(const SETUP *setup): commit.S asks before its first change. Where no database is, but files of the engine are, they go to
// .br_recovery: with a JSONL file together with the commit (KEEP_REBUILT), without one at once. 0, or -1 if they can't
FN(write_orphans_aside)
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x9, SYM(g_keep)
    ldr x9, [x9]
    cbnz x9, 8f                     // the command has said what becomes of them
    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_DB]
    add x2, sp, #32
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.ne 8f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbnz w9, 1f
    mov x0, x19
    bl SYM(file_quarantine_orphans)
    b 9f
1:  mov x0, x19
    bl w_has_orphan
    cbz x0, 8f
    ADDR x9, SYM(g_keep)
    mov x10, #KEEP_REBUILT
    str x10, [x9]
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret
END(write_orphans_aside)

// int64_t write_stage_rebuilt_db(const SETUP *setup, const char *dst_path):
// Builds an empty schema-19 SQLite DB in memory (matching br's fresh DB before JSONL import)
// and writes it to dst_path (mode 0600) via commit_write_file (used for .br_recovery/<db>.<stamp>.rebuild-failed
// on transition-lock failures). Returns 0 on success, -1 on any failure (never touches live DB or JSONL).
FN(write_stage_rebuilt_db)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x1                     // dst_path
    cbz x19, 9f
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x20, x0                     // pager
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // db
    mov x0, x20
    mov x1, x21
    bl SYM(newdb_empty)
    cbnz x0, 9f
    mov x0, x20                     // pager
    mov x1, x19                     // dst_path
    mov x2, #0600
    bl SYM(commit_write_file)
    cbnz x0, 9f
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(write_stage_rebuilt_db)

// int64_t write_make_empty_db(SETUP *setup):
// Builds and commits an empty cookie-61 schema-19 DB under HOLD_TWO | HOLD_OPENERS_EX (+ .sync.lock if write),
// matching br's open_storage_with_cli before non-regular JSONL failure. Returns 0 ok, -1 err.
FN(write_make_empty_db)
    sub sp, sp, #(48 + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // setup
    mov x0, x19
    bl w_check_orphans_ok
    cbnz x0, 9f
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x20, x0                     // PAGER *
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x1, x0                      // DB *
    mov x21, x0
    mov x0, x20
    bl SYM(newdb_fresh)
    cbnz x0, 9f
    mov x0, x19
    mov x1, #(HOLD_TWO | HOLD_OPENERS_EX)
    add x2, sp, #48
    bl SYM(hold_take)
    cbnz x0, 9f
    mov x0, x19
    bl SYM(file_quarantine_orphans)
    cbnz x0, 8f
    mov x0, x20
    mov x1, x19
    add x2, sp, #48
    bl SYM(pager_commit)
    cbnz x0, 8f
    // For write commands, br also touches .sync.lock before validating issues.jsonl
    bl SYM(line_cmd_id)
    bl SYM(setup_cmd_is_write)
    cbz x0, 7f
    mov x0, x19
    add x1, sp, #48
    bl SYM(sync_lock)
7:  add x0, sp, #48
    bl SYM(hold_drop)
    mov x0, #0
    b 10f
8:  add x0, sp, #48
    bl SYM(hold_drop)
9:  mov x0, #-1
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + H_SIZE)
    ret
END(write_make_empty_db)

// w_prep_orphan_commit(x0 = const SETUP *su):
// Right before pager_commit / commit_export for a pending newly-created DB (PN_IMAGE != 0 && PN_HAD == 0):
// - If SU_HAS_JSONL != 0 and any orphan sidecar exists: sets g_keep = KEEP_REBUILT so commit.S moves all orphans to .br_recovery/*.bak.
// - If SU_HAS_JSONL == 0: calls file_quarantine_orphans(su) to move readable regular orphans to .br_recovery/*.orphaned-sidecar.
// Returns 0 ok, -1 to abort before touching disk.
w_prep_orphan_commit:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x9, SYM(g_pending)
    ldr x10, [x9, #PN_IMAGE]
    cbz x10, 8f
    ldr x10, [x9, #PN_HAD]
    cbnz x10, 8f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 2f
    mov x0, x19
    bl w_has_orphan
    cbz x0, 8f
    ADDR x9, SYM(g_keep)
    mov x10, #KEEP_REBUILT
    str x10, [x9]
    b 8f
2:  mov x0, x19
    bl SYM(file_quarantine_orphans)
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// w_check_orphans_ok(x0 = const SETUP *su):
// Verifies missing-DB orphan sidecars are safe to quarantine/rebuild (0 ok, -1 reject to NOT_MINE).
w_check_orphans_ok:
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // su
    ldr w21, [x19, #SU_HAS_JSONL]
    ADDR x20, w_beside
    mov x22, #0                     // idx 0=-wal, 1=-shm, 2=-journal, 3=-cert, 4=-chead, 5=-gate, 6=-use, 7=.mig
1:  ldr x2, [x20], #8
    cbz x2, 8f
    ldp x0, x1, [x19, #SU_DB]
    bl w_join_suffix
    str x0, [sp, #48]               // save sidecar path
    mov x1, x0
    mov x0, #AT_FDCWD
    add x2, sp, #64
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 7f
    tbnz x0, #63, 9f
    cmp x22, #7                     // .fsqlite-migration-state
    b.ne 2f
    cbz w21, 7f                     // without JSONL, any .fsqlite-migration-state is tolerated
2:  add x9, sp, #64
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
    ldrh w11, [x9, #STAT_LINKS_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
    ldr w11, [x9, #STAT_LINKS_OFF]
#endif
    and w12, w10, #0170000
    cmp w12, #0100000               // S_IFREG
    b.eq 3f
    // Non-regular: -wal (0) and -journal (2) always rejected; others allowed ONLY when has_jsonl != 0
    cbz x22, 9f
    cmp x22, #2
    b.eq 9f
    cbnz w21, 7f
    // without one, `br` takes a -shm symlink (dead or writable reg), a -wal-cert symlink, and a dead -wal-cert-head symlink
    cmp w12, #0120000               // S_IFLNK
    b.ne 9f
    cmp x22, #1                     // -shm
    b.eq 25f
    cmp x22, #3
    b.eq 7f
    cmp x22, #4
    b.ne 9f
    ldr x0, [sp, #48]
    add x1, sp, #64
    bl SYM(sys_stat)
    cmn x0, #E_NOENT
    b.eq 7f
    b 9f
25: bl SYM(open_refused_disposition)
    cmp x0, #1                      // RF_DISP_REFUSE: br writes through -shm symlink on first DB creation -> NOT_MINE
    b.eq 9f
    ldr x0, [sp, #48]
    add x1, sp, #64
    bl SYM(sys_stat)
    cmn x0, #E_NOENT
    b.eq 7f
    tbnz x0, #63, 9f
    add x9, sp, #64
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w11, w10, #0170000
    cmp w11, #0100000               // S_IFREG
    b.ne 9f
    and w11, w10, #0600
    cmp w11, #0600
    b.ne 9f
    b 7f
3:  ldr x12, [x9, #STAT_SIZE_OFF]
    cbnz x22, 4f
    // -wal: nlink==1 && size<=32
    cmp x11, #1
    b.ne 9f
    cmp x12, #32
    b.hi 9f
    b 5f
4:  cmp x22, #2
    b.ne 5f
    // -journal: size==0
    cbnz x12, 9f
5:  ldr x0, [sp, #48]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    bl SYM(sys_close)
7:  add x22, x22, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret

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
    ADDR x9, SYM(g_commit_busy)
    ldr x9, [x9]
    cbnz x9, 8f                     // the command has waited for that writer already, and says so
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
    mov x0, x19
    bl w_prep_orphan_commit
    cbnz x0, 6f
    bl SYM(unread_over)
    add x0, sp, #(32 + H_SIZE + DB_SIZE)
    mov x1, x19
    add x2, sp, #32
    bl SYM(pager_commit)
    cbz x0, 7f
    ADDR x9, SYM(g_keep)
    str xzr, [x9]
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

// int64_t db_file_empty(const SETUP *setup): 1 if the database is a file of 0 bytes and nothing lies beside it but perhaps a WAL of 0 bytes: `br` puts
// its tables there. 2 if nobody may write it. Else 0
FN(db_file_empty)
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x1, [x19, #SU_DB]
    cbz x1, 8f
    add x0, sp, #32
    bl w_no_bytes
    cmp x0, #1
    b.ne 8f
    ldr w10, [sp, #(32 + STAT_MODE_OFF)]
    tbz w10, #7, 7f
    ldp x0, x1, [x19, #SU_DB]
    ADDR x2, w_suf_wal
    bl w_join_suffix
    mov x1, x0
    add x0, sp, #32
    bl w_no_bytes
    cbz x0, 8f
    ldp x0, x1, [x19, #SU_DB]
    ADDR x2, w_suf_shm
    bl w_join_suffix
    mov x1, x0
    add x0, sp, #32
    bl w_no_bytes
    cmp x0, #2
    b.ne 8f
    ldp x0, x1, [x19, #SU_DB]
    ADDR x2, w_suf_journal
    bl w_join_suffix
    mov x1, x0
    add x0, sp, #32
    bl w_no_bytes
    cmp x0, #2
    b.ne 8f
    mov x0, #1
    b 9f
7:  mov x0, #2
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret
END(db_file_empty)

// w_no_bytes(x0 = STAT_STRUCT, x1 = path) -> 1 if it is a file of 0 bytes, 2 if there is none, else 0
.p2align 2
w_no_bytes:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x2, x0
    mov x0, #AT_FDCWD
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 2f
    cbnz x0, 8f
#ifdef OS_MAC
    ldrh w10, [x19, #STAT_MODE_OFF]
#else
    ldr w10, [x19, #STAT_MODE_OFF]
#endif
    and w10, w10, #0170000
    cmp w10, #0100000
    b.ne 8f
    ldr x10, [x19, #STAT_SIZE_OFF]
    cbnz x10, 8f
    mov x0, #1
    b 9f
2:  mov x0, #2
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// int64_t look_unread(SETUP *setup): file_unread for the commands that make no database: one of 0 bytes they leave as it is, with a warning
FN(look_unread)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl SYM(file_unread)
    cbnz x0, 9f
    mov x0, x19
    bl SYM(db_file_empty)
    cbnz x0, 1f
    mov x0, x19
    mov x1, #0
    bl SYM(wal_not_database)
    cbz x0, 9f
1:  ldr x0, [x19, #SU_DB]
    bl SYM(heal_emit_pm_unknown_for_db)
    cbnz x0, 9f
    mov x0, #1
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(look_unread)

// int64_t pending_fresh(SETUP *setup): a database with br's tables and nothing in them, in memory until the command has its answer. 0 or not
FN(pending_fresh)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x20, x0                     // PAGER *
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x1, x0                      // DB *
    mov x0, x20
    bl SYM(newdb_fresh)
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    bl SYM(pending_set)
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(pending_fresh)

// int64_t write_makes_db(SETUP *setup): in a tracker with issues.jsonl and no database `br` makes the database of the file at its start,
// before it looks at anything of the command, and leaves it also where the command then fails. Here it is pending until the command has its
// answer. 0 if there is one now (or was), NOT_MINE if this can't be done as `br` does it. Without --no-db, before the write's own locks.
FN(write_makes_db)
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #64..]: STAT_STRUCT
    mov x19, x0
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 0f
    mov x0, x19                     // a file of 0 bytes: br makes its tables in there
    bl SYM(db_file_empty)
    cbz x0, 05f
    cmp x0, #2
    b.eq 9f                         // nobody may write it: br says so, instead of making the tables
    // 0-byte empty DB with no -wal/-shm/-journal!
    bl SYM(open_refused_disposition)
    cmp x0, #2                      // RF_DISP_READONLY?
    b.ne 02f
    bl SYM(part_is_abroad)          // that one br opens to write
    cbnz x0, 03f
    mov x0, x19                     // br warns, lets issues.jsonl alone, and answers from the empty tables that it makes there
    bl SYM(wal_emit_empty_schema_warn)
    b 25f
02: cmp x0, #1                      // RF_DISP_REFUSE (mutating command)?
    b.ne 05f
03:
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 25f
    ldr x9, [x19, #SU_BAD_PREFIX]
    cbnz x9, 05f
    bl SYM(setup_prefix_unusable)
    cbnz x0, 05f
    mov x0, x19
    bl SYM(autosync_skips)
    bl SYM(setup_no_auto_import)    // then it stays without issues
    cbnz x0, 25f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbnz x0, 25f
    b 3f
05: mov x0, x19
    bl SYM(hurt_dry_run)
    cbnz x0, 9f
    mov x0, x19                     // or takes over a file that has changed since. What else is wrong with it the command will find
    bl SYM(rows_open)
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, 9f
    cbz x0, 8f
    bl SYM(unread_met)              // but for a date that `br` can't read: its import may have ended there
    cbnz x0, 9f
    b 8f
0:  bl SYM(part_leads)
    cbz x0, 02f
    bl SYM(setup_no_auto_import)
    cbnz x0, 9f
02: mov x0, x19
    bl SYM(dep_import_waits)
    cbnz x0, 9f
    ldr x9, [x19, #SU_BAD_PREFIX]
    cbnz x9, 9f
    bl SYM(setup_prefix_unusable)
    cbnz x0, 9f
    mov x0, x19
    bl w_check_orphans_ok
    cbnz x0, 9f
2:  // If issues.jsonl is absent (or a dangling symlink in DB mode), create an empty pending schema-19 DB
    // (matching br open_storage_with_cli).
    ldr w9, [x19, #SU_HAS_JSONL]
    cbnz w9, 3f
25: mov x0, x19
    bl SYM(pending_fresh)
    cbnz x0, 9f
    b 4f
3:  // History directory checks happen during auto-flush (write_one/write_run emit AUTO_FLUSH_FAILED; reads ignore .br_history).
    mov x0, x19
    mov x1, #0
    mov x2, #IMPF_IS_AUTO
    mov x3, #IMPO_DEFAULT
    mov x4, #0
    mov x5, #0
    bl SYM(import_jsonl_to_db)
    cbnz x0, 9f
4:  str xzr, [x19, #SU_CACHE]       // what was read of the file
    str xzr, [x19, #SU_OPENED]
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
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
    cmp w10, #0100000               // S_IFREG -> map
    b.eq 5f
    cmp w10, #0120000               // S_IFLNK -> treat dangling symlink as absent (has_out = 0) in DB mode!
    b.ne 9f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbnz x9, #1, 9f                 // F_NO_DB refuses dangling symlink
    ldr x0, [x19, #SU_JSONL]
    add x1, sp, #48
    bl SYM(sys_stat)
    cmn x0, #E_NOENT
    b.eq 8f                         // dangling symlink -> absent (has_out = 0)
    b 9f
5:  ldr x0, [x19, #SU_JSONL]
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
    cbz x0, 7f                      // omitted & !dirty & !exported -> 1 (AUTO_FLUSH_FAILED)
2:  add x23, x23, #1
    b 1b
7:  mov x0, #1
    b 10f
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

// w_count_nonwisp_cb(x0 = const DB_ROW *row, x1 = uint64_t *count) -> 0 or NOT_MINE.
.p2align 2
w_count_nonwisp_cb:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55] = DB_VAL (24B)
    mov x19, x0                     // row
    mov x20, x1                     // count ptr
    mov x1, #0                      // id
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    ADDR x2, w_lit_wisp
    mov x3, #6
    bl SYM(k_has)
    cbnz x0, 8f
    mov x0, x19
    mov x1, #33                     // ephemeral
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cbz x9, 1f
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x9, [sp, #(32 + DV_INT)]
    cbnz x9, 8f
1:  ldr x9, [x20]
    add x9, x9, #1
    str x9, [x20]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// w_is_ephemeral_db(x0 = const DB *db, x1 = const STR *id) -> 1 if id exists in db with ephemeral != 0, 2 if without it, 0 if it isn't there, NOT_MINE err.
.p2align 2
w_is_ephemeral_db:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = { rowid, cnt }
    // [sp, #48..71] = DB_ROW (24B)
    // [sp, #72..95] = DB_VAL (24B)
    mov x19, x0
    mov x20, x1
    stp xzr, xzr, [sp, #32]
    ldr w1, [x19, #DB_ROOT_IDX_ISSUES_ID]
    ldp x2, x3, [x20]
    ADDR x4, w_first_rowid_cb
    add x5, sp, #32
    bl SYM(index_seek)
    cbnz x0, 9f
    ldr x9, [sp, #40]
    cbz x9, 7f                      // not in DB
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
    cmp x9, #DB_VAL_INT
    b.ne 6f
    ldr x9, [sp, #(72 + DV_INT)]
    cbz x9, 6f
    mov x0, #1
    b 10f
6:  mov x0, #2
    b 10f
7:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// w_collect_dirty(x0 = SETUP *setup, x1 = const ISSUE *const *changed, x2 = uint64_t count, x3 = ISSUES *out, x4 = STR_LIST *removed_out)
// Like write_dirty, but does NOT reject whole-file hash mismatch so export_certify_incremental can emit AUTO_FLUSH_FAILED,
// skips ephemeral/-wisp- issues from out, and records skipped ephemeral/-wisp- IDs into *removed_out (if non-null)
// so SQL-flipped ephemeral issues previously in issues.jsonl are removed on incremental auto-flush.
.p2align 2
w_collect_dirty:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]  = { STR *ids, count, room }
    // [sp, #120]      = removed_out (STR_LIST *)
    // [sp, #128..143] = { STR *rem_ids, u64 rem_cnt }
    mov x19, x0                     // setup
    mov x20, x1                     // changed
    mov x21, x2                     // count
    mov x22, x3                     // out
    str x4, [sp, #120]
    stp xzr, xzr, [x22]
    cbz x4, 0f
    stp xzr, xzr, [x4]
0:  stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    stp xzr, xzr, [sp, #128]
    ldr x0, [x19, #SU_OPENED]
    cbz x0, 98f
    ldr w1, [x0, #DB_ROOT_DIRTY]
    cbz w1, 98f
    ADDR x2, w_dirty_cb
    add x3, sp, #96
    bl SYM(tree_walk)
    cbnz x0, 98f
    ldp x23, x24, [sp, #96]
    add x0, x21, x24
    cbz x0, 97f
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    mov x25, x0                     // merged ptrs
    ldr x9, [sp, #120]
    cbz x9, 01f
    add x0, x21, x24
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    str x0, [sp, #128]              // rem_ids
01: mov x26, #0                     // merged count
    mov x27, #0                     // i over changed[0..count-1]
1:  cmp x27, x21
    b.hs 3f
    ldr x28, [x20, x27, lsl #3]
    ldr w9, [x28, #I_BITS]
    tbnz w9, #2, 14f                // IB_WISP -> record & skip
    ldp x0, x1, [x28, #I_ID]
    bl SYM(id_is_wisp)
    cbnz x0, 14f                    // -wisp- -> record & skip
    str x28, [x25, x26, lsl #3]
    add x26, x26, #1
    b 15f
14: ldp x9, x10, [sp, #128]         // rem_ids, rem_cnt
    cbz x9, 15f
    ldp x11, x12, [x28, #I_ID]
    add x13, x9, x10, lsl #4
    stp x11, x12, [x13]
    add x10, x10, #1
    str x10, [sp, #136]
15: add x27, x27, #1
    b 1b
3:  cbz x24, 7f
    mov x27, #0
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
    b 6f                            // already handled via changed[]
5:  ldp x0, x1, [x23]
    bl SYM(id_is_wisp)
    cbnz x0, 58f                    // prior dirty -wisp- -> record & skip
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x28, x0
    mov x3, x0
    mov x0, x19
    ldp x1, x2, [x23]
    bl SYM(issue_one)
    cbz x0, 55f
    // issue_one rejects ephemeral=1 rows: check if it is an existing ephemeral row in SU_OPENED!
    ldr x0, [x19, #SU_OPENED]
    mov x1, x23
    bl w_is_ephemeral_db
    cmp x0, #1
    b.eq 58f                        // prior dirty ephemeral -> record & skip
    cbz x0, 58f                     // only its mark is left
    b 98f
55: ldr w9, [x28, #I_BITS]
    tbnz w9, #2, 58f                // IB_WISP -> record & skip
    str x28, [x25, x26, lsl #3]
    add x26, x26, #1
    b 6f
58: ldp x9, x10, [sp, #128]
    cbz x9, 6f
    ldp x11, x12, [x23]
    add x13, x9, x10, lsl #4
    stp x11, x12, [x13]
    add x10, x10, #1
    str x10, [sp, #136]
6:  add x23, x23, #16
    sub x24, x24, #1
    b 3b
7:  stp x25, x26, [x22]
    ldr x9, [sp, #120]
    cbz x9, 97f
    ldp x10, x11, [sp, #128]
    stp x10, x11, [x9]
97: mov x0, #0
    b 99f
98: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// w_append_note(x0 = const STR *extra): appends extra bytes to g_ctx.CTX_NOTE (preserving any prior note).
.p2align 2
w_append_note:
    ldp x9, x10, [x0]
    cbz x10, 9f
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x9                     // extra.p
    mov x20, x10                    // extra.n
    ADDR x21, SYM(g_ctx)
    ldp x22, x23, [x21, #CTX_NOTE]  // old.p, old.n
    cbnz x23, 1f
    stp x19, x20, [x21, #CTX_NOTE]
    b 8f
1:  add x24, x23, x20
    mov x0, x24
    bl SYM(arena_alloc)
    mov x9, x0
    mov x1, x22
    mov x2, x23
    bl w_put
    mov x1, x19
    mov x2, x20
    bl w_put
    sub x0, x0, x24
    stp x0, x24, [x21, #CTX_NOTE]
8:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
9:  ret

// w_format_af_warning(x0 = SETUP *setup, x1 = const STR *err, x2 = STR *warn_out) -> 0 or NOT_MINE.
// Exact match of v0.7.6 commands::report_auto_flush_failure (commands/mod.rs:87-134).
// Writes formatted warning bytes into *warn_out ({0,0} when quiet && !json && !toon).
.p2align 2
w_format_af_warning:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]  = STR canon_beads
    // [sp, #80..95]  = STR canon_jsonl
    // [sp, #96..111] = STR raw_human
    mov x19, x0                     // setup
    mov x20, x1                     // err STR*
    mov x21, x2                     // warn_out
    stp xzr, xzr, [x21]

    ADDR x22, SYM(g_ctx)
    ldr x23, [x22, #CTX_FLAGS]
    mov x9, #(F_JSON | F_TOON)
    tst x23, x9
    b.ne 1f
    tbnz x23, #2, 8f                // F_QUIET && !json && !toon -> emit nothing

1:  add x0, sp, #80
    bl SYM(setup_jsonl_spelled)
    cbnz x0, 15f
    mov x0, x19
    add x1, sp, #80
    bl SYM(jsonl_full_path)
    cbnz x0, 9f

15: mov x9, #(F_JSON | F_TOON)
    tst x23, x9
    b.eq 2f

    // JSON / TOON mode: one JSON line
    ldr x0, [x19, #SU_DIR]
    add x1, sp, #64
    bl SYM(file_canon_dir)
    cbnz x0, 9f
    ldr x24, [x22, #CTX_OUT_LEN]
    ADDR x0, w_af_j1
    mov x1, #w_af_j1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #64]
    bl SYM(out_quoted)
    ADDR x0, w_af_j2
    mov x1, #w_af_j2_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #80]
    bl SYM(out_quoted)
    ADDR x0, w_af_j3
    mov x1, #w_af_j3_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20]
    bl SYM(out_quoted)
    ADDR x0, w_af_j4
    mov x1, #w_af_j4_len
    bl SYM(out_bytes)
    mov x0, x24
    mov x1, x21
    bl SYM(out_taken)
    b 8f

2:  // Human / plain mode: sanitize_terminal_text("Warning: ... JSONL path: <p>. Error: <e>") + "\n"
    ldr x24, [x22, #CTX_OUT_LEN]
    ADDR x0, w_af_h1
    mov x1, #w_af_h1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #80]
    bl SYM(out_bytes)
    ADDR x0, w_af_h2
    mov x1, #w_af_h2_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20]
    bl SYM(out_bytes)
    mov x0, x24
    add x1, sp, #96
    bl SYM(out_taken)

    ldr x24, [x22, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #96]
    mov x2, #1                      // has_lines = 1 (sanitize_terminal_text)
    bl SYM(out_clean)
    ADDR x0, w_af_nl
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x24
    mov x1, x21
    bl SYM(out_taken)

8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// w_fmt_hist_err(x0 = SETUP *setup, x1 = int64_t hrc, x2 = int64_t errno_rc, x3 = STR *out) -> 0 or NOT_MINE.
.p2align 2
w_fmt_hist_err:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR canon_beads / os_str
    mov x19, x0                     // setup
    mov x20, x1                     // hrc (1=link, 2=non-dir, 3=unwritable, 0=use errno_rc)
    mov x21, x2                     // errno_rc
    mov x22, x3                     // out
    cmp x20, #3
    b.ne 1f
    ADDR x9, w_afe_eperm
    mov x10, #w_afe_eperm_len
    stp x9, x10, [x22]
    b 8f
1:  cmp x20, #1
    b.eq 2f
    cmp x20, #2
    b.eq 2f
    // Use error_os(errno_rc) -> "I/O error: <os_str>"
    mov x0, x21
    add x1, sp, #64
    bl SYM(error_os)
    cbnz x0, 9f
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]
    ADDR x0, w_afe_io
    mov x1, #w_afe_io_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    mov x0, x24
    mov x1, x22
    bl SYM(out_taken)
    b 8f
2:  ldr x0, [x19, #SU_DIR]
    add x1, sp, #64
    bl SYM(file_canon_dir)
    cbnz x0, 9f
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]
    ADDR x0, w_afe_cfg
    mov x1, #w_afe_cfg_len
    bl SYM(out_bytes)
    ADDR x0, w_hist_pre
    mov x1, #w_hist_pre_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    cmp x20, #1
    b.ne 3f
    ADDR x0, w_hist_link
    mov x1, #w_hist_link_len
    b 4f
3:  ADDR x0, w_hist_dir
    mov x1, #w_hist_dir_len
4:  bl SYM(out_bytes)
    mov x0, x24
    mov x1, x22
    bl SYM(out_taken)
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// w_fmt_row_conflict_err(x0 = const STR *id, x1 = STR *out)
.p2align 2
w_fmt_row_conflict_err:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ADDR x0, w_afe_row1
    mov x1, #w_afe_row1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19]
    bl SYM(out_bytes)
    ADDR x0, w_afe_row2
    mov x1, #w_afe_row2_len
    bl SYM(out_bytes)
    mov x0, x21
    mov x1, x20
    bl SYM(out_taken)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// w_fmt_empty_db_err(x0 = uint64_t jsonl_count, x1 = STR *out)
.p2align 2
w_fmt_empty_db_err:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ADDR x0, w_afe_emp1
    mov x1, #w_afe_emp1_len
    bl SYM(out_bytes)
    mov x0, x19
    bl SYM(out_u64)
    ADDR x0, w_afe_emp2
    mov x1, #w_afe_emp2_len
    bl SYM(out_bytes)
    mov x0, x21
    mov x1, x20
    bl SYM(out_taken)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// w_fmt_stale_db_err(x0 = db_cnt, x1 = jsonl_cnt, x2 = STR *missing, x3 = miss_cnt, x4 = STR *out)
// Sorts missing[] in place by k_compare, formats exact v0.7.6 Check 2 message into *out.
.p2align 2
w_fmt_stale_db_err:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // db_cnt
    mov x20, x1                     // jsonl_cnt
    mov x21, x2                     // missing
    mov x22, x3                     // miss_cnt
    mov x23, x4                     // out
    mov x0, x21
    mov x1, x22
    bl SYM(strs_sort)
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    ADDR x0, w_afe_stl1
    mov x1, #w_afe_stl1_len
    bl SYM(out_bytes)
    mov x0, x19
    bl SYM(out_u64)
    ADDR x0, w_afe_stl2
    mov x1, #w_afe_stl2_len
    bl SYM(out_bytes)
    mov x0, x20
    bl SYM(out_u64)
    ADDR x0, w_afe_stl3
    mov x1, #w_afe_stl3_len
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_u64)
    ADDR x0, w_afe_stl4
    mov x1, #w_afe_stl4_len
    bl SYM(out_bytes)
    mov x25, #10
    cmp x22, x25
    csel x25, x22, x25, lo          // display_count = min(miss_cnt, 10)
    mov x26, #0
1:  cmp x26, x25
    b.hs 2f
    cbz x26, 11f
    ADDR x0, w_afe_stl_c
    mov x1, #2
    bl SYM(out_bytes)
11: add x9, x21, x26, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    add x26, x26, #1
    b 1b
2:  cmp x22, #10
    b.ls 3f
    ADDR x0, w_afe_stl_m1
    mov x1, #w_afe_stl_m1_len
    bl SYM(out_bytes)
    sub x0, x22, #10
    bl SYM(out_u64)
    ADDR x0, w_afe_stl_m2
    mov x1, #w_afe_stl_m2_len
    bl SYM(out_bytes)
3:  ADDR x0, w_afe_stl5
    mov x1, #w_afe_stl5_len
    bl SYM(out_bytes)
    mov x0, x24
    mov x1, x23
    bl SYM(out_taken)
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// w_probe_sync_lock(x0 = SETUP *setup, x1 = int64_t *err_out) -> 0 ok (absent/unlocked/not a sync cmd),
// 1 held by another process (E_WOULDBLOCK), 2 open failed (*err_out = -errno), or NOT_MINE (-1) unexpected flock error.
// Never uses O_CREAT, so nothing is created on disk if Step 3 later returns NOT_MINE.
.p2align 2
w_probe_sync_lock:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // setup
    mov x20, x1                     // err_out
    str xzr, [x20]
    bl SYM(line_cmd_id)
    mov x9, x0
    ADDR x10, w_sync_cmds
1:  ldrb w11, [x10], #1
    cmp w11, #0xff
    b.eq 80f                        // command doesn't take .sync.lock
    cmp x11, x9
    b.ne 1b
    // Build "<beads_dir>/.sync.lock\0" in arena
    ldp x21, x22, [x19, #SU_DIR]
    add x0, x22, #16
    bl SYM(arena_alloc)
    mov x19, x0                     // path buf
    mov x9, #0
2:  cmp x9, x22
    b.hs 25f
    ldrb w10, [x21, x9]
    strb w10, [x19, x9]
    add x9, x9, #1
    b 2b
25: add x11, x19, x22
    ADDR x12, w_sync_name
    // Avoid double slash if SU_DIR ends with '/'
    cbz x22, 3f
    sub x9, x22, #1
    ldrb w10, [x21, x9]
    CMP_SEP w10
    b.ne 3f
    add x12, x12, #1                // ".sync.lock"
3:  ldrb w10, [x12], #1
    strb w10, [x11], #1
    cbnz w10, 3b
4:  mov x0, x19
    NUMBER w1, (O_RDWR | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #E_INTR
    b.eq 4b
    tbz x0, #63, 5f                 // opened existing file
    cmn x0, #E_NOENT
    b.eq 80f                        // absent (or dangling symlink): Step 4 sync_lock handles O_CREAT
    str x0, [x20]                   // -errno
    mov x0, #2
    b 99f
5:  mov x21, x0                     // fd
6:  mov x0, x21
    mov x1, #(LOCK_EX | LOCK_NB)
    bl SYM(sys_flock)
    cmn x0, #E_INTR
    b.eq 6b
    mov x22, x0
    mov x0, x21
    bl SYM(sys_close)
    cbz x22, 80f                    // lockable
    cmn x22, #E_WOULDBLOCK
    b.ne 95f                        // unexpected flock error -> NOT_MINE
    mov x0, #1                      // held by another process
    b 99f
80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// w_fmt_sync_err(x0 = SETUP *setup, x1 = uint64_t kind [1=held, 2=open_err], x2 = int64_t neg_errno, x3 = STR *out) -> 0 or NOT_MINE.
.p2align 2
w_fmt_sync_err:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR os_str
    // [sp, #64..79] = STR canon_beads
    mov x19, x0                     // setup
    mov x20, x1                     // kind
    mov x21, x3                     // out
    mov x22, x2                     // neg_errno
    ldr x0, [x19, #SU_DIR]
    add x1, sp, #64
    bl SYM(file_canon_dir)
    cbnz x0, 95f
    cmp x20, #2
    b.ne 1f
    mov x0, x22
    add x1, sp, #48
    bl SYM(error_os)
    cbnz x0, 95f
1:  ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    cmp x20, #1
    b.ne 2f
    ADDR x0, w_afe_sl_held1
    mov x1, #w_afe_sl_held1_len
    bl SYM(out_bytes)
    b 3f
2:  ADDR x0, w_afe_sl_open1
    mov x1, #w_afe_sl_open1_len
    bl SYM(out_bytes)
3:  ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    ldp x9, x10, [sp, #64]
    ADDR x0, w_sync_name
    mov x1, #11                     // "/.sync.lock"
    cbz x10, 4f
    sub x10, x10, #1
    ldrb w11, [x9, x10]
    CMP_SEP w11
    b.ne 4f
    add x0, x0, #1
    mov x1, #10                     // ".sync.lock"
4:  bl SYM(out_bytes)
    cmp x20, #1
    b.ne 5f
    ADDR x0, w_afe_sl_held2
    mov x1, #w_afe_sl_held2_len
    bl SYM(out_bytes)
    b 6f
5:  ADDR x0, w_afe_sl_sep
    mov x1, #w_afe_sl_sep_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
6:  mov x0, x22
    mov x1, x21
    bl SYM(out_taken)
    mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// int64_t write_af_note(const SETUP *setup, const STR *err):
// Formats AUTO_FLUSH_FAILED warning for `err` and appends to CTX_NOTE. 0 or NOT_MINE.
FN(write_af_note)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x2, sp, #16                 // STR warn
    bl w_format_af_warning
    cbnz x0, 9f
    add x0, sp, #16
    bl w_append_note
    mov x0, #0
9:  ldp x29, x30, [sp], #32
    ret
END(write_af_note)

// w_af_fail(x0 = WEX *wx, x1 = const STR *err, x2 = uint64_t af_flags) -> 0 or NOT_MINE.
// af_flags: bit 3 (8) = af_need_hist, bit 4 (16) = af_need_jsonl_lock.
// Prepares AUTO_FLUSH_FAILED: formats warning bytes, runs change_done(ch, 0) if nchanged > 0
// (rebuilding blocked_issues_cache while keeping dirty_issues & sync metadata untouched), sets WX_OUT.
.p2align 2
w_af_fail:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // wx
    mov x20, x2                     // af_flags (0, 8, 16, or 24)
    ldr x21, [x19, #WX_CHANGE]      // ch
    ldr x0, [x21, #CH_SETUP]
    add x2, x19, #WX_WARN
    bl w_format_af_warning
    cbnz x0, 9f
    orr x9, x20, #4                 // af_failed | af_flags
    ldr x10, [x19, #WX_NCHANGED]
    cbnz x10, 1f
    ADDR x10, SYM(w_purged_ids)
    ldr x10, [x10, #8]
    cbz x10, 2f
1:  str x9, [x19, #WX_OUT]
    mov x0, x21
    mov x1, #0
    bl SYM(change_done)
    cbnz x0, 9f
    ldr x9, [x19, #WX_OUT]
    orr x9, x9, #1                  // did_db_write
2:  str x9, [x19, #WX_OUT]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// w_db_export(x0 = WEX *wx) -> 0 or NOT_MINE.
// Shared DB auto-flush driver for write_one and write_run:
// handles --no-auto-flush, no-op check (pending_export_state), incremental export (export_certify_incremental +
// export_file_db + change_done), full export (automatic_full_export_previous_hash + safety checks + change_all +
// export_all + change_done_all), and AUTO_FLUSH_FAILED warning/commit on br's automatic export refusals.
.p2align 2
w_db_export:
    sub sp, sp, #432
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
    // [sp, #336..351] = STR conflict_id / err_str
    // [sp, #352..367] = STR err_str2
    // [sp, #368..383] = { STR *missing, u64 miss_cnt }
    // [sp, #384]      = uint64_t db_nonwisp_cnt
    mov x19, x0                     // wx
    str xzr, [x19, #WX_OUT]
    stp xzr, xzr, [x19, #WX_NEW]
    stp xzr, xzr, [x19, #WX_WARN]
    ldr x20, [x19, #WX_CHANGE]      // CHANGE *ch
    ldr x21, [x20, #CH_SETUP]       // SETUP *setup
    ldr x22, [x19, #WX_FLAGS]       // bit0=no_flush, bit1=has_jsonl
    bl SYM(unread_write)
    cbnz x0, .wde_fail

    // ---- 1. --no-auto-flush / WRF_NO_EXPORT ----
    tbz x22, #0, 10f
    ldr x9, [x19, #WX_NCHANGED]
    cbnz x9, 5f
    ADDR x9, SYM(w_purged_ids)
    ldr x9, [x9, #8]
    cbnz x9, 5f
    bl SYM(change_is_anew)
    cbz x0, .wde_ok                 // nothing written, nothing exported
5:  mov x0, x20
    mov x1, #0
    bl SYM(change_done)
    cbnz x0, .wde_fail
    mov x9, #1
    str x9, [x19, #WX_OUT]          // did_db_write = 1
    b .wde_ok

10: // ---- 1b. Probe .sync.lock (before pending_export_state, matching br main.rs Phase 5) ----
    ldr x9, [x19, #WX_NCHANGED]
    cmp x9, #0
    cset x9, eq
    ADDR x10, SYM(g_hurt)
    str x9, [x10, #HU_FLUSHES]
    mov x0, x21                     // setup
    add x1, sp, #384                // err_out
    bl w_probe_sync_lock
    tbnz x0, #63, .wde_fail
    cbz x0, 11f
    mov x1, x0                      // kind (1=held, 2=open_err)
    mov x0, x21                     // setup
    ldr x2, [sp, #384]              // -errno
    add x3, sp, #352                // err_str2
    bl w_fmt_sync_err
    cbnz x0, .wde_fail
    mov x0, x19
    add x1, sp, #352
    mov x2, #32                     // af_sync_failed (no history_keep, no HOLD_JSONL, sets g_sync+16=1)
    bl w_af_fail
    b .wde_ret

11: // ---- 2. Build live pager view & scan metadata ----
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
    cbnz x9, 16f
    ADDR x9, SYM(w_purged_ids)
    ldr x9, [x9, #8]
    cbnz x9, 16f
    bl SYM(change_is_anew)
    cbz x0, .wde_ok                 // pure no-op: wx->out = 0
16: mov x0, x20
    mov x1, #0
    bl SYM(change_done)
    cbnz x0, .wde_fail
    mov x9, #1
    str x9, [x19, #WX_OUT]          // did_db_write = 1
    b .wde_ok

20: // ---- 3b. Probe .br-jsonl-write-<hash>.lock before auto-flush (AUTO_FLUSH_FAILED on symlink/EACCES!) ----
    mov x0, x21                     // setup
    add x1, sp, #352                // err_str2
    bl SYM(file_check_jsonl_lock_err)
    cbz x0, 200f
    mov x0, x19
    add x1, sp, #352
    mov x2, #0                      // commit DB, take .sync.lock, no HOLD_JSONL, no history_keep, emit AUTO_FLUSH_FAILED!
    bl w_af_fail
    b .wde_ret
200: mov x0, x23                     // an index that `br` reads for the export is hurt
    add x1, sp, #352
    bl SYM(hurt_export)
    tbnz x0, #63, .wde_fail
    cbz x0, 201f
    cbnz x25, .wde_fail
    tbz x22, #1, .wde_fail
    mov x0, x19
    add x1, sp, #352
    mov x2, #16                     // af_need_jsonl_lock
    bl w_af_fail
    b .wde_ret
201: // ---- 4. Branch: INCREMENTAL (!needs_flush && has_jsonl) vs FULL (needs_flush || !has_jsonl) ----
    cbnz x25, .wde_full
    tbz x22, #1, .wde_full

    // ---- Path A: INCREMENTAL AUTO-FLUSH ----
    mov x0, x21                     // setup
    ldr x1, [x19, #WX_CHANGED]
    ldr x2, [x19, #WX_NCHANGED]
    add x3, sp, #176                // ISSUES list
    add x4, sp, #392                // STR_LIST removed (skipped wisp/ephemeral dirty IDs)
    bl w_collect_dirty
    cbnz x0, .wde_fail
    mov x0, x21                     // a date that `br` can't read
    add x1, sp, #176
    add x2, sp, #392
    mov x3, #1
    add x4, sp, #352
    bl SYM(unread_marked)
    tbnz x0, #63, .wde_fail
    cbz x0, 202f
    mov x0, x19
    add x1, sp, #352
    mov x2, #16                     // af_need_jsonl_lock
    bl w_af_fail
    b .wde_ret
202:
    // Check if any skipped wisp/ephemeral dirty ID was previously in issues.jsonl / jsonl_row_hashes
    str xzr, [sp, #424]             // strip_rc (0=none, 2=stripped unimp=0, 3=stripped unimp=1)
    stp xzr, xzr, [sp, #408]        // stripped STR
    ldp x1, x2, [sp, #392]          // removed.p, removed.cnt
    cbz x2, 205f
    add x0, x19, #WX_OLD
    mov x3, x23                     // view
    add x4, sp, #408                // out_or_conflict
    bl SYM(export_strip_removed)
    tbnz x0, #63, .wde_fail
    cmp x0, #1
    b.ne 204f
    // Conflict on removed wisp/ephemeral issue -> AUTO_FLUSH_FAILED
    add x0, sp, #408
    add x1, sp, #352
    bl w_fmt_row_conflict_err
    mov x0, x19
    add x1, sp, #352
    mov x2, #16                     // af_need_jsonl_lock
    bl w_af_fail
    b .wde_ret
204: str x0, [sp, #424]
    cmp x0, #2
    b.lo 205f
    // At least one ephemeral/wisp line was stripped from old JSONL!
    ldr x9, [sp, #184]              // exportable changed count
    cbnz x9, 21f
    // Only removals: WX_NEW = stripped, unimp = (strip_rc & 1) | 2
    ldp x9, x10, [sp, #408]
    stp x9, x10, [x19, #WX_NEW]
    and x9, x0, #1
    orr x9, x9, #2
    str x9, [sp, #384]
    b 23f

205: // All dirty issues are wisps/ephemeral (and absent from old JSONL) -> FlushOutcome::NoChange
    ldr x9, [sp, #184]
    cbnz x9, 21f
    ldr x9, [sp, #(96 + WM_UNIMP)]
    cbnz x9, .wde_fail
    mov x0, #6
    bl SYM(change_set_unimported)
    mov x0, x20                     // ch
    add x1, x19, #WX_HASH
    bl SYM(change_done)
    cbnz x0, .wde_fail
    mov x9, #17                     // bit 0 (did_db_write) | bit 4 (af_need_jsonl_lock); no history, no file_put
    str x9, [x19, #WX_OUT]
    b .wde_ok

21: // Certify changed issues against metadata['jsonl_row_hashes'] (exact v0.7.6 order)
    // Returns 0 (ok, unimported=false), 2 (ok, unimported=true), 1 (conflict), or NOT_MINE.
    add x0, x19, #WX_OLD
    ldp x1, x2, [sp, #176]
    mov x3, x23                     // view
    add x4, sp, #336                // conflict_id_out
    bl SYM(export_certify_incremental)
    tbnz x0, #63, .wde_fail
    cmp x0, #1
    b.ne 22f
    // Conflict on changed issue -> AUTO_FLUSH_FAILED (inside try_incremental_auto_flush: takes JSONL lock, no history_keep)
    add x0, sp, #336
    add x1, sp, #352
    bl w_fmt_row_conflict_err
    mov x0, x19
    add x1, sp, #352
    mov x2, #16                     // af_need_jsonl_lock
    bl w_af_fail
    b .wde_ret

22: cmp x0, #2
    cset x9, eq
    ldr x10, [sp, #424]
    cmp x10, #2
    b.lo 221f
    and x11, x10, #1
    orr x9, x9, x11
221: orr x9, x9, #2                 // bit 0 = unimported flag, bit 1 = exact v0.7.6 incremental receipts
    str x9, [sp, #384]

    add x0, x19, #WX_OLD
    cmp x10, #2
    b.lo 222f
    add x0, sp, #408                // use stripped old JSONL
222: ldp x1, x2, [sp, #176]
    mov x3, x23                     // view
    add x4, x19, #WX_NEW
    bl SYM(export_file_db_certified)
    cbnz x0, .wde_fail
    ldr x9, [sp, #424]
    cmp x9, #2
    b.hs 23f
    ldp x9, x10, [x19, #WX_OLD]
    ldp x11, x12, [x19, #WX_NEW]
    cmp x9, x11
    b.ne 23f
    cmp x10, x12
    b.ne 23f
    ldr x0, [sp, #384]              // no line has changed: the file stays, and the time of the last export
    orr x0, x0, #4
    bl SYM(change_set_unimported)
    mov x0, x20
    add x1, x19, #WX_HASH
    bl SYM(change_done)
    cbnz x0, .wde_fail
    mov x9, #17                     // did_db_write | af_need_jsonl_lock
    str x9, [x19, #WX_OUT]
    b .wde_ok
23: // Check history_ready BEFORE change_done (if setup_history_enabled != 0) so dirty_issues stays intact on bad .br_history!
    bl SYM(setup_history_enabled)
    cbz x0, 24f
    mov x0, x21
    bl SYM(history_ready)
    cbz x0, 24f
    mov x1, x0
    mov x0, x21
    mov x2, #0
    add x3, sp, #352
    bl w_fmt_hist_err
    cbnz x0, .wde_fail
    mov x0, x19
    add x1, sp, #352
    mov x2, #16                     // af_need_jsonl_lock
    bl w_af_fail
    b .wde_ret

24: ldp x0, x1, [x19, #WX_NEW]
    add x2, x19, #WX_HASH
    bl SYM(jsonl_content_hash)
    ldr x0, [sp, #384]
    bl SYM(change_set_unimported)
    mov x0, x20                     // ch
    add x1, x19, #WX_HASH
    bl SYM(change_done)
    cbnz x0, .wde_fail
    mov x9, #3                      // did_db_write | did_export
    str x9, [x19, #WX_OUT]
    b .wde_ok

    // ---- Path B: FULL AUTO-FLUSH ----
.wde_full:
    // Check F1: if needs_flush, ensure_full_export_preserves_imported_omissions
    cbz x25, 30f
    mov x0, x23
    add x1, sp, #(96 + WM_OMITTED)
    bl w_check_omitted
    tbnz x0, #63, .wde_fail
    cbz x0, 30f
    ADDR x9, w_afe_omitted
    mov x10, #w_afe_omitted_len
    stp x9, x10, [sp, #352]
    mov x0, x19
    add x1, sp, #352
    mov x2, #0
    bl w_af_fail
    b .wde_ret

30: // Check F2: jsonl_unimported_source == "true"
    ldr x9, [sp, #(96 + WM_UNIMP)]
    cbz x9, 31f
    ADDR x9, w_afe_unimp
    mov x10, #w_afe_unimp_len
    stp x9, x10, [sp, #352]
    mov x0, x19
    add x1, sp, #352
    mov x2, #0
    bl w_af_fail
    b .wde_ret

31: // Checks F3..F5 (only when has_jsonl == 1)
    stp xzr, xzr, [sp, #288]        // old_ids, old_cnt
    stp xzr, xzr, [sp, #304]        // purged_ids, purged_cnt
    tbz x22, #1, 40f

    // Check F3: receipt_version != "1" && non-blank stored jsonl_content_hash
    ldp x26, x27, [sp, #(96 + WM_HASH)]
    mov x28, #0                     // hash_nonblank = 0
    cbz x26, 32f
    mov x0, x26
    mov x1, x27
    bl SYM(write_is_blank)
    cbnz x0, 32f
    mov x28, #1
    ldr x9, [sp, #(96 + WM_RVER_ONE)]
    cbnz x9, 32f
    ADDR x9, w_afe_receipt
    mov x10, #w_afe_receipt_len
    stp x9, x10, [sp, #352]
    mov x0, x19
    add x1, sp, #352
    mov x2, #0
    bl w_af_fail
    b .wde_ret

32: // Check F4: observed content_sha256(old) == expected_previous_hash (stored or SHA256(""))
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
    b.ne 34f
    mov x0, x26
    add x1, sp, #224
    mov x2, #64
    bl SYM(k_equal)
    cbnz x0, 35f
34: ADDR x9, w_afe_stale_file
    mov x10, #w_afe_stale_file_len
    stp x9, x10, [sp, #352]
    mov x0, x19
    add x1, sp, #352
    mov x2, #16                     // af_need_jsonl_lock (checked inside export_to_jsonl after JSONL authority lock)
    bl w_af_fail
    b .wde_ret

35: // Check F5: history_ready BEFORE Check 1/2 (if setup_history_enabled != 0)
    bl SYM(setup_history_enabled)
    cbz x0, 36f
    mov x0, x21
    bl SYM(history_ready)
    cbz x0, 36f
    mov x1, x0
    mov x0, x21
    mov x2, #0
    add x3, sp, #352
    bl w_fmt_hist_err
    cbnz x0, .wde_fail
    mov x0, x19
    add x1, sp, #352
    mov x2, #16                     // af_need_jsonl_lock
    bl w_af_fail
    b .wde_ret

36: // Parse old_ids (UTF-8, no conflict markers, valid JSON, unique IDs) and purged_ids
    add x0, x19, #WX_OLD
    add x1, sp, #288
    add x2, sp, #296
    bl SYM(export_old_ids)
    cbnz x0, .wde_fail

    ldr x9, [sp, #(96 + WM_PURGED)]
    cbz x9, 40f
    add x0, sp, #(96 + WM_PURGED)
    mov x1, #0                      // strict_unique = 0
    add x2, sp, #304
    add x3, sp, #312
    bl w_parse_str_array
    cbnz x0, .wde_fail

40: mov x0, x21                     // behind the copy in .br_history: the marked ones, without their links
    ldr x1, [x19, #WX_CHANGED]
    ldr x2, [x19, #WX_NCHANGED]
    add x3, sp, #176
    add x4, sp, #392
    bl w_collect_dirty
    cbnz x0, .wde_fail
    mov x0, x21
    add x1, sp, #176
    add x2, sp, #392
    mov x3, #0
    add x4, sp, #352
    bl SYM(unread_marked)
    tbnz x0, #63, .wde_fail
    cbz x0, 401f
    mov x0, x19
    add x1, sp, #352
    mov x2, #24                     // af_need_hist | af_need_jsonl_lock
    mov x9, #16
    tst x22, #2
    csel x2, x2, x9, ne
    bl w_af_fail
    b .wde_ret
401:
    // Hydrate all exportable issues (walking issues.id index, skipping wisps & expired tombstones)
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

    // Check F6 & F7 (when has_jsonl == 1): collect every old_ids[i] missing from DB non-wisp & purged_ids
    ldp x26, x27, [sp, #288]        // old_ids, old_cnt
    stp xzr, xzr, [sp, #368]        // missing ptr, miss_cnt
    cbz x27, 45f
    lsl x0, x27, #4
    bl SYM(arena_alloc)
    str x0, [sp, #368]              // missing[]
    mov x28, #0                     // i
41: cmp x28, x27
    b.hs 43f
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
    tbnz x0, #63, .wde_fail
    cmp x0, #1
    b.eq 42f                        // non-wisp DB issue (e.g. expired tombstone) -> ok
    // Append old_ids[i] to missing[]
    ldp x9, x10, [sp, #368]
    add x11, x9, x10, lsl #4
    add x12, x26, x28, lsl #4
    ldp x13, x14, [x12]
    stp x13, x14, [x11]
    add x10, x10, #1
    str x10, [sp, #376]
42: add x28, x28, #1
    b 41b

43: ldr x9, [sp, #376]              // miss_cnt
    cbz x9, 45f
    // Count all non-wisp DB issues (export_issue_ids.len())
    str xzr, [sp, #384]
    mov x0, x23
    ldr w1, [x23, #DB_ROOT_ISSUES]
    ADDR x2, w_count_nonwisp_cb
    add x3, sp, #384
    bl SYM(tree_walk)
    cbnz x0, .wde_fail
    ldr x0, [sp, #384]              // db_cnt
    cbnz x0, 44f
    // Check 1: empty DB over non-empty JSONL
    mov x0, x27                     // old_cnt (jsonl_count)
    add x1, sp, #352
    bl w_fmt_empty_db_err
    b 445f
44: // Check 2: stale DB losing issues
    mov x1, x27                     // old_cnt (jsonl unique)
    ldp x2, x3, [sp, #368]          // missing, miss_cnt
    add x4, sp, #352
    bl w_fmt_stale_db_err
445:
    mov x0, x19
    add x1, sp, #352
    mov x2, #24                     // af_need_hist (8) | af_need_jsonl_lock (16)
    bl w_af_fail
    b .wde_ret

45: // Serialize all exportable issues from live view
    add x0, sp, #176                // `br` leaves what it has written so far beside the file
    add x1, sp, #352
    bl SYM(unread_export)
    cbnz x0, .wde_fail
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
    add sp, sp, #432
    ret

// int64_t write_one(SETUP *setup, ISSUE *issue, int64_t (*change)(ISSUE *, CHANGE *, void *), void *more)
// Executes the 5 steps in api.h around one change of one issue.
// Returns 0 on success, NOT_MINE if anything before step 4 isn't ported yet (nothing touched on disk),
// or br's error status if an error was emitted.
FN(write_one)
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]       = is_no_db (0 or 1)
    // [sp, #104]      = idx (in SET for --no-db)
    // [sp, #112..127] = ISSUES all (for --no-db wisp refusal)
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
1:  mov w0, #OPT_PORT_JSONL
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
    mov x1, #0
    bl w_check_nodb_db
    cbnz x0, .wo_not_mine

3:  // Validate clock: 0 <= sec <= 253402300799 (year 9999), ns < 1000000000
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
    mov x0, x19
    bl w_precheck_ready
    cbnz x0, .wo_not_mine
55:
    // ---- Step 2: hold_take, then re-read under locks ----
    mov x0, x19
    mov x9, #(HOLD_TWO | HOLD_OPENERS_SH)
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
    ldp x25, x26, [x9, #CTX_NOW_SEC]    // hold_take has read the clock again
    str x25, [x23, #(WW_CHANGE + CH_NOW)]
    str w26, [x23, #(WW_CHANGE + CH_NOW + 8)]

    // Map old issues.jsonl if currently present as a regular file under locks
    mov x0, x19
    add x1, x23, #WW_OLD
    add x2, x23, #WW_HAS_JSONL
    bl w_map_jsonl
    cbnz x0, .wo_drop_not_mine

10: str x19, [x23, #(WW_CHANGE + CH_SETUP)]
    cbz x24, .wo_reread_db

    // --no-db re-read: re-check DB under locks (TOCTOU guard) and require existing issues.jsonl
    mov x0, x19
    mov x1, #1
    bl w_check_nodb_db
    cbnz x0, .wo_drop_not_mine
    ldr x9, [x23, #WW_HAS_JSONL]
    cbz x9, .wo_drop_not_mine
    add x0, x23, #WW_OLD
    add x1, x23, #WW_SET
    bl SYM(jsonl_read)
    cbz x0, 105f
    mov x0, x19
    add x1, x23, #WW_OLD
    mov x2, #1
    bl SYM(nodb_refused)
    b .wo_drop_not_mine
105:
    ldp x0, x1, [x23, #WW_OLD]
    bl w_count_nonblank_lines
    ldr x9, [x23, #(WW_SET + S_COUNT)]
    cmp x0, x9
    cset x10, ne
    str x10, [x23, #WW_HAS_WISP]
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
    cbz x0, 159f
    bl SYM(line_cmd_id)
    mov x1, x0
    mov x0, x25
    bl SYM(damage_write_page_err)
    b .wo_drop_not_mine
159:
    // Check DBF_LABELS_ALIAS on comments add (same/no-import -> table `labels` payload width error)
    ldr w9, [x25, #DB_FLAGS]
    tbz w9, #5, 1595f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS_ADD
    b.ne 1595f
    mov x0, x19
    mov x1, x25
    mov x2, #2
    bl SYM(damage_schema_alias_err)
    b .wo_drop_not_mine
1595:
    // If comments add hits a damaged config table (single-opener config read during open_storage_with_cli),
    // rebuild clean schema-19 DB from issues.jsonl via KEEP_REBUILT (moving old DB to .br_recovery) matching br v0.7.6!
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS_ADD
    b.ne 1598f
    ADDR x9, SYM(g_pending)
    ldr x9, [x9, #PN_IMAGE]
    cbnz x9, 1598f
    mov x0, x25
    ldr w1, [x25, #DB_ROOT_CONFIG]
    mov w2, #0
    bl SYM(root_check)
    cbz x0, 1598f
    str x25, [x19, #SU_OPENED]
    mov x0, x19
    add x1, x23, #WW_HOLD
    mov x2, x25
    bl w_rebuild_from_jsonl
    cbnz x0, .wo_drop_not_mine
    b 16f
1598:
    // Validate DB & sidecars for write (-wal-cert, -wal-cert-head, -journal, -fsqlite-ns-*, O_RDWR, format)
    mov x3, #TREES_NOTE
    mov x0, x19
    mov x1, x25
    mov x2, #0                      // history handled via AUTO_FLUSH_FAILED in w_db_export
    bl w_db_ready
    cbz x0, 16f
    cmn x0, #2                      // W_CERT_SETTLED_BAD?
    b.ne 161f
    str x25, [x19, #SU_OPENED]
    mov x0, x19
    add x1, x23, #WW_HOLD
    mov x2, x25                     // DB *db_out
    add x3, x23, #WW_TARGET
    bl w_handle_settled_cert
    cbnz x0, .wo_drop_not_mine
    b 16f
161: cmn x0, #5                     // W_TREE_DAMAGED?
    b.ne 162f
    // First check freelist / schema open errors (already holding HOLD_TWO -> DMG_LOCKED)
    mov x0, x19
    mov x1, #1                      // DMG_LOCKED
    bl SYM(damage_open_failed)
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, .wo_drop_not_mine
    ADDR x9, SYM(g_pending)
    ldr x9, [x9, #PN_IMAGE]
    cbnz x9, 165f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 165f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_CREATE
    b.eq 1615f
    cmp x0, #CMD_UPDATE
    b.eq 1615f
    cmp x0, #CMD_CLOSE
    b.eq 1615f
    cmp x0, #CMD_COMMENTS_ADD
    b.ne 165f
    // Multi-opener comments add: check idx_dirty_issues_marked_at first (wrapped SYNC_CONFLICT), else failed_write_recovery!
    sub sp, sp, #16
    mov x0, x25
    ldr w1, [x25, #DB_ROOT_IDX_DIRTY_MARKED]
    mov x2, #1
    mov x3, sp
    bl SYM(damage_find_root_err)
    cbz x0, 1612f
    mov x0, x19
    mov x1, #(HOLD_ADD | HOLD_JSONL)
    add x2, x23, #WW_HOLD
    bl SYM(hold_take)
    cbnz x0, 1611f
    bl SYM(mend_clear)
    mov x0, x19
    add x1, x23, #WW_TARGET
    mov x2, sp
    bl SYM(damage_comment_add_dirty_marked_err)
1611: add sp, sp, #16
    b .wo_drop_not_mine
1612: mov x0, x25
    mov x1, #CMD_COMMENTS_ADD
    mov x2, sp
    bl SYM(damage_find_write_recovery_err)
    cbz x0, 1613f
    mov x0, x19
    add x1, x23, #WW_HOLD
    add x2, x23, #WW_TARGET
    mov x3, sp
    bl w_failed_write_recovery_body
    add sp, sp, #16
    b .wo_drop_not_mine
1613: add sp, sp, #16
    b 165f
1615: mov x0, x25
    bl SYM(damage_is_single_opener_root_bad)
    cbz x0, 165f
    str x25, [x19, #SU_OPENED]
    mov x0, x19
    add x1, x23, #WW_HOLD
    mov x2, x25
    mov x3, #0
    bl w_handle_settled_cert
    cbnz x0, .wo_drop_not_mine
    b 16f
162: cmn x0, #3                     // W_CERT_HEAD_EACCES?
    b.ne 164f
    bl w_emit_cert_head_eacces
    b .wo_drop_not_mine
164: cmn x0, #4                     // W_BAD_FORMAT_VER?
    b.ne 1645f
    mov x0, x19
    mov x1, #1                      // DMG_LOCKED
    bl SYM(damage_open_failed)
    b .wo_drop_not_mine
1645: cmn x0, #6                    // W_ROWS_BAD?
    b.ne 165f
    ADDR x9, SYM(g_pending)
    ldr x9, [x9, #PN_IMAGE]
    cbnz x9, 165f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 165f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS_ADD
    b.ne 165f
    mov x0, x25
    bl SYM(db_meta_index_bad)
    cbz x0, 165f
    mov x0, x19
    add x1, x23, #WW_HOLD
    add x2, x23, #WW_TARGET
    mov x3, #0                      // unwrapped mode (add_db_odd_key)
    bl w_failed_write_recovery_body
    b .wo_drop_not_mine
165: bl SYM(line_cmd_id)
    mov x1, x0
    mov x0, x25
    bl SYM(damage_write_page_err)
    b .wo_drop_not_mine
16: str x25, [x19, #SU_OPENED]
    mov x0, x19
    bl SYM(config_refused)
    cbnz x0, .wo_drop_rc

    mov x0, x19
    ldp x1, x2, [x23, #WW_TARGET]
    mov x3, x20
    bl SYM(issue_one)
    cbz x0, 17f
    cmp x0, #1
    b.eq 166f
    // NOT_MINE from issue_one: check table_seek successor-page miss on CMD_COMMENTS_ADD -> wrapped SYNC_CONFLICT
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS_ADD
    b.ne .wo_drop_not_mine
    mov x0, x25
    ldr w1, [x25, #DB_ROOT_ISSUES]
    // Use WW_EMPTY (16B, unused in DB mode) as scratch for (rowid, succ_pg)
    add x2, x23, #WW_EMPTY
    add x3, x23, #(WW_EMPTY + 8)
    bl SYM(db_get_seek_miss)
    cbz x0, .wo_drop_not_mine
    mov x0, x19
    mov x1, #(HOLD_JSONL | HOLD_ADD)
    add x2, x23, #WW_HOLD
    bl SYM(hold_take)
    cbnz x0, .wo_drop_rc
    mov x0, x19
    ldp x1, x2, [x23, #WW_TARGET]
    ldr w3, [x25, #DB_ROOT_ISSUES]
    ldp x4, x5, [x23, #WW_EMPTY]
    bl SYM(damage_comment_add_seek_miss_err)
    b .wo_drop_rc
166: // issue_one returned 1 (NotFound in table_seek):
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS_ADD
    b.ne 167f
    mov x0, x19
    ldp x1, x2, [x23, #WW_TARGET]
    mov x3, x20
    mov x4, #0                      // full issue (labels, deps, comments)
    bl SYM(row_one_unindexed)
    cbz x0, 17f
    b .wo_drop_not_mine
167: cmp x0, #CMD_UPDATE
    b.ne .wo_drop_not_mine
    ldp x0, x1, [x23, #WW_TARGET]
    mov x2, #0
    mov x3, #0
    bl SYM(error_not_found)
    b .wo_drop_rc
17:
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
    bl SYM(hurt_left)
    cbnz x0, .wo_drop_rc

    ldr x24, [sp, #96]              // is_no_db
    cbz x24, .wo_export_db

    // --no-db export (S12.11): if wisps were dropped on import, run export safety check (history_keep + CONFIG_ERROR)
    ldr x9, [x23, #WW_HAS_WISP]
    cbz x9, 19f
    ldr x25, [x23, #(WW_SET + S_COUNT)]
    lsl x0, x25, #3
    bl SYM(arena_alloc)
    mov x26, x0
    ldr x27, [x23, #(WW_SET + S_ISSUES)]
    ldr x28, [sp, #104]
    mov x24, #0
18: cmp x24, x25
    b.hs 185f
    cmp x24, x28
    b.ne 181f
    str x20, [x26, x24, lsl #3]
    b 182f
181: mov x9, #ISSUE_SIZE
    madd x1, x24, x9, x27
    str x1, [x26, x24, lsl #3]
182: add x24, x24, #1
    b 18b
185: stp x26, x25, [sp, #112]
    mov x0, x19
    add x1, x23, #WW_OLD
    add x2, x23, #(WW_CHANGE + CH_NOW)
    add x3, x23, #WW_HOLD
    add x4, sp, #112
    bl w_nodb_wisp_fail_core
    cmn x0, #1
    b.eq .wo_drop_not_mine
    b .wo_ret

19: // --no-db export (S12.11): filter dangling deps (S12.8.1) and export all issues sorted by id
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
    ldp x9, x10, [x25, #WX_WARN]
    stp x9, x10, [x23, #WW_WARN]

    // ---- Step 4: commit to disk (NO NOT_MINE once disk is touched) ----
.wo_step4:
    ldr x24, [sp, #96]              // is_no_db
    cbnz x24, 285f
    ldr x9, [x23, #WW_EX_OUT]
    mov x1, #0
    tbz x9, #0, 26f                 // !did_db_write
    mov x1, #(HOLD_OPENERS_EX | HOLD_OPENERS_TRY)
26: mov x10, #26                    // bit 1 (did_export) | bit 3 (af_need_hist) | bit 4 (af_need_jsonl_lock)
    tst x9, x10
    b.eq 265f
    orr x1, x1, #HOLD_JSONL
265:
    cbz x1, 27f
    orr x1, x1, #HOLD_ADD
    mov x0, x19
    add x2, x23, #WW_HOLD
    bl SYM(hold_take)
    cbnz x0, .wo_drop_rc
27: ldr x9, [x23, #WW_EX_OUT]
    tbz x9, #0, 271f
    ldr x0, [x23, #(WW_CHANGE + CH_PAGER)]
    mov x1, x19
    add x2, x23, #WW_HOLD
    bl SYM(commit_ahead)            // SQLite's own lock, before the first change
    cbnz x0, .wo_commit_err
271:
    ldr x9, [x23, #WW_NO_FLUSH]
    cbnz x9, 28f
    ldr x9, [x23, #WW_EX_OUT]
    tbz x9, #5, 275f                // !af_sync_failed
    mov x10, #1
    ADDR x11, SYM(g_sync)           // tell main.S::sync_settle we handled .sync.lock
    str x10, [x11, #16]
    b 28f
275:
    mov x0, x19
    add x1, x23, #WW_HOLD
    bl SYM(sync_lock)
    cbnz x0, .wo_drop_not_mine
28: ldr x9, [x23, #WW_EX_OUT]
    tbnz x9, #2, 30f                // af_failed -> commit DB first, then optional history_keep + warning
    tbz x9, #1, 30f                 // !did_export -> skip history_keep
285:
    ldr x9, [x23, #WW_HAS_JSONL]
    cbz x9, 30f                     // no existing file -> no history copy
    bl SYM(setup_history_enabled)
    cbz x0, 30f                     // config disabled history (e.g. no-history: true)
29: mov x0, x19
    add x1, x23, #WW_OLD
    add x2, x23, #(WW_CHANGE + CH_NOW)
    bl SYM(history_keep)
    cbnz x0, .wo_history_err

30: ldr x24, [sp, #96]              // is_no_db
    cbnz x24, 31f
    ldr x9, [x23, #WW_EX_OUT]
    tbz x9, #0, 305f                // !did_db_write
    mov x0, x19
    bl w_prep_orphan_commit
    ldr x9, [x23, #WW_EX_OUT]
    tbnz x9, #1, 302f               // did_export -> commit_export (issues.jsonl first, then DB with witness rows)
    ldr x0, [x23, #(WW_CHANGE + CH_PAGER)]
    mov x1, x19
    add x2, x23, #WW_HOLD
    bl SYM(pager_commit)
    cbnz x0, .wo_commit_err
    b 305f
302:
    add x0, x23, #WW_CHANGE
    add x1, x23, #WW_HOLD
    add x2, x23, #WW_NEW
    add x3, x25, #WX_HASH
    bl SYM(commit_export)
    cbnz x0, .wo_commit_err
    b 32f
305:
    ldr x9, [x23, #WW_EX_OUT]
    tbz x9, #2, 32f                 // !af_failed
    tbz x9, #3, 307f                // !af_need_hist
    ldr x10, [x23, #WW_HAS_JSONL]
    cbz x10, 307f
    bl SYM(setup_history_enabled)
    cbz x0, 307f
    mov x0, x19
    add x1, x23, #WW_OLD
    add x2, x23, #(WW_CHANGE + CH_NOW)
    bl SYM(history_keep)
307:
    add x0, x23, #WW_WARN
    bl w_append_note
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
    tbnz x25, #63, .wo_drop_common
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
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
    ldp x29, x30, [sp], #128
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
#define WR_EX_OUT       280    // u64: WEX out bits (0=db_write, 1=export, 2=af_failed, 3=af_need_hist)
#define WR_WARN         288    // STR: pre-formatted AUTO_FLUSH_FAILED stderr line
#define WR_HOLD         304    // HOLD (H_SIZE = 128)
#define WR_SIZE         (304 + H_SIZE)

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

// w_filter_deps_ptrs(x0 = const ISSUE *const *ptrs, x1 = uint64_t count, x2 = ISSUE *iss):
// Like w_filter_deps, keeping deps whose D_TARGET matches any ptrs[j]->I_ID or starts with "external:".
.p2align 2
w_filter_deps_ptrs:
    ldr w9, [x2, #I_NDEPS]
    cbz w9, 99f
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // ptrs
    mov x20, x1                     // count
    mov x21, x2                     // iss
    ldr x22, [x21, #I_DEPS]
    ldr w23, [x21, #I_NDEPS]
    mov x24, #0                     // i
    mov x25, #0                     // kept
    mov x26, #0                     // dst (lazy alloc)
1:  cmp x24, x23
    b.hs 8f
    add x9, x22, x24, lsl #7        // &deps[i]
    ldp x27, x28, [x9, #D_TARGET]
    // Scan ptrs[0..count-1] for matching I_ID
    mov x9, #0
11: cmp x9, x20
    b.hs 15f
    ldr x10, [x19, x9, lsl #3]
    ldp x0, x11, [x10, #I_ID]
    cmp x11, x28
    b.ne 12f
    stp x9, xzr, [sp, #-16]!
    mov x1, x27
    mov x2, x28
    bl SYM(k_equal)
    ldp x9, xzr, [sp], #16
    cbnz x0, 3f                     // found -> keep
12: add x9, x9, #1
    b 11b
15: // Check "external:" exact prefix
    mov x0, x27
    mov x1, x28
    ADDR x2, w_lit_ext
    mov x3, #9
    bl w_starts_bytes
    cbnz x0, 3f
    // Dropping dep[i]
    cbnz x26, 5f
    lsl x0, x23, #7
    bl SYM(arena_alloc)
    mov x26, x0
    mov x9, #0
2:  cmp x9, x25
    b.hs 5f
    add x10, x22, x9, lsl #7
    add x11, x26, x9, lsl #7
    ldp q0, q1, [x10]
    stp q0, q1, [x11]
    ldp q0, q1, [x10, #32]
    stp q0, q1, [x11, #32]
    ldp q0, q1, [x10, #64]
    stp q0, q1, [x11, #64]
    ldp q0, q1, [x10, #96]
    stp q0, q1, [x11, #96]
    add x9, x9, #1
    b 2b
3:  cbz x26, 4f
    add x10, x22, x24, lsl #7
    add x11, x26, x25, lsl #7
    ldp q0, q1, [x10]
    stp q0, q1, [x11]
    ldp q0, q1, [x10, #32]
    stp q0, q1, [x11, #32]
    ldp q0, q1, [x10, #64]
    stp q0, q1, [x11, #64]
    ldp q0, q1, [x10, #96]
    stp q0, q1, [x11, #96]
4:  add x25, x25, #1
5:  add x24, x24, #1
    b 1b
8:  cbz x26, 9f
    str x26, [x21, #I_DEPS]
    str w25, [x21, #I_NDEPS]
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
99: ret

// w_nodb_collect(x0 = WR *wr, x1 = const ISSUE ***ptrs_out, x2 = uint64_t *cnt_out):
// Merges WR_SET with WC_CHANGED (replacing existing IDs and appending newly created ones),
// omitting ephemeral/-wisp- issues.
.p2align 2
w_nodb_collect:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = uint8_t *matched
    // [sp, #104] = const ISSUE **all_ptrs
    // [sp, #112] = ptrs_out
    // [sp, #120] = cnt_out
    mov x19, x0                     // wr
    stp x1, x2, [sp, #112]
    ldr x20, [x19, #(WR_WC + WC_CHANGED)]
    ldr x21, [x19, #(WR_WC + WC_NCHANGED)]
    ldr x22, [x19, #(WR_SET + S_ISSUES)]
    ldr x23, [x19, #(WR_SET + S_COUNT)]

    mov x0, x21
    bl SYM(arena_alloc)
    str x0, [sp, #96]               // matched[nchanged]
    add x0, x23, x21
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [sp, #104]              // all_ptrs
    mov x24, #0                     // all_cnt

    // 1. Walk existing set.issues[0..set_cnt-1], skipping purged IDs and replacing any matching changed[k]
    mov x25, #0                     // i
1:  cmp x25, x23
    b.hs 4f
    mov x9, #ISSUE_SIZE
    madd x26, x25, x9, x22          // candidate = &set.issues[i]
    ADDR x9, SYM(w_purged_ids)
    ldp x0, x1, [x9]
    cbz x1, 15f
    add x2, x26, #I_ID
    bl w_str_in_list
    cbnz x0, 35f                    // purged by delete --hard -> omit!
15: mov x27, #0                     // k
2:  cmp x27, x21
    b.hs 3f
    ldr x28, [x20, x27, lsl #3]     // changed[k]
    ldp x0, x9, [x26, #I_ID]
    ldp x1, x2, [x28, #I_ID]
    cmp x9, x2
    b.ne 25f
    bl SYM(k_equal)
    cbz x0, 25f
    ldr x9, [sp, #96]
    mov w10, #1
    strb w10, [x9, x27]             // matched[k] = 1
    mov x26, x28
    b 3f
25: add x27, x27, #1
    b 2b
3:  // Skip wisps/ephemeral issues from JSONL export
    ldr w9, [x26, #I_BITS]
    tbnz w9, #2, 35f                // IB_WISP
    ldp x0, x1, [x26, #I_ID]
    bl SYM(id_is_wisp)
    cbnz x0, 35f
    ldr x9, [sp, #104]
    str x26, [x9, x24, lsl #3]
    add x24, x24, #1
35: add x25, x25, #1
    b 1b

4:  // 2. Append any unmatched (newly created) changed[k] that isn't a wisp/ephemeral
    mov x27, #0                     // k
5:  cmp x27, x21
    b.hs 6f
    ldr x9, [sp, #96]
    ldrb w10, [x9, x27]
    cbnz w10, 55f
    ldr x26, [x20, x27, lsl #3]
    ldr w9, [x26, #I_BITS]
    tbnz w9, #2, 55f                // IB_WISP
    ldp x0, x1, [x26, #I_ID]
    bl SYM(id_is_wisp)
    cbnz x0, 55f
    ldr x9, [sp, #104]
    str x26, [x9, x24, lsl #3]
    add x24, x24, #1
55: add x27, x27, #1
    b 5b

6:  ldp x9, x10, [sp, #112]
    ldr x11, [sp, #104]
    str x11, [x9]
    str x24, [x10]
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// w_nodb_export(x0 = WR *wr) -> 0 or NOT_MINE.
.p2align 2
w_nodb_export:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = all_ptrs, [sp, #56] = all_cnt
    mov x19, x0
    add x1, sp, #48
    add x2, sp, #56
    bl w_nodb_collect
    ldp x20, x21, [sp, #48]         // all_ptrs, all_cnt

    // Guard: no existing JSONL and 0 exportable issues -> let br handle
    cbnz x21, 65f
    ldr x9, [x19, #WR_HAS_JSONL]
    cbz x9, 95f

65: // Filter dangling deps against combined all_ptrs[0..all_cnt-1]
    mov x22, #0
7:  cmp x22, x21
    b.hs 8f
    mov x0, x20
    mov x1, x21
    ldr x2, [x20, x22, lsl #3]
    bl w_filter_deps_ptrs
    add x22, x22, #1
    b 7b

8:  // Serialize sorted JSONL via export_file
    add x0, x19, #WR_EMPTY
    mov x1, x20
    mov x2, x21
    add x3, x19, #WR_NEW
    bl SYM(export_file)
    b 99f
95: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// w_nodb_wisp_fail_core(x0 = SETUP *setup, x1 = const STR *old, x2 = const DATE *now, x3 = HOLD *hold, x4 = const ISSUES *all)
// -> br CONFIG_ERROR exit status (7), history_failed status, or NOT_MINE.
// Matches br --no-db export safety check when disk issues.jsonl contains wisp/ephemeral issues dropped on import:
// creates .br_history backup (if enabled), leaves issues.jsonl & last-touched untouched, drops hold, emits CONFIG_ERROR (exit 7).
.p2align 2
w_nodb_wisp_fail_core:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = { STR *old_ids, u64 old_cnt }
    // [sp, #112..127] = { SETUP *setup, const STR *old }
    // [sp, #128..143] = { const DATE *now, HOLD *hold }
    // [sp, #144..159] = STR err_str
    stp x0, x1, [sp, #112]
    stp x2, x3, [sp, #128]
    ldp x22, x23, [x4]              // all_ptrs, all_cnt

    // 1. Collect all unique IDs from raw disk issues.jsonl (including wisps)
    mov x0, x1
    add x1, sp, #96
    add x2, sp, #104
    bl SYM(export_old_ids)
    cbnz x0, 95f
    ldp x20, x21, [sp, #96]         // old_ids, old_cnt
    cbz x21, 95f

    // 2. missing = (old_ids \ all_ptrs) \ w_purged_ids
    lsl x0, x21, #4
    bl SYM(arena_alloc)
    mov x24, x0                     // missing[]
    mov x25, #0                     // miss_cnt
    mov x26, #0                     // i over old_ids
1:  cmp x26, x21
    b.hs 4f
    add x27, x20, x26, lsl #4       // &old_ids[i]
    ADDR x9, SYM(w_purged_ids)
    ldp x0, x1, [x9]
    cbz x1, 15f
    mov x2, x27
    bl w_str_in_list
    cbnz x0, 35f                    // intentionally purged -> not missing
15: mov x28, #0                     // j over all_ptrs
2:  cmp x28, x23
    b.hs 3f
    ldr x9, [x22, x28, lsl #3]
    ldp x0, x10, [x9, #I_ID]
    ldp x1, x11, [x27]
    cmp x10, x11
    b.ne 25f
    mov x2, x10
    bl SYM(k_equal)
    cbnz x0, 35f                    // present in db_ids -> not missing
25: add x28, x28, #1
    b 2b
3:  // Not in db_ids -> append to missing[]
    ldp x9, x10, [x27]
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1
35: add x26, x26, #1
    b 1b

4:  cbz x25, 95f                    // no missing IDs -> conservative NOT_MINE

    // 3. Format exact br Check 1 (db_cnt==0) or Check 2 (db_cnt>0) message BEFORE touching disk
    cbnz x23, 5f
    mov x0, x21                     // old_cnt (lines)
    add x1, sp, #144
    bl w_fmt_empty_db_err
    b 6f
5:  mov x0, x23                     // db_cnt
    mov x1, x21                     // jsonl_cnt
    mov x2, x24                     // missing
    mov x3, x25                     // miss_cnt
    add x4, sp, #144
    bl w_fmt_stale_db_err

6:  // Strip leading "Configuration error: " (21 bytes) because error_config prepends it
    ldp x26, x27, [sp, #144]
    cmp x27, #21
    b.lo 95f
    add x26, x26, #21
    sub x27, x27, #21

    // 4. Point of no return: create .br_history backup (if enabled), then emit CONFIG_ERROR (exit 7)
    bl SYM(setup_history_enabled)
    cbz x0, 7f
    ldp x0, x1, [sp, #112]          // setup, old
    ldr x2, [sp, #128]              // now
    bl SYM(history_keep)
    cbz x0, 7f
    // history_keep failed
    mov x28, x0
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_OUT_LEN]
    str xzr, [x9, #CTX_SNAP]
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
    ldr x0, [sp, #136]              // hold
    bl SYM(hold_drop)
    ldr x0, [sp, #112]              // setup
    mov x1, x28
    bl SYM(history_failed)
    b 99f

7:  ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_OUT_LEN]
    str xzr, [x9, #CTX_SNAP]
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
    ldr x0, [sp, #136]              // hold
    bl SYM(hold_drop)
    mov x0, x26
    mov x1, x27
    bl SYM(error_config)
    b 99f

95: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// w_nodb_wisp_fail(x0 = WR *wr) -> br CONFIG_ERROR exit status (7), history_failed status, or NOT_MINE.
.p2align 2
w_nodb_wisp_fail:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47] = ISSUES all
    mov x19, x0
    ldr x9, [x19, #WR_HAS_JSONL]
    cbz x9, 95f
    mov x0, x19
    add x1, sp, #32
    add x2, sp, #40
    bl w_nodb_collect
    ldr x0, [x19, #(WR_WC + WC_CHANGE + CH_SETUP)]
    add x1, x19, #WR_OLD
    add x2, x19, #(WR_WC + WC_CHANGE + CH_NOW)
    add x3, x19, #WR_HOLD
    add x4, sp, #32
    bl w_nodb_wisp_fail_core
    b 99f
95: mov x0, #NOT_MINE
99: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t write_run(SETUP *setup, uint64_t flags, int64_t (*cb)(WRITE_CTX *wc, void *more), void *more)
// flags: WRF_NO_EXPORT: a command that `br` exports nothing behind, not even what waited. WRF_EARLY: the command will fail before `br` gets to
// issues.jsonl, so that with --no-db its lock isn't taken. WRF_ARGS: with --no-db, `br` looks at the arguments before it reads issues.jsonl:
// cb(0, more) looks at them alone, and answers 0 (go on), a status with its error said, NOT_MINE, or -2: well done, and no need of the tracker.
// WRF_CONFIG: the callback asks for an unusable prefix by itself.
// WRF_TRIAL: everything but the storing. 0 if the same call without it has nothing in its way
// General 5-step write driver supporting multi-issue updates, no-ops (nchanged==0), optional last-touched,
// and exact lock staging (HOLD_TWO [+ HOLD_OPENERS_SH] initially; HOLD_ADD | HOLD_JSONL [+ HOLD_OPENERS_EX] only when nchanged > 0).
FN(write_run)
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = is_no_db
    // [sp, #104] = scratch (nflush flag)
    // [sp, #112] = the note before the arguments were looked at, [sp, #128] behind that, [sp, #144] length of the output, flags, [sp, #160] status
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
1:
    mov w0, #OPT_PORT_JSONL
    bl SYM(line_global)
    cbnz x0, .wr_not_mine

    ADDR x23, SYM(g_ctx)
    ldr x9, [x23, #CTX_FLAGS]
    ubfx x24, x9, #1, #1            // is_no_db
    str x24, [sp, #96]

    cbnz x24, 2f
    // DB mode: --allow-stale, --no-auto-import & SU_HAS_JSONL==0 handled cleanly
    b 3f
2:  // --no-db mode: require writable TMPDIR, and safe beads.db if present (SU_HAS_JSONL==0 -> empty issue set)
    bl w_has_temp
    cbz x0, .wr_not_mine
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 3f
    mov x0, x19
    mov x1, #0
    bl w_check_nodb_db
    cbnz x0, .wr_not_mine

3:  // Validate clock 0 <= sec <= 253402300799, ns < 1e9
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
    mov x27, #0
    cbnz x24, 35f
    tbz x20, #2, 34f                // WRF_ARGS: where nothing is imported first, they come before a database is made, too
    bl SYM(setup_words_early)
    cbz x0, 34f
    mov x27, #1
    b 351f
34: mov x0, x19
    bl SYM(write_makes_db)
    cbnz x0, .wr_not_mine
    ADDR x9, SYM(rw_policy_bad)
    ldr x9, [x9]
    cbnz x9, .wr_policy
    mov x0, x19
    bl w_precheck_ready
    cbnz x0, .wr_not_mine
    bl SYM(setup_words_found)       // the import had nothing against them
    cbz x0, 354f
35:
    tbz x20, #2, 354f               // WRF_ARGS
351: ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOTE]
    stp x10, x11, [sp, #112]
    ldr x25, [x9, #CTX_OUT_LEN]
    ldr x26, [x9, #CTX_FLAGS]
    mov x0, #0
    mov x1, x22
    blr x21
    cbz x0, 353f
    cmn x0, #1
    b.eq .wr_not_mine
    str x0, [sp, #160]
    ADDR x9, SYM(g_ctx)             // the lock comes first: only what that says can take its place
    ldp x10, x11, [x9, #CTX_NOTE]
    stp x10, x11, [sp, #128]
    ldr x10, [x9, #CTX_OUT_LEN]
    ldr x11, [x9, #CTX_FLAGS]
    stp x10, x11, [sp, #144]
    str x25, [x9, #CTX_OUT_LEN]
    str x26, [x9, #CTX_FLAGS]
    ldp x10, x11, [sp, #112]
    stp x10, x11, [x9, #CTX_NOTE]
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, x23, #WR_HOLD
    bl SYM(hold_take)
    cbnz x0, .wr_ret
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [sp, #128]
    stp x10, x11, [x9, #CTX_NOTE]
    ldp x10, x11, [sp, #144]
    str x10, [x9, #CTX_OUT_LEN]
    str x11, [x9, #CTX_FLAGS]
    ldr x0, [sp, #160]
    cmn x0, #2
    b.eq 32f
    b .wr_drop_rc
353: cbz x27, 354f
    mov x27, #0
    b 34b
354:
    // ---- Step 2: initial locks (HOLD_NO_DB for --no-db, HOLD_TWO | HOLD_OPENERS_SH for DB) ----
    mov x0, x19
    mov x9, #(HOLD_TWO | HOLD_OPENERS_SH)
    mov x10, #HOLD_NO_DB
    tbnz x20, #1, 355f              // WRF_EARLY
    bl SYM(file_jsonl_homeless)
    mov x9, #(HOLD_TWO | HOLD_OPENERS_SH)
    mov x10, #HOLD_NO_DB
    cbz x0, 36f
355: mov x10, #HOLD_TWO             // the lock of issues.jsonl lies in its folder, and only an export makes that
36: mov x0, x19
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
    ldp x25, x26, [x9, #CTX_NOW_SEC]    // as in write_one
    str x25, [x23, #(WR_WC + WC_CHANGE + CH_NOW)]
    str w26, [x23, #(WR_WC + WC_CHANGE + CH_NOW + 8)]

    cbz x24, 37f
    mov x0, x19
    mov x1, #1
    bl w_check_nodb_db
    cbnz x0, .wr_drop_not_mine
37:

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
    cbz x0, 105f
    mov x0, x19
    add x1, x23, #WR_OLD
    mov x2, #1
    bl SYM(nodb_refused)
    b .wr_drop_not_mine
105:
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
    mov x3, #TREES_NOTE
    mov x0, x19
    mov x1, x25
    mov x2, #0                      // history handled via AUTO_FLUSH_FAILED in w_db_export
    bl w_db_ready
    cbz x0, 18f
    cmn x0, #2                      // W_CERT_SETTLED_BAD?
    b.ne 181f
    str x25, [x19, #SU_OPENED]
    mov x0, x19
    add x1, x23, #WR_HOLD
    mov x2, x25                     // DB *db_out
    mov x3, #0
    bl w_handle_settled_cert
    cbnz x0, .wr_drop_not_mine
    b 18f
181: cmn x0, #5                     // W_TREE_DAMAGED?
    b.ne 182f
    mov x0, x19
    mov x1, #1                      // DMG_LOCKED
    bl SYM(damage_open_failed)
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, .wr_drop_not_mine
    ADDR x9, SYM(g_pending)
    ldr x9, [x9, #PN_IMAGE]
    cbnz x9, 185f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 185f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_CREATE
    b.eq 1815f
    cmp x0, #CMD_UPDATE
    b.eq 1815f
    cmp x0, #CMD_CLOSE
    b.eq 1815f
    cmp x0, #CMD_DEFER
    b.eq 1812f
    cmp x0, #CMD_LABEL_ADD
    b.ne 185f
1812: sub sp, sp, #16
    mov x1, x0
    mov x0, x25
    mov x2, sp
    bl SYM(damage_find_write_recovery_err)
    cbz x0, 1813f
    mov x0, x19
    add x1, x23, #WR_HOLD
    mov x2, #0
    mov x3, sp
    bl w_failed_write_recovery_body
    add sp, sp, #16
    b .wr_drop_not_mine
1813: add sp, sp, #16
    b 185f
1815: mov x0, x25
    bl SYM(damage_is_single_opener_root_bad)
    cbz x0, 185f
    str x25, [x19, #SU_OPENED]
    mov x0, x19
    add x1, x23, #WR_HOLD
    mov x2, x25
    mov x3, #0
    bl w_handle_settled_cert
    cbnz x0, .wr_drop_not_mine
    b 18f
182: cmn x0, #3                     // W_CERT_HEAD_EACCES?
    b.ne 184f
    bl w_emit_cert_head_eacces
    b .wr_drop_not_mine
184: cmn x0, #4                     // W_BAD_FORMAT_VER?
    b.ne 185f
    mov x0, x19
    mov x1, #1                      // DMG_LOCKED
    bl SYM(damage_open_failed)
    b .wr_drop_not_mine
185: bl SYM(line_cmd_id)
    mov x1, x0
    mov x0, x25
    bl SYM(damage_write_page_err)
    b .wr_drop_not_mine
18: str x25, [x19, #SU_OPENED]
    tbz x20, #4, 188f               // WRF_CONFIG: the callback says what is wrong with the prefix
    bl SYM(setup_prefix_unusable)
    cbnz x0, 189f
188: mov x0, x19
    bl SYM(config_refused)
    cbnz x0, .wr_drop_rc
189:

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
    ADDR x9, SYM(w_purged_ids)
    stp xzr, xzr, [x9]
    add x0, x23, #WR_WC
    mov x1, x22                     // more
    blr x21                         // cb(wc, more)
    cbz x0, 19f
    ADDR x9, SYM(w_half)                 // an error behind what `br` had stored by then: that is stored, and nothing exported
    ldr x10, [x9]
    cbz x10, .wr_drop_rc
    str x0, [x9]
    mov x10, #1
    str x10, [x23, #(WR_WC + WC_NO_FLUSH)]
    stp xzr, xzr, [x23, #(WR_WC + WC_TOUCHED)]
19: bl SYM(hurt_left)
    cbnz x0, .wr_drop_rc
    ldr x25, [x23, #(WR_WC + WC_NCHANGED)]
    ldr x24, [sp, #96]              // is_no_db
    cbz x24, .wr_export_db

    // --no-db write: 0 changes AND 0 purged -> pure no-op; otherwise merges/omits into issues.jsonl (S12.11)
    cbnz x25, 24f
    ADDR x9, SYM(w_purged_ids)
    ldr x9, [x9, #8]
    cbz x9, .wr_noop
24: ldr x9, [x23, #(WR_WC + WC_HAS_WISP)]
    cbz x9, 25f
    mov x0, x23
    bl w_nodb_wisp_fail
    cmn x0, #1
    b.eq .wr_drop_not_mine
    b .wr_ret                       // w_nodb_wisp_fail already dropped hold & emitted error

25: mov x0, x23
    bl w_nodb_export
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
    ldr x11, [x26, #WX_OUT]
    str x11, [x23, #WR_EX_OUT]
    ldp x9, x10, [x26, #WX_WARN]
    stp x9, x10, [x23, #WR_WARN]
    cbz x11, .wr_noop               // nothing written to DB, nothing exported, no warning

    // ---- Step 4: upgrade DB locks for actual disk commit, then history -> DB -> JSONL -> last-touched ----
.wr_step4:
    tbnz x20, #3, 32f               // WRF_TRIAL
    ldr x24, [sp, #96]              // is_no_db
    cbz x24, 27f
    tbnz x20, #1, 295f              // WRF_EARLY
    ldr x9, [x23, #(WR_HOLD + H_FD_JSONL)]
    tbz x9, #63, 295f
    mov x0, x19                     // its folder wasn't there
    bl SYM(file_make_jsonl_folder)
    cbnz x0, .wr_drop_not_mine
    mov x0, x19
    mov x1, #(HOLD_ADD | HOLD_JSONL)
    add x2, x23, #WR_HOLD
    bl SYM(hold_take)
    cbnz x0, .wr_drop_rc
    b 295f
27: ldr x11, [x23, #WR_EX_OUT]
    mov x1, #0
    tbz x11, #0, 28f
    mov x1, #(HOLD_OPENERS_EX | HOLD_OPENERS_TRY)
28: mov x9, #26                     // bit 1 (did_export) | bit 3 (af_need_hist) | bit 4 (af_need_jsonl_lock)
    tst x11, x9
    b.eq 285f
    orr x1, x1, #HOLD_JSONL
285:
    cbz x1, 286f
    orr x1, x1, #HOLD_ADD
    mov x0, x19
    add x2, x23, #WR_HOLD
    bl SYM(hold_take)
    cbnz x0, .wr_drop_rc

286:
    ldr x9, [sp, #96]
    cbnz x9, 2861f
    ldr x11, [x23, #WR_EX_OUT]
    tbz x11, #0, 2861f
    ldr x0, [x23, #(WR_WC + WC_CHANGE + CH_PAGER)]
    mov x1, x19
    add x2, x23, #WR_HOLD
    bl SYM(commit_ahead)            // SQLite's own lock, before the first change
    cbnz x0, .wr_commit_err
2861:
    ldr x9, [x23, #(WR_WC + WC_NO_FLUSH)]
    cbnz x9, 29f
    ldr x11, [x23, #WR_EX_OUT]
    tbz x11, #5, 287f               // !af_sync_failed
    mov x10, #1
    ADDR x9, SYM(g_sync)            // tell main.S::sync_settle we handled .sync.lock
    str x10, [x9, #16]
    b 29f
287:
    mov x0, x19
    add x1, x23, #WR_HOLD
    bl SYM(sync_lock)
    cbnz x0, .wr_drop_not_mine

29: ldr x11, [x23, #WR_EX_OUT]
    tbnz x11, #2, 305f              // af_failed -> commit DB first, then optional history_keep + warning
    tbz x11, #1, 305f               // !did_export -> skip history_keep
295:
    ldr x11, [x23, #WR_HAS_JSONL]
    cbz x11, 305f                   // no existing file -> no history copy
    bl SYM(setup_history_enabled)
    cbz x0, 305f                    // config disabled history (e.g. no-history: true)
30: mov x0, x19
    add x1, x23, #WR_OLD
    add x2, x23, #(WR_WC + WC_CHANGE + CH_NOW)
    bl SYM(history_keep)
    cbnz x0, .wr_history_err

305:
    ldr x24, [sp, #96]
    cbnz x24, 31f
    ldr x11, [x23, #WR_EX_OUT]
    tbz x11, #0, 306f               // !did_db_write
    mov x0, x19
    bl w_prep_orphan_commit
    ldr x11, [x23, #WR_EX_OUT]
    tbnz x11, #1, 3055f             // did_export -> commit_export (issues.jsonl first, then DB with witness rows)
    ldr x0, [x23, #(WR_WC + WC_CHANGE + CH_PAGER)]
    mov x1, x19
    add x2, x23, #WR_HOLD
    bl SYM(pager_commit)
    cbnz x0, .wr_commit_err
    b 306f
3055:
    add x0, x23, #(WR_WC + WC_CHANGE)
    add x1, x23, #WR_HOLD
    add x2, x23, #WR_NEW
    add x3, x26, #WX_HASH
    bl SYM(commit_export)
    cbnz x0, .wr_commit_err
    b .wr_noop
306:
    ldr x11, [x23, #WR_EX_OUT]
    tbz x11, #2, .wr_noop           // !af_failed
    tbz x11, #3, 307f               // !af_need_hist
    ldr x10, [x23, #WR_HAS_JSONL]
    cbz x10, 307f
    bl SYM(setup_history_enabled)
    cbz x0, 307f
    mov x0, x19
    add x1, x23, #WR_OLD
    add x2, x23, #(WR_WC + WC_CHANGE + CH_NOW)
    bl SYM(history_keep)
307:
    add x0, x23, #WR_WARN
    bl w_append_note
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
    ADDR x10, SYM(w_half)
    ldr x0, [x10]
    cbnz x0, .wr_drop_rc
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

.wr_policy:                         // there is something to import, but `br` refuses the policy first, under the two locks of its start
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, x23, #WR_HOLD
    bl SYM(hold_take)
    cbnz x0, .wr_ret
    mov x0, x19
    add x1, sp, #104
    bl SYM(policy_load)
    cmp x0, #0
    b.gt .wr_drop_rc
    b .wr_drop_not_mine

.wr_not_mine:
    mov x0, #NOT_MINE
.wr_ret:
    ADDR x9, SYM(w_purged_ids)
    stp xzr, xzr, [x9]
    ADDR x9, SYM(w_half)
    str xzr, [x9]
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret
END(write_run)

// Hard-delete purge hook for write_run (additive, lane 5)
BSS_SYM(w_purged_ids, 16, 3)
BSS_SYM(w_half, 8, 3)               // 1, then the status, while write_run stores what came before an error

// void write_half(void): said by a callback of write_run that answers with an error's status. What it has changed is stored all the same, since
// `br` had stored it when it met the error. Nothing is exported, and last-touched stays. A mark that this put on the cache of what is blocked
// stays, too: the next command makes that anew.
FN(write_half)
    ADDR x9, SYM(w_half)
    mov x10, #1
    str x10, [x9]
    ADDR x9, SYM(tb_leave_stale)
    str x10, [x9]
    ret
END(write_half)

// void write_set_purged(const STR *ids, uint64_t count)
// Registers issue IDs purged by the current write_run callback so --no-db export omits them
// and DB --no-auto-flush knows a mutation occurred even when WC_NCHANGED == 0. Cleared on write_run exit.
FN(write_set_purged)
    ADDR x9, SYM(w_purged_ids)
    stp x0, x1, [x9]
    ret
END(write_set_purged)

NOTE_STACK
