// commit.S (arm64): crash-safe SQLite database commit for pager_commit (fta-fyk.3.2).
// Writes the modified PAGER pages to disk so that a kill at any syscall leaves either the exact state before
// or the exact state after, readable and writable by both br 0.7.6 and sqlite3.
// Safe replacement order (SPEC.md S13.7, S42; beads_rattle shell/src/sqlwrite.rt::put_in_place):
//   1. Ensure exclusive database opener lease (HOLD_OPENERS_EX) so no peer holds old files open.
//   2. Determine target file mode (kept_mode: preserve existing schema-19 mode, else 0600).
//   3. Write & fsync new complete DB image into a sibling temp file BEFORE touching any live file.
//   4. If the existing DB has committed WAL frames, write & fsync the merged OLD image into a sibling
//      temp file, rename it over beads.db, and fsync the parent folder (so beads.db holds the old state alone).
//   5. Remove -wal, fsync parent folder (NEVER remove -shm before -wal is durably gone), then remove
//      -shm, -journal, -wal-cert, -wal-cert-head, and fsync parent folder.
//   6. Atomically rename the new DB temp file over beads.db and fsync parent folder.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "page.h"
#include "hold.h"
#include "line.h"
#include "inplace.h"

#define S_IFMT         0xF000
#define S_IFREG        0x8000
#define E_INTR         4
#define E_IO           5
#define E_INVAL        22
#define E_ROFS         30
#define WBUF_SIZE      65536
#define SQLITE_VER_NUM 3052000

.macro C_LOAD_MODE dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_MODE_OFF]
#else
    ldr \dst, [\base, #STAT_MODE_OFF]
#endif
.endm

RODATA
c_sqlite_magic:    .ascii "SQLite format 3\0"
c_hex_digits:      .ascii "0123456789abcdef"
c_dot:             .asciz "."
c_slash:           .asciz "/"
TEXT_LIT c_mid_new, ".new."
TEXT_LIT c_mid_old, ".old."
c_suf_wal:         .asciz "-wal"
c_suf_shm:         .asciz "-shm"
c_suf_journal:     .asciz "-journal"
c_suf_cert:        .asciz "-wal-cert"
c_suf_cert_head:   .asciz "-wal-cert-head"
c_suf_gate:        .asciz "-fsqlite-ns-gate"
c_suf_use:         .asciz "-fsqlite-ns-use"
#ifdef OS_WIN
c_suf_lock_res:    .asciz "-lock-reserved"
c_suf_lock_pen:    .asciz "-lock-pending"
c_suf_lock_sh:     .asciz "-lock-shared"
#endif
c_suf_state:       .asciz ".fsqlite-migration-state"
c_env_skip:        .asciz "FRANKENSQLITE_SKIP_MIGRATION="
TEXT_LIT c_state_1, "{\n  \"last_upgrade_version\": 1,\n  \"last_run_at\": "
TEXT_LIT c_state_2, ",\n  \"repairs_applied\": []\n}"
c_use_head:        .ascii "FSQLNS01\001\001"

TEXT

// ============================================================================
// Local helpers
// ============================================================================

// c_memcpy(dst, src, n): returns dst + n
c_memcpy:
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

// c_memzero(dst, n): zeroes n bytes, returns dst + n
c_memzero:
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

// c_copy_c(dst, cstr): copies including NUL, returns ptr to NUL
c_copy_c:
1:  ldrb w9, [x1], #1
    strb w9, [x0], #1
    cbnz w9, 1b
    sub x0, x0, #1
    ret

// c_put_dec(dst, val): unsigned decimal, returns dst + digits
c_put_dec:
    mov x9, x0
    mov x10, x1
    mov x11, #10
    cbnz x10, 1f
    mov w12, #'0'
    strb w12, [x9], #1
    mov x0, x9
    ret
1:  mov x12, x9
2:  cbz x10, 3f
    udiv x13, x10, x11
    msub x14, x13, x11, x10
    add w14, w14, #'0'
    strb w14, [x9], #1
    mov x10, x13
    b 2b
3:  mov x0, x9
    sub x13, x9, #1
4:  cmp x12, x13
    b.hs 5f
    ldrb w14, [x12]
    ldrb w15, [x13]
    strb w15, [x12], #1
    strb w14, [x13], #-1
    b 4b
5:  ret

// c_put_hex64(dst, val): writes 16 lowercase hex digits, returns dst + 16
c_put_hex64:
    ADDR x9, c_hex_digits
    add x10, x0, #16
    mov x11, x10
1:  cmp x11, x0
    b.ls 2f
    sub x11, x11, #1
    and x12, x1, #15
    ldrb w13, [x9, x12]
    strb w13, [x11]
    lsr x1, x1, #4
    b 1b
2:  mov x0, x10
    ret

// c_open_retry(path, flags, mode)
c_open_retry:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
1:  mov x0, x19
    mov x1, x20
    mov x2, x21
    bl SYM(sys_open)
    cmn x0, #E_INTR
    b.eq 1b
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// c_fsync_retry(fd)
c_fsync_retry:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
1:  mov x0, x19
    bl SYM(sys_fsync)
    cmn x0, #E_INTR
    b.eq 1b
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// c_fsync_dir(const char *dir_path): fsyncs parent folder (best-effort on filesystems that return EINVAL/EROFS)
c_fsync_dir:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    NUMBER w1, (O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl c_open_retry
    tbnz x0, #63, 1f
    mov x19, x0
    bl c_fsync_retry
    mov x0, x19
    bl SYM(sys_close)
1:  mov x0, #0
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// c_split_path(const char *path, uint64_t len, STR *parent_out, STR *base_out)
c_split_path:
    mov x9, x1
1:  cbz x9, 2f
    sub x9, x9, #1
    ldrb w10, [x0, x9]
    cmp w10, #'/'
    b.eq 12f
#ifdef OS_WIN
    cmp w10, #'\\'
    b.ne 1b
12:
#else
    b.ne 1b
12:
#endif
    cbnz x9, 15f
    ADDR x10, c_slash
    mov x11, #1
    stp x10, x11, [x2]
    b 16f
15:
#ifdef OS_WIN
    mov x11, x9
    cmp x11, #2
    b.ne 155f
    ldrb w10, [x0, #1]
    cmp w10, #':'
    cinc x11, x11, eq
155: stp x0, x11, [x2]
#else
    stp x0, x9, [x2]
#endif
16: add x10, x0, x9
    add x10, x10, #1
    sub x11, x1, x9
    sub x11, x11, #1
    stp x10, x11, [x3]
    ret
2:  ADDR x10, c_dot
    mov x11, #1
    stp x10, x11, [x2]
    stp x0, x1, [x3]
    ret

// c_kept_mode(const char *target): matches sqlwrite.rt::kept_mode.
// Returns mode (0600 for missing, non-regular, or schema < 19; else existing mode & 07777).
c_kept_mode:
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..95]: 64-byte header read buf
    // [sp, #112..]:  stat buf
    mov x19, x0                     // target
    add x1, sp, #112
    bl SYM(sys_stat)
    tbnz x0, #63, .Lkm_600
    add x9, sp, #112
    C_LOAD_MODE w20, x9
    and w10, w20, #S_IFMT
    cmp w10, #S_IFREG
    b.ne .Lkm_600
    and w20, w20, #07777
    // Inspect first 64 bytes for older SQLite schema (user_version < 19)
    mov x0, x19
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl c_open_retry
    tbnz x0, #63, .Lkm_keep
    mov x19, x0                     // fd
    add x1, sp, #32
    mov x2, #64
    mov x3, #0
    bl SYM(sys_pread)
    str x0, [sp, #96]               // how many bytes there were
    mov x0, x19
    bl SYM(sys_close)
    ldr x9, [sp, #96]
    cmp x9, #64
    b.ne .Lkm_keep
    ADDR x10, c_sqlite_magic
    ldp x11, x12, [sp, #32]
    ldp x13, x14, [x10]
    cmp x11, x13
    ccmp x12, x14, #0, eq
    b.ne .Lkm_keep
    ldr w11, [sp, #92]              // offset 32 + 60 = 92 (user_version)
    rev w11, w11
    cmp w11, #19
    b.lo .Lkm_600
.Lkm_keep:
    mov w0, w20
    b .Lkm_ret
.Lkm_600:
    mov w0, #0600
.Lkm_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret

// c_create_tmp(const STR *parent, const STR *base, const uint8_t *mid, uint64_t mid_len, uint64_t mode)
// Wait: we also need path_out! Bundle via x0 = spec ptr (48 bytes):
//   +0:  parent STR*
//   +8:  base STR*
//   +16: mid ptr
//   +24: mid_len u64
//   +32: mode u64
//   +40: path_out char** (arena NUL-terminated path written here)
// Returns fd (>= 0) on success, or -errno.
c_create_tmp:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..87]: rnd u64
    mov x19, x0                     // spec
    ldr x20, [x19, #0]              // parent STR*
    ldr x21, [x19, #8]              // base STR*
    ldr x9, [x20, #8]               // parent.n
    ldr x10, [x21, #8]              // base.n
    ldr x11, [x19, #24]             // mid_len
    add x0, x9, x10
    add x0, x0, x11
    add x0, x0, #64
    bl SYM(arena_alloc)
    mov x22, x0                     // tmp_path
    bl SYM(sys_getpid)
    mov x23, x0                     // pid
    mov x24, #0                     // attempt 0..15

.Lct_try:
    cmp x24, #16
    b.hs .Lct_exist
    add x0, sp, #80
    mov x1, #8
    bl SYM(sys_random)
    tbnz x0, #63, .Lct_ret
    mov x0, x22
    ldp x1, x2, [x20]               // parent
    bl c_memcpy
    // Don't double-slash if parent ends with separator
    ldp x9, x10, [x20]
#ifdef OS_WIN
    cbz x10, 1f
    sub x11, x10, #1
    ldrb w11, [x9, x11]
    cmp w11, #'\\'
    b.eq 2f
    CMP_SEP w11
    b.eq 2f
1:  mov w11, #'\\'
#else
    cmp x10, #1
    b.ne 1f
    ldrb w11, [x9]
    CMP_SEP w11
    b.eq 2f
1:  mov w11, #SEP
#endif
    strb w11, [x0], #1
2:  mov w11, #'.'
    strb w11, [x0], #1
    ldp x1, x2, [x21]               // base
    bl c_memcpy
    ldp x1, x2, [x19, #16]          // mid, mid_len
    bl c_memcpy
    mov x1, x23
    bl c_put_dec
    mov w11, #'.'
    strb w11, [x0], #1
    ldr x1, [sp, #80]
    bl c_put_hex64
    strb wzr, [x0]

    mov x0, x22
    NUMBER w1, (O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC)
    ldr x2, [x19, #32]              // mode
    bl c_open_retry
    cmn x0, #E_EXIST
    b.ne 3f
    add x24, x24, #1
    b .Lct_try
3:  tbnz x0, #63, .Lct_ret
    mov x25, x0                     // fd
    mov x0, x22
    ldr x1, [x19, #32]
    bl SYM(sys_chmod)
    tbnz x0, #63, 4f
    ldr x9, [x19, #40]
    str x22, [x9]
    mov x0, x25
    b .Lct_ret
4:  mov x26, x0
    mov x0, x25
    bl SYM(sys_close)
    mov x0, x22
    bl SYM(sys_unlink)
    mov x0, x26
    b .Lct_ret
.Lct_exist:
    mov x0, #-E_EXIST
.Lct_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// c_first_page(uint8_t *page, uint64_t page_count, const PAGER *pager or 0): what the header of the file says, on a copy of page 1
FN(commit_first_page)
c_first_page:
    // Always ensure db_size_pages (offset 28) matches exact written page_count
    rev w9, w1
    str w9, [x0, #28]
    cbz x2, 9f
    // Standalone NEW DB without WAL: set rollback journal mode 1/1 (sqlwrite.rt)
    mov w9, #1
    strb w9, [x0, #18]
    strb w9, [x0, #19]
    // Ensure sqlite_version_number (offset 96) is non-zero
    ldr w9, [x0, #96]
    cbnz w9, 1f
    NUMBER w9, SQLITE_VER_NUM
    rev w9, w9
    str w9, [x0, #96]
1:  // If pager wasn't marked PGF_MODIFIED and isn't PGF_NO_COUNTER, bump file_change_counter & version_valid_for
    ldr w9, [x2, #PG_FLAGS]
    tst w9, #(PGF_MODIFIED | PGF_NO_COUNTER)
    b.ne 9f
    ldr w10, [x0, #24]
    rev w10, w10
    add w10, w10, #1
    rev w10, w10
    str w10, [x0, #24]
    str w10, [x0, #92]
9:  ret

// ============================================================================
// issues.jsonl beside its database. The database's metadata says which file it agrees with: jsonl_mtime, jsonl_size and jsonl_fast_witness
// (its hash, size, times, device and inode). These are known only when the file is in its place, so it goes first, as with `br`. If the
// machine stops between the two, the file is the newer one, and the next command imports it.
// ============================================================================
#define CF_CHANGE    0      // CHANGE *
#define CF_FILE      8      // const STR *: the new issues.jsonl
#define CF_HASH      16     // const uint8_t[32]: of it

RODATA
c_key_mtime:       .ascii "jsonl_mtime"
c_key_size:        .ascii "jsonl_size"
c_key_witness:     .ascii "jsonl_fast_witness"
c_sync_name:       .ascii SEP_S ".sync.lock\0"
c_sync_cmds:       // the commands with an export behind them (is_mutating_command); `create` has its own, without this lock
    .byte CMD_Q, CMD_UPDATE, CMD_CLOSE, CMD_REOPEN, CMD_DEFER, CMD_UNDEFER, CMD_DELETE, CMD_COMMENTS_ADD, CMD_DEP_ADD, CMD_DEP_REMOVE
    .byte CMD_DEP_IMPORT, CMD_LABEL_ADD, CMD_LABEL_REMOVE, CMD_LABEL_RENAME, CMD_ORPHANS, CMD_EPIC_CLOSE_ELIGIBLE, 0xff
RELRO
.p2align 3
c_rows:            // in br's order: key, its length, where its text is in the frame of c_put_file
    .quad c_key_mtime, 11, 64
    .quad c_key_size, 10, 80
    .quad c_key_witness, 18, 48
TEXT
BSS_SYM(g_sync, 24, 3)              // STR: the tracker's folder. u64: 1 if this command had .sync.lock already, or doesn't want it (epic --dry-run)

// c_put_file(const CF_* *file, const char *tmp, PAGER *pager, uint8_t *wbuf): issues.jsonl into its place, its rows into the database, and
// what that changes into the new database's file `tmp`, which is complete up to this and not yet synced. 0 or -errno. With tmp 0 only into the pager's pages.
FN(commit_put_file)
c_put_file:
    stp x29, x30, [sp, #-240]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48], [sp, #64], [sp, #80] = STR witness, mtime, size
    // [sp, #96] = STR key or hash, [sp, #112..175] = the hash in hex
    stp x23, x24, [sp, #176]
    stp x25, x26, [sp, #192]
    str x27, [sp, #208]
    mov x19, x0                     // file
    mov x20, x1                     // tmp
    mov x21, x2                     // pager
    mov x22, x3                     // wbuf
    mov x26, #-1                    // fd
    ldr x9, [x19, #CF_CHANGE]
    ldr x9, [x9, #16]               // CH_SETUP
    ldr x0, [x9, #SU_JSONL]
    str x0, [sp, #216]
    ldr x9, [x19, #CF_FILE]
    ldp x1, x2, [x9]
    bl SYM(file_put)
    cbnz x0, 9f

    ldr x0, [x19, #CF_HASH]
    add x1, sp, #112
    bl SYM(hex32)
    add x9, sp, #112
    mov x10, #64
    stp x9, x10, [sp, #96]
    ldr x0, [sp, #216]
    add x1, sp, #96
    add x2, sp, #48
    add x3, sp, #64
    add x4, sp, #80
    bl SYM(jsonl_witness)
    mov x27, #0                     // 1 if the rows are in the database's pages
    cbnz x0, 3f                     // somebody took it away: the rows stay those of the file before, and the next command looks again
    ADDR x23, c_rows
    mov x24, #3
2:  ldp x9, x10, [x23]
    stp x9, x10, [sp, #96]
    ldr x9, [x23, #16]
    ldr x0, [x19, #CF_CHANGE]
    add x1, sp, #96
    add x2, sp, x9
    bl SYM(change_metadata)
    cbnz x0, 3f                     // the database is written without them: sound, and the next command looks again
    add x23, x23, #24
    sub x24, x24, #1
    cbnz x24, 2b
    mov x27, #1

3:  mov x0, #0
    cbz x20, 9f
    mov x0, x20
    NUMBER w1, (O_RDWR | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl c_open_retry
    tbnz x0, #63, 9f
    mov x26, x0
    cbz x27, 7f
    ldr x23, [x21, #PG_PAGE_SIZE]
    ldr x24, [x21, #PG_DIRTY]
    ldr w25, [x21, #PG_NDIRTY]
    mov x27, #1                     // page 1 always: its header has the count of pages
    b 5f
4:  cbz x25, 7f
    sub x25, x25, #1
    ldr w27, [x24], #4
    cmp x27, #1
    b.eq 4b
5:  mov x0, x21
    mov x1, x27
    bl SYM(pager_read)
    cbz x0, 8f
    mov x1, x0
    mov x0, x22
    mov x2, x23
    bl c_memcpy
    cmp x27, #1
    b.ne 6f
    mov x0, x22
    ldr w1, [x21, #PG_PAGE_COUNT]
    mov x2, x21
    bl c_first_page
#ifndef OS_WIN
    mov w9, #0x0202                 // as in c_write_pages
    strh w9, [x22, #18]
#endif
6:  mov x0, x26
    mov x1, x22
    mov x2, x23
    sub x3, x27, #1
    mul x3, x3, x23
    bl SYM(sys_pwrite)
    tbnz x0, #63, 9f
    cmp x0, x23
    b.ne 8f
    b 4b
7:  mov x0, x26
    bl c_fsync_retry
    b 9f
8:  mov x0, #-E_IO
9:  mov x19, x0
    tbnz x26, #63, 10f
    mov x0, x26
    bl SYM(sys_close)
10: mov x0, x19
    ldr x27, [sp, #208]
    ldp x25, x26, [sp, #192]
    ldp x23, x24, [sp, #176]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #240
    ret

// int64_t sync_lock(SETUP *setup, HOLD *hold): .beads/.sync.lock for the export behind a command, as `br` takes it (try_sync_lock: made if it
// isn't there, links followed, no waiting). 0 if it is held now, or if this command has no such export. 1 if somebody else has it, and
// -errno if it can't be opened: `br` then leaves issues.jsonl as it is, and says so (AUTO_FLUSH_FAILED). hold_drop gives it back.
FN(sync_lock)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    mov x20, x0
    ldr x9, [x1, #H_FD_SYNC]
    tbz x9, #63, 8f                 // held already
    bl SYM(line_cmd_id)
    mov x9, x0
    ADDR x10, c_sync_cmds
1:  ldrb w11, [x10], #1
    cmp w11, #0xff
    b.eq 8f
    cmp x11, x9
    b.ne 1b
    ldp x0, x1, [x20, #SU_DIR]
    bl c_sync_open
    tbnz x0, #63, 9f
    mov x20, x0
    mov x1, #(LOCK_EX | LOCK_NB)
    bl SYM(sys_flock)
    cbnz x0, 7f
    str x20, [x19, #H_FD_SYNC]
    ldr x9, [x19, #H_HELD]
    orr x9, x9, #HOLD_SYNC
    str x9, [x19, #H_HELD]
    mov x9, #1
    ADDR x10, SYM(g_sync)
    str x9, [x10, #16]
8:  mov x0, #0
    b 9f
7:  mov x19, x0
    mov x0, x20
    bl SYM(sys_close)
    cmn x19, #E_WOULDBLOCK
    cset x0, eq
    csel x0, x0, x19, eq
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(sync_lock)

// c_sync_open(const uint8_t *dir, uint64_t n): the lock's file, or -errno
c_sync_open:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    add x0, x1, #16
    bl SYM(arena_alloc)
    mov x21, x0
    mov x1, x19
    mov x2, x20
    bl c_memcpy
    add x0, x21, x20
    ADDR x1, c_sync_name
    bl c_copy_c
    mov x0, x21
    NUMBER w1, (O_RDWR | O_CREAT | O_CLOEXEC)
    mov x2, #0666
    bl c_open_retry
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t commit_export(CHANGE *change, HOLD *hold, const STR *file, const uint8_t hash[32]): the end of a write that has an export:
// issues.jsonl, then the database with the rows about it. `hash` is the file's jsonl_content_hash. 0 or -errno.
FN(commit_export)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x0, x2, [sp, #(16 + CF_CHANGE)]
    str x3, [sp, #(16 + CF_HASH)]
    mov x2, x1
    ldr x1, [x0, #16]               // CH_SETUP
    ldr x0, [x0]                    // CH_PAGER
    add x3, sp, #16
    bl c_commit
    ldp x29, x30, [sp], #48
    ret
END(commit_export)

// c_write_pages(int64_t fd, void *src_obj, uint64_t is_pager, uint8_t *wbuf, uint64_t count_and_ps)
// Better: x0 = fd, x1 = src_obj (PAGER* if is_pager=1, DB* if is_pager=0), x2 = is_pager, x3 = wbuf (WBUF_SIZE).
// is_pager = 2: a PAGER whose changed pages are written once more before the file counts (c_put_file), so no fsync yet.
// Streams pages 1..page_count, applying standalone rollback-mode header updates on page 1 when is_pager=1
// (and syncing page_count on page 1 when is_pager=0), then fsyncs and closes fd.
// Returns 0 or -errno (always closes fd).
c_write_pages:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // fd
    mov x20, x1                     // pager or db
    mov x21, x2                     // is_pager (1=PAGER, 0=DB)
    mov x22, x3                     // wbuf
    cbz x21, 1f
    ldr x23, [x20, #PG_PAGE_SIZE]
    ldr w24, [x20, #PG_PAGE_COUNT]
    b 2f
1:  ldr x23, [x20, #DB_PAGE_SIZE]
    ldr x24, [x20, #DB_PAGE_COUNT]
2:  mov x25, #1                     // pgno = 1..page_count
    mov x26, #0                     // wbuf_used

.Lwp_loop:
    cmp x25, x24
    b.hi .Lwp_flush_final
    // If wbuf_used + page_size > WBUF_SIZE, flush first
    add x9, x26, x23
    cmp x9, #WBUF_SIZE
    b.ls 3f
    mov x0, x19
    mov x1, x22
    mov x2, x26
    bl SYM(write_all)
    tbnz x0, #63, .Lwp_fail
    mov x26, #0

3:  // Read page x25
    mov x0, x20
    mov x1, x25
    cbz x21, 31f
    bl SYM(pager_read)
    b 32f
31: bl SYM(db_page)
32: add x27, x22, x26               // dst = wbuf + wbuf_used
    cbnz x0, 33f
    // Missing page: page 1 missing is fatal; sparse page > 1 is zero-filled (store.rt::pages)
    cmp x25, #1
    b.eq .Lwp_ioerr
    mov x0, x27
    mov x1, x23
    bl c_memzero
    b 34f
33: mov x1, x0
    mov x0, x27
    mov x2, x23
    bl c_memcpy

34: // Patch page 1 header cleanly in our write buffer copy
    cmp x25, #1
    b.ne .Lwp_next
    mov x0, x27
    mov x1, x24
    mov x2, #0                      // for merged OLD file, preserve its original header version & change_counter
    cbz x21, 35f
    mov x2, x20
35: bl c_first_page
#ifndef OS_WIN
    cbz x21, .Lwp_next              // a new beads.db has a -wal, as `br`'s has: commit_new_log makes it
    cmp x21, #3
    b.eq .Lwp_next                  // a copy has none
    mov w9, #0x0202
    strh w9, [x27, #18]
#endif

.Lwp_next:
    add x26, x26, x23
    add x25, x25, #1
    b .Lwp_loop

.Lwp_flush_final:
    cbz x26, 4f
    mov x0, x19
    mov x1, x22
    mov x2, x26
    bl SYM(write_all)
    tbnz x0, #63, .Lwp_fail
4:  cmp x21, #2
    b.eq 5f
    mov x0, x19
    bl c_fsync_retry
    tbnz x0, #63, .Lwp_fail
5:  mov x0, x19
    bl SYM(sys_close)
    b .Lwp_ret

.Lwp_ioerr:
    mov x0, #-E_IO
.Lwp_fail:
    mov x28, x0
    mov x0, x19
    bl SYM(sys_close)
    mov x0, x28
.Lwp_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// The engine's own two locks on a database, "-fsqlite-ns-gate" and "-fsqlite-ns-use". br takes them behind the lease, so no br has them
// while we have that one alone; another program with the same engine, which knows nothing of the lease, may.
#define ENGINE_WAIT 3000            // times 10 ms, as long as for the other locks

// c_engine(x0 = the database's path in a buffer, x1 = its end there, x2 = int64_t fds[2..5]): all alone, -1 for a file that isn't there.
// On Windows, also respects FrankenSQLite's -lock-reserved/-lock-pending/-lock-shared sidecars using advisory-lock's byte u64::MAX (len 1).
// 0, or -E_WOULDBLOCK if somebody keeps one. The caller closes them. Beside others (g_beside) only the second one, and not alone.
c_engine:
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x9, #-1
    stp x9, x9, [x21]
#ifdef OS_WIN
    stp x9, x9, [x21, #16]
    str x9, [x21, #32]
#endif
    ADDR x1, c_suf_gate
    mov x23, #0
#ifndef OS_WIN
    ADDR x9, SYM(g_beside)
    ldr x9, [x9]
    cbz x9, 1f
    ADDR x1, c_suf_use
    mov x23, #1
#endif
1:  mov x0, x20
    bl c_copy_c
    mov x0, x19
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl c_open_retry
    tbnz x0, #63, 4f
    mov x22, x0                     // fd
    add x1, sp, #64
    bl SYM(sys_fstat)
    tbnz x0, #63, 15f
    add x9, sp, #64
    C_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.eq 18f
15: mov x0, x22
    bl SYM(sys_close)
    b 4f
18: str x22, [x21, x23, lsl #3]
    mov x22, #0
2:  ldr x0, [x21, x23, lsl #3]
#ifdef OS_WIN
    mov x1, #F_WRLCK
    mov x2, #-1                     // advisory-lock 0.3.0: Offset = u64::MAX, len = 1
    mov x3, #1
    bl SYM(sys_range_lock)
#else
    ADDR x9, SYM(g_beside)
    ldr x9, [x9]
    mov x1, #(LOCK_EX | LOCK_NB)
    mov x10, #(LOCK_SH | LOCK_NB)
    cmp x9, #0
    csel x1, x1, x10, eq
    bl SYM(sys_flock)
#endif
    cbz x0, 4f
    cmn x0, #E_WOULDBLOCK
    b.ne 4f
    cmp x22, #ENGINE_WAIT
    b.hs 8f
    add x22, x22, #1
    mov x0, #10
    bl SYM(sys_sleep)
    b 2b
4:  add x23, x23, #1
    ADDR x1, c_suf_use
    cmp x23, #1
    b.eq 1b
#ifdef OS_WIN
    ADDR x1, c_suf_lock_res
    cmp x23, #2
    b.eq 1b
    ADDR x1, c_suf_lock_pen
    cmp x23, #3
    b.eq 1b
    ADDR x1, c_suf_lock_sh
    cmp x23, #4
    b.eq 1b
#endif
    mov x0, #0
    b 9f
8:  mov x0, #-E_WOULDBLOCK
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret

// c_name_file(x0 = "-fsqlite-ns-use", open and locked, or -1, x1 = the database's path): the engine keeps there which file the database
// is: FSQLNS01, 1, 1 (Unix) or 2/3 (Windows), identity bytes, and zeros. Until br opens it for a write, `br doctor`
// takes a database that was replaced for a foreign one. So the record gets the new file's numbers, as from the engine
// (replace_quiescent_identity_record). A longer file has a history behind it, and is the engine's. A crash before this leaves what br mends.
c_name_file:
    sub sp, sp, #(96 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    tbnz x19, #63, 9f
    mov x0, x19
    add x1, sp, #48
    mov x2, #48
    mov x3, #0
    bl SYM(sys_pread)
    cmp x0, #40
    b.ne 9f
    ADDR x9, c_use_head
    ldr x10, [x9]
    ldr x12, [sp, #48]
    cmp x10, x12
    b.ne 9f
    ldrb w11, [x9, #8]
    ldrb w13, [sp, #56]
    cmp w11, w13
    b.ne 9f
#ifdef OS_WIN
    mov x0, x20
    add x1, sp, #48                 // reuse [sp+48..72] for 25-byte encoded Windows FileIdentity
    bl SYM(sys_win_file_id)
    cbnz x0, 9f
    mov x0, x19
    add x1, sp, #48
    mov x2, #25
    mov x3, #9
    bl SYM(sys_pwrite)
#else
    ldrb w11, [x9, #9]
    ldrb w13, [sp, #57]
    cmp w11, w13
    b.ne 9f
    mov x0, x20
    add x1, sp, #96
    bl SYM(sys_stat)
    cbnz x0, 9f
#ifdef OS_MAC
    ldrsw x9, [sp, #96]             // st_dev
#else
    ldr x9, [sp, #96]
#endif
    ldr x10, [sp, #(96 + STAT_INO_OFF)]
    rev x9, x9
    rev x10, x10
    stp x9, x10, [sp, #24]
    mov x0, x19
    add x1, sp, #24
    mov x2, #16
    mov x3, #10
    bl SYM(sys_pwrite)
#endif
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(96 + STAT_STRUCT)
    ret

// void commit_mark_db(char *path, uint64_t n, uint64_t new): the engine's files that `br` leaves beside each database it has open for a write, if they
// aren't there: the two locks, of which the second one names the database, and behind a new one (1) the note that it has no faults of older engines.
// Without that note `br` looks through the whole database when it opens it. path has room for 32 bytes more, and stays as it is. What can't be made `br`
// makes: no error. Called with the lease of the openers, alone
//   x19 path, x20 its end, x21 new, x22 the first lock, x23 the second one
FN(commit_mark_db)
    sub sp, sp, #(128 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..103] the record
    mov x19, x0
    add x20, x0, x1
    mov x21, x2
    mov x22, #-1
    mov x23, #-1
    strb wzr, [x20]

    // The record first: a file that is there has a right one from its first byte on
    stp xzr, xzr, [sp, #64]
    stp xzr, xzr, [sp, #80]
    str xzr, [sp, #96]
    ADDR x9, c_use_head
    ldr x10, [x9]
    str x10, [sp, #64]
    ldrb w10, [x9, #8]
    strb w10, [sp, #72]
#ifdef OS_WIN
    mov x0, x19
    add x1, sp, #73
    bl SYM(sys_win_file_id)
    cbnz x0, 5f
#else
    ldrb w10, [x9, #9]
    strb w10, [sp, #73]
    mov x0, x19
    add x1, sp, #128
    bl SYM(sys_stat)
    cbnz x0, 5f
#ifdef OS_MAC
    ldrsw x9, [sp, #128]            // st_dev
#else
    ldr x9, [sp, #128]
#endif
    ldr x10, [sp, #(128 + STAT_INO_OFF)]
    add x11, sp, #74
    rev x9, x9
    rev x10, x10
    str x9, [x11]
    str x10, [x11, #8]
#endif

    mov x0, x20
    ADDR x1, c_suf_gate
    bl c_copy_c
    mov x0, x19
    NUMBER w1, (O_RDWR | O_CREAT | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0600                   // somebody who was killed may have left this one without the other
    bl c_open_retry
    tbnz x0, #63, 5f
    mov x22, x0
#ifndef OS_WIN
    mov x1, #(LOCK_EX | LOCK_NB)
    bl SYM(sys_flock)
    cbnz x0, 5f                     // a program without the lease was there between the two
#endif
    mov x0, x20
    ADDR x1, c_suf_use
    bl c_copy_c
    mov x0, x19
    NUMBER w1, (O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0600
    bl c_open_retry
    tbnz x0, #63, 5f
    mov x23, x0
    add x1, sp, #64
    mov x2, #40
    bl SYM(write_all)
    mov x0, x23
    bl c_fsync_retry

5:  cbz x21, 8f
    ADDR x0, c_env_skip
    bl SYM(env_find)
    cbz x0, 6f
    ldrb w9, [x0]
    cmp w9, #'1'
    b.ne 6f
    ldrb w9, [x0, #1]
    cbz w9, 8f
6:  tbnz x23, #63, 61f
    mov x0, x23
    bl SYM(sys_close)
    mov x23, #-1
61: mov x0, #128
    bl SYM(arena_alloc)
    str x0, [sp, #56]
    ADDR x1, c_state_1
    mov x2, #c_state_1_len
    bl c_memcpy
    ADDR x9, SYM(g_ctx)
    ldr x1, [x9, #CTX_NOW_SEC]
    bl c_put_dec
    ADDR x1, c_state_2
    mov x2, #c_state_2_len
    bl c_memcpy
    str x0, [sp, #64]               // its end
    mov x0, x20
    ADDR x1, c_suf_state
    bl c_copy_c
    mov x0, x19
    NUMBER w1, (O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0666
    bl c_open_retry
    tbnz x0, #63, 8f
    mov x23, x0
    ldr x1, [sp, #56]
    ldr x2, [sp, #64]
    sub x2, x2, x1
    bl SYM(write_all)
8:  tbnz x23, #63, 81f
    mov x0, x23
    bl SYM(sys_close)
81: tbnz x22, #63, 9f
    mov x0, x22
    bl SYM(sys_close)
9:  strb wzr, [x20]
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(128 + STAT_STRUCT)
    ret
END(commit_mark_db)

// void commit_name_db(const char *path): the same with the database as it is, for one that br opens for a write and doesn't change. Somebody who
// keeps the engine's locks has it open, and then the record is right already
FN(commit_name_db)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, #0
1:  ldrb w9, [x19, x20]
    cbz w9, 2f
    add x20, x20, #1
    b 1b
2:  add x0, x20, #32
    bl SYM(arena_alloc)
    str x0, [sp, #48]
    mov x1, x19
    bl c_copy_c
    ldr x0, [sp, #48]
    add x1, x0, x20
    add x2, sp, #32
    bl c_engine
    cbnz x0, 3f
    ldr x0, [sp, #32]               // without the first file the engine only reads, and leaves the record
    tbnz x0, #63, 3f
    ldr x0, [sp, #40]
    mov x1, x19
    bl c_name_file
3:  ldr x0, [sp, #40]
    tbnz x0, #63, 4f
    bl SYM(sys_close)
4:  ldr x0, [sp, #32]
    tbnz x0, #63, 5f
    bl SYM(sys_close)
5:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(commit_name_db)

// ============================================================================
// The database that a new one takes the place of. `br` keeps it with all that belongs to it in .br_recovery, beside it: NAME.STAMP.bak where
// it makes the database again of issues.jsonl, NAME.vacuum-PID-STAMP.bak where `sync --import-only` packs it.
// ============================================================================
#define KF_FROM      0      // the name now, NUL-terminated, and where its suffix begins
#define KF_FROM_END  8
#define KF_TO        16     // the name in .br_recovery, and where its suffix begins
#define KF_TO_END    24
#define KF_TAIL      32     // ".STAMP.bak"
#define KF_FOLDER    40     // the folder of the database, and .br_recovery in it
#define KF_RECOVERY  48
#define KF_MOVED     56     // a bit for each suffix that was moved
#define KF_DATE      64     // DATE, and the stamp's 25 bytes
#define KF_STAMP     80
#define KF_SIZE      112
#define KF_COUNT     9

RODATA
c_keep_sufs:         // in br's order (db_sidecar_suffixes): each with its NUL
    .asciz ""
    .asciz "-wal"
    .asciz "-shm"
    .asciz "-journal"
    .asciz "-wal-cert"
    .asciz "-wal-cert-head"
    .asciz "-fsqlite-ns-gate"
    .asciz "-fsqlite-ns-use"
    .asciz ".fsqlite-migration-state"
c_keep_dir:          .ascii SEP_S ".br_recovery\0"
c_keep_vacuum:       .asciz ".vacuum-"
c_keep_dot:          .asciz "."
c_keep_bak:          .asciz ".bak"
c_there_1:           .asciz "Refusing to replace recovery namespace target '"
c_there_2:           .asciz "' while moving '"
c_there_3:           .asciz "'"
c_there_slash:       .ascii SEP_S "\0"

TEXT
BSS_SYM(g_peers, 8, 3)              // 1: the pages go into the database that is there, and then it's -E_PEERS
BSS_SYM(g_keep, 16, 3)              // KEEP_*, and the KF_* of what was moved
BSS_SYM(g_keep_there, 8, 3)         // the KF_* whose KF_TO something else had already

// c_keep_names(x0 = KF_*, x1 = which suffix): writes both names out
.p2align 2
c_keep_names:
    ADDR x9, c_keep_sufs
1:  cbz x1, 3f
2:  ldrb w10, [x9], #1
    cbnz w10, 2b
    sub x1, x1, #1
    b 1b
3:  ldr x11, [x0, #KF_FROM_END]
    ldr x12, [x0, #KF_TO_END]
4:  ldrb w10, [x9], #1
    strb w10, [x11], #1
    cbz w10, 5f
    strb w10, [x12], #1
    b 4b
5:  ldr x9, [x0, #KF_TAIL]
6:  ldrb w10, [x9], #1
    strb w10, [x12], #1
    cbnz w10, 6b
    ret

// const char *const *commit_kept(uint64_t which): the old name of a file that the last commit moved into .br_recovery, and behind it (KF_TO) the
// new one; 0 if there was no such file. `which` goes from 0 to 8, in br's order. The names hold until the next call
FN(commit_kept)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ADDR x9, SYM(g_keep)
    ldr x19, [x9, #8]
    mov x1, x0
    mov x0, #0
    cbz x19, 9f
    cmp x1, #KF_COUNT
    b.hs 9f
    ldr x9, [x19, #KF_MOVED]
    lsr x9, x9, x1
    tbz x9, #0, 9f
    mov x0, x19
    bl c_keep_names
    mov x0, x19
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(commit_kept)

// c_keep_back(x0 = KF_*): what was moved goes back to its place, the last first
.p2align 2
c_keep_back:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, #KF_COUNT
1:  cbz x20, 2f
    sub x20, x20, #1
    ldr x9, [x19, #KF_MOVED]
    lsr x9, x9, x20
    tbz x9, #0, 1b
    mov x0, x19
    mov x1, x20
    bl c_keep_names
    ldr x0, [x19, #KF_TO]
    ldr x1, [x19, #KF_FROM]
    bl SYM(sys_rename)
    b 1b
2:  str xzr, [x19, #KF_MOVED]
    ldr x0, [x19, #KF_FOLDER]
    bl c_fsync_dir
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// c_keep_family(x0 = the database's path, x1 = its length, x2 = its folder as a C string, x3 = const STR *name, x4 = KEEP_*): moves the database
// and its files to .br_recovery. KF_* in x0, or -errno, and then all is where it was. A name that is there already is never written over
.p2align 2
c_keep_family:
    sub sp, sp, #(96 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x20, x0
    mov x21, x1
    mov x22, x2
    mov x23, x3
    mov x24, x4
    mov x0, #KF_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    str x22, [x19, #KF_FOLDER]
    add x0, x21, #48                // the name, and the longest suffix
    bl SYM(arena_alloc)
    str x0, [x19, #KF_FROM]
    mov x1, x20
    mov x2, x21
    bl c_memcpy
    ldr x9, [x19, #KF_FROM]
    add x9, x9, x21
    str x9, [x19, #KF_FROM_END]
    // the folder, and the name in it
    mov x25, #0
1:  ldrb w9, [x22, x25]
    add x25, x25, #1
    cbnz w9, 1b                     // its length, with the NUL
    add x0, x25, #16
    bl SYM(arena_alloc)
    str x0, [x19, #KF_RECOVERY]
    mov x1, x22
    bl c_copy_c
    ADDR x1, c_keep_dir
    bl c_copy_c
    ldr x9, [x23, #8]
    add x0, x25, x9
    add x0, x0, #160
    bl SYM(arena_alloc)
    str x0, [x19, #KF_TO]
    ldr x1, [x19, #KF_RECOVERY]
    bl c_copy_c
#ifdef OS_WIN
    mov w9, #'\\'
#else
    mov w9, #'/'
#endif
    strb w9, [x0], #1
    mov x26, x0
    ldp x1, x2, [x23]
    bl c_memcpy
    ldr x9, [x23, #8]
    add x26, x26, x9
    str x26, [x19, #KF_TO_END]
    // ".STAMP.bak", or ".vacuum-PID-STAMP.bak"
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    str x10, [x19, #KF_DATE]
    str w11, [x19, #(KF_DATE + 8)]
    cbnz x10, 2f
    add x0, x19, #KF_DATE
    bl SYM(sys_clock)
2:  add x0, x19, #KF_DATE
    add x1, x19, #KF_STAMP
    bl SYM(stamp_text)
    mov x0, #80
    bl SYM(arena_alloc)
    str x0, [x19, #KF_TAIL]
    cmp x24, #KEEP_PACKED
    b.eq 3f
    cmp x24, #KEEP_VACUUM
    b.eq 3f
    ADDR x1, c_keep_dot
    bl c_copy_c
    b 4f
3:  ADDR x1, c_keep_vacuum
    bl c_copy_c
    mov x26, x0
    bl SYM(sys_getpid)
    mov x1, x0
    mov x0, x26
    bl c_put_dec
    mov w9, #'-'
    strb w9, [x0], #1
4:  mov x26, x0
    add x1, x19, #KF_STAMP
    mov x2, #25
    bl c_memcpy
    add x0, x26, #25
    ADDR x1, c_keep_bak
    bl c_copy_c

    ldr x0, [x19, #KF_RECOVERY]
    mov x1, #0777
    bl SYM(sys_mkdir)               // it can be there; if it is something else, the first rename fails
    mov x25, #0
5:  mov x0, x19
    mov x1, x25
    bl c_keep_names
    mov x0, #AT_FDCWD
    ldr x1, [x19, #KF_FROM]
    add x2, sp, #96
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 7f
    mov x26, x0
    tbnz x0, #63, 9f
    mov x0, #AT_FDCWD
    ldr x1, [x19, #KF_TO]
    add x2, sp, #96
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.ne 8f
    ldr x0, [x19, #KF_FROM]
    ldr x1, [x19, #KF_TO]
    bl SYM(sys_rename)
    mov x26, x0
    tbnz x0, #63, 9f
    mov x9, #1
    lsl x9, x9, x25
    ldr x10, [x19, #KF_MOVED]
    orr x10, x10, x9
    str x10, [x19, #KF_MOVED]
7:  add x25, x25, #1
    cmp x25, #KF_COUNT
    b.lo 5b
    ldr x0, [x19, #KF_RECOVERY]
    bl c_fsync_dir
    ldr x0, [x19, #KF_FOLDER]
    bl c_fsync_dir
    mov x0, x19
    b 10f
8:  mov x26, #-E_INVAL
    tbnz x0, #63, 9f
    mov x26, #-E_EXIST
9:  mov x0, x19
    bl c_keep_back
    cmn x26, #E_EXIST
    b.ne 95f
    mov x0, x19                     // for commit_said_taken
    mov x1, x25
    bl c_keep_names
    ADDR x9, SYM(g_keep_there)
    str x19, [x9]
95: mov x0, x26
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(96 + STAT_STRUCT)
    ret

// c_leaf(x0 = a name, NUL-terminated) -> what follows its last slash
c_leaf:
    mov x1, x0
1:  ldrb w9, [x1], #1
    cbz w9, 2f
    cmp w9, #'/'
    csel x0, x1, x0, eq
    b 1b
2:  ret

// c_say_c(x0 = a text, NUL-terminated)
c_say_c:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl SYM(c_length)
    mov x1, x0
    mov x0, x19
    bl SYM(out_bytes)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// void commit_said_taken(void): after a pager_commit that failed. If that was because the old database's name in .br_recovery is taken, br's words for it are
// kept, for a command that ends with NOT_MINE now. Two databases of one command get the same name only while the clock stands still
//   x19 KF_*  x20 g_ctx  x21 CTX_OUT_LEN before it
FN(commit_said_taken)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = STR
    ADDR x9, SYM(g_keep_there)
    ldr x19, [x9]
    cbz x19, 9f
    str xzr, [x9]
    ldr x0, [x19, #KF_FOLDER]
    add x1, sp, #48
    bl SYM(file_canon_dir)
    cbnz x0, 9f
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    ADDR x0, c_there_1
    bl c_say_c
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    ADDR x0, c_keep_dir
    bl c_say_c
    ADDR x0, c_there_slash
    bl c_say_c
    ldr x0, [x19, #KF_TO]
    bl c_leaf
    bl c_say_c
    ADDR x0, c_there_2
    bl c_say_c
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    ADDR x0, c_there_slash
    bl c_say_c
    ldr x0, [x19, #KF_FROM]
    bl c_leaf
    bl c_say_c
    ADDR x0, c_there_3
    bl c_say_c
    mov x0, x21
    add x1, sp, #48
    bl SYM(out_taken)
    ldp x0, x1, [sp, #48]
    bl SYM(error_sync_conflict)
    cmp x0, #0
    b.le 9f
    mov x1, x21
    bl SYM(fault_keep)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(commit_said_taken)

// ============================================================================
// int64_t pager_commit(PAGER *pager, SETUP *setup, HOLD *hold)
// ============================================================================
FN(pager_commit)
    mov x3, #0
    b c_commit
END(pager_commit)

// int64_t commit_ahead(PAGER *pager, SETUP *setup, HOLD *hold): for a command that writes other files before its pager_commit. Waits for SQLite's own lock on
// the database that is there, and keeps it for that commit. 0, or -errno as from pager_commit: then nothing has been changed
FN(commit_ahead)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_ahead)
    mov x10, #1
    str x10, [x9]
    mov x3, #0
    bl c_commit
    ADDR x9, SYM(g_ahead)
    str xzr, [x9]
    ldp x29, x30, [sp], #16
    ret
END(commit_ahead)

// c_commit(pager, setup, hold, const CF_* *file or 0): the same, and with a file it is put into its place in between
#ifdef OS_WIN
#define PC_EXTRA 64
#define PC_ENGINE (240 + STAT_STRUCT + H_SIZE)
#define PC_FILE   (PC_ENGINE + 40)
#else
#define PC_EXTRA 32
#define PC_ENGINE (240 + STAT_STRUCT + H_SIZE)
#define PC_FILE   (PC_ENGINE + 16)
#endif
c_commit:
    sub sp, sp, #(240 + STAT_STRUCT + H_SIZE + PC_EXTRA)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // pager
    mov x20, x1                     // setup
    mov x21, x2                     // hold (may be NULL)
    str xzr, [sp, #176]
    str xzr, [sp, #184]
    str xzr, [sp, #216]
    str xzr, [sp, #232]
    mov x9, #-1
    add x10, sp, #PC_ENGINE
    stp x9, x9, [x10]
#ifdef OS_WIN
    stp x9, x9, [x10, #16]
    str x9, [x10, #32]
#endif
    str x3, [x10, #(PC_FILE - PC_ENGINE)]

    // 0. Validate inputs
    cbz x19, .Lpc_inval
    cbz x20, .Lpc_inval
    ldp x22, x23, [x20, #SU_DB]     // target ptr, target len
    cbz x22, .Lpc_inval
    cbz x23, .Lpc_inval
    ldr x24, [x19, #PG_PAGE_SIZE]
    cmp x24, #512
    b.lo .Lpc_inval
    mov x9, #65536
    cmp x24, x9
    b.hi .Lpc_inval
    sub x9, x24, #1
    tst x24, x9
    b.ne .Lpc_inval
    ldr w25, [x19, #PG_PAGE_COUNT]
    cbz w25, .Lpc_inval
    mov x0, x19
    bl SYM(unread_commit)
    add x10, sp, #PC_ENGINE
    ldr x3, [x10, #(PC_FILE - PC_ENGINE)]

    cbnz x3, 1f
    ADDR x9, SYM(g_ahead)
    ldr x9, [x9]
    cbnz x9, 1f
    ADDR x9, SYM(g_pending)
    ldr x9, [x9, #PN_IMAGE]
    cbnz x9, 1f                     // nothing of this database is on the disk yet
    // No-op check: 0 dirty pages on an existing DB with unchanged page count -> done!
    ldr w9, [x19, #PG_NDIRTY]
    cbnz w9, 1f
    ldr w10, [x19, #PG_ORIG_PAGES]
    cmp w25, w10
    b.ne 1f
    ldr x11, [x19, #PG_DB]
    cbz x11, 1f
    ldr x12, [x11, #DB_MAIN]
    cbnz x12, .Lpc_ok

1:  // 1. The openers' lease: alone, or beside the others if the pages go into the database that is there (inplace.S)
    mov x26, #(HOLD_OPENERS_EX | HOLD_OPENERS_TRY)
    cbnz x21, 11f
    // Caller passed hold == NULL: acquire local exclusive opener lease for duration of commit
    add x21, sp, #(240 + STAT_STRUCT)
    mov x0, x20
    mov x1, x26
    mov x2, x21
    bl SYM(hold_take)
    cbnz x0, .Lpc_locked
    mov x9, #1
    str x9, [sp, #216]
    b 2f
11: ldr x9, [x21, #H_HELD]
    tbnz x9, #4, 2f                 // HOLD_OPENERS_EX == 16 (bit 4) already held!
    mov x0, x20
    orr x1, x26, #HOLD_ADD
    mov x2, x21
    bl SYM(hold_take)
    cbnz x0, .Lpc_locked

2:  ldr x9, [x21, #H_HELD]
    ubfx x9, x9, #4, #1
    eor x9, x9, #1
    ADDR x10, SYM(g_beside)
    str x9, [x10]
    ADDR x10, SYM(g_peers)
    str xzr, [x10]
    cbz x9, 21f
    ADDR x9, SYM(g_keep)
    ldr x11, [x9]
    cbz x11, 21f
    str xzr, [x9]
    mov x0, #-E_PEERS
    cmp x11, #KEEP_PACKED           // `br` imports first, and packs behind it: that much gets done
    b.ne .Lpc_cleanup
    mov x9, #1
    str x9, [x10]
21:
    // 2. Split target into parent / base, allocate parent_cstr, side_buf, wbuf, and compute kept_mode
    mov x0, x22
    mov x1, x23
    add x2, sp, #96                 // parent
    add x3, sp, #112                // base
    bl c_split_path
    ldr x9, [sp, #120]              // base.n
    cbz x9, .Lpc_inval

    // NUL-terminated parent dir path
    ldp x26, x27, [sp, #96]
    add x0, x27, #1
    bl SYM(arena_alloc)
    str x0, [sp, #192]
    mov x1, x26
    mov x2, x27
    bl c_memcpy
    strb wzr, [x0]

    // Sidecar path buffer (target + up to 24 bytes)
    add x0, x23, #32
    bl SYM(arena_alloc)
    str x0, [sp, #200]
    mov x1, x22
    mov x2, x23
    bl c_memcpy
    strb wzr, [x0]

    // 64 KiB streaming write buffer
    mov x0, #WBUF_SIZE
    bl SYM(arena_alloc)
    str x0, [sp, #224]

    // The engine's locks, before the first change
    ldr x0, [sp, #200]
    add x1, x0, x23
    add x2, sp, #PC_ENGINE
    bl c_engine
    cbnz x0, .Lpc_locked
    mov x0, x20
    bl SYM(write_orphans_aside)
    cbnz x0, .Lpc_inval

    // Target mode (sqlwrite.rt::kept_mode)
    mov x0, x22
    bl c_kept_mode
    ADDR x9, SYM(g_keep)
    ldr x9, [x9]
    cmp x9, #0
    mov x9, #0600                   // a new one, as `br` makes it
    csel x0, x0, x9, eq
    str x0, [sp, #208]

    // A database that is there gets the pages into its own file: another program may have it open (inplace.S)
    ADDR x9, SYM(g_keep)
    ldr x9, [x9]
    cbnz x9, 3f                     // `br` puts that one aside, too
    mov x0, x19
    mov x1, x20
    ldr x2, [sp, #200]
    ldr x3, [sp, #192]
    add x9, sp, #PC_ENGINE
    ldr x4, [x9, #(PC_FILE - PC_ENGINE)]
    bl SYM(commit_in_place)
    cbz x0, .Lpc_rest
    cmp x0, #2
    b.eq .Lpc_install
    tbnz x0, #63, .Lpc_cleanup
    cmp x0, #3
    b.eq 31f
#ifndef OS_WIN
    ADDR x9, SYM(g_beside)          // for a new file nobody may have the old one open
    ldr x10, [x9]
    cbz x10, 3f
    str xzr, [x9]
    mov x0, x20
    mov x1, #(HOLD_ADD | HOLD_OPENERS_EX)
    mov x2, x21
    bl SYM(hold_take)
    cbnz x0, .Lpc_locked
    ldr x0, [sp, #(PC_ENGINE + 8)]
    tbnz x0, #63, 30f
    bl SYM(sys_close)
30: ldr x0, [sp, #200]
    strb wzr, [x0, x23]
    add x1, x0, x23
    add x2, sp, #PC_ENGINE
    bl c_engine
    cbnz x0, .Lpc_locked
#endif
3:  ADDR x9, SYM(g_ahead)
    ldr x9, [x9]
    cbz x9, 32f
31: mov x0, #0                      // this far a commit_ahead goes
    b .Lpc_cleanup
32:

    // 3. Write & fsync the NEW complete DB image into sibling temp file BEFORE touching anything live
    add x9, sp, #96
    str x9, [sp, #128]              // parent STR*
    add x9, sp, #112
    str x9, [sp, #136]              // base STR*
    ADDR x9, c_mid_new
    str x9, [sp, #144]
    mov x9, #c_mid_new_len
    str x9, [sp, #152]
    ldr x9, [sp, #208]              // mode
    str x9, [sp, #160]
    add x9, sp, #176                // &new_tmp_path
    str x9, [sp, #168]
    add x0, sp, #128
    bl c_create_tmp
    tbnz x0, #63, .Lpc_err
    mov x1, x19                     // pager
    add x9, sp, #PC_ENGINE
    ldr x26, [x9, #(PC_FILE - PC_ENGINE)]
    cmp x26, #0
    mov x2, #1                      // is_pager = 1, or 2 if there is more to come
    cinc x2, x2, ne
    ldr x3, [sp, #224]              // wbuf
    bl c_write_pages
    tbnz x0, #63, .Lpc_unlink_new
    cbz x26, 39f
    mov x0, x26
    ldr x1, [sp, #176]              // new_tmp_path
    mov x2, x19
    ldr x3, [sp, #224]
    bl c_put_file
    cbnz x0, .Lpc_unlink_new
39:

    ADDR x9, SYM(g_keep)
    ldr x4, [x9]
    cbz x4, 40f
    mov x0, x22
    mov x1, x23
    ldr x2, [sp, #192]
    add x3, sp, #112
    bl c_keep_family
    tbnz x0, #63, .Lpc_unlink_new
    ADDR x9, SYM(g_keep)
    mov x10, #KEEP_DONE
    stp x10, x0, [x9]
    b .Lpc_install
40:
    // 4. Determine if existing DB has committed WAL frames that must be merged into main BEFORE unlinking -wal
    ldr x26, [x19, #PG_DB]
    cbz x26, 41f
    ldr x9, [x26, #DB_MAIN]
    cbz x9, 41f
    ADDR x9, SYM(g_pending)         // then x26 is an image, and knows nothing of the file's -wal
    ldr x9, [x9, #PN_IMAGE]
    cbnz x9, 41f
    ldr x10, [x26, #DB_WAL_TABLE]
    cbz x10, .Lpc_sidecars          // DB already opened & verified 0 committed WAL frames!
    str x26, [sp, #232]
    b .Lpc_merge_old

41: // No open DB on pager (e.g. newdb.S replacing existing DB): check if "<target>-wal" exists with size > 32
    ldr x0, [sp, #200]
    add x0, x0, x23
    ADDR x1, c_suf_wal
    bl c_copy_c
    mov x0, #AT_FDCWD
    ldr x1, [sp, #200]
    add x2, sp, #240
    bl SYM(sys_statat)
    tbnz x0, #63, .Lpc_sidecars
    add x9, sp, #240
    C_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne .Lpc_sidecars
    ldr x11, [x9, #STAT_SIZE_OFF]
    cmp x11, #32
    b.ls .Lpc_sidecars
    // Open the old file so we can merge its committed WAL frames
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x26, x0
    mov x0, x22
    mov x1, x26
    mov x2, #0
    bl SYM(db_open_image)
    cbnz x0, .Lpc_sidecars
    ldr x10, [x26, #DB_WAL_TABLE]
    cbz x10, .Lpc_sidecars
    str x26, [sp, #232]

.Lpc_merge_old:
    // Write & fsync merged OLD DB image, then atomically rename over target + fsync parent dir
    ADDR x9, c_mid_old
    str x9, [sp, #144]
    mov x9, #c_mid_old_len
    str x9, [sp, #152]
    add x9, sp, #184                // &old_tmp_path
    str x9, [sp, #168]
    add x0, sp, #128
    bl c_create_tmp
    tbnz x0, #63, .Lpc_unlink_new
    ldr x1, [sp, #232]              // old_db
    mov x2, #0                      // is_pager = 0 (read from old_db)
    ldr x3, [sp, #224]              // wbuf
    bl c_write_pages
    tbnz x0, #63, .Lpc_unlink_both
    ldr x0, [sp, #184]              // old_tmp_path
    mov x1, x22                     // target
    bl SYM(sys_rename)
    tbnz x0, #63, .Lpc_unlink_both
    str xzr, [sp, #184]             // old_tmp is now target
    ldr x0, [sp, #192]
    bl c_fsync_dir

    // 5. Remove sidecars in STRICT crash-safe order:
    //    FIRST -wal (+ immediate parent dir fsync!), THEN -shm, -journal, -wal-cert, -wal-cert-head (+ parent dir fsync)
.Lpc_sidecars:
    // 5a. -wal (mandatory: if unlink fails with anything other than ENOENT, abort while old DB is intact!)
    ldr x0, [sp, #200]
    add x0, x0, x23
    ADDR x1, c_suf_wal
    bl c_copy_c
    ldr x0, [sp, #200]
    bl SYM(sys_unlink)
    cbnz x0, 51f
    // -wal was removed: fsync parent dir BEFORE touching -shm!
    ldr x0, [sp, #192]
    bl c_fsync_dir
    b 52f
51: cmn x0, #E_NOENT
    b.eq 52f
    ldr x9, [sp, #176]
    cbz x9, .Lpc_install            // it says nothing that isn't in the database, and its -shm stays with it
    b .Lpc_unlink_new

52: // 5b. -shm (preserve orphaned symlink when creating fresh DB without JSONL, matching br quarantine_orphaned_sidecars)
    ldr x0, [sp, #200]
    add x0, x0, x23
    ADDR x1, c_suf_shm
    bl c_copy_c
    mov x0, #AT_FDCWD
    ldr x1, [sp, #200]
    add x2, sp, #240
    bl SYM(sys_statat)
    tbnz x0, #63, 53f
    add x9, sp, #240
    C_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #0120000               // S_IFLNK: leave symlink in place (with JSONL, KEEP_REBUILT already moved it to .br_recovery)
    b.eq 53f
    ldr x0, [sp, #200]
    bl SYM(sys_unlink)
53: mov x26, #1                     // 1: a name has gone
    b 531f
.Lpc_rest:                          // the -wal and its -shm are what they have to be
    mov x26, #0
531:

    // 5c. -journal (preserve dangling symlink matching br)
    ldr x0, [sp, #200]
    add x0, x0, x23
    ADDR x1, c_suf_journal
    bl c_copy_c
    ldr x0, [sp, #200]
    add x1, sp, #240
    bl SYM(sys_stat)
    cmn x0, #E_NOENT
    b.eq 54f
    ldr x0, [sp, #200]
    bl SYM(sys_unlink)
    cmp x0, #0
    csinc x26, x26, xzr, ne
54:

    // 5d. -wal-cert
    ldr x0, [sp, #200]
    add x0, x0, x23
    ADDR x1, c_suf_cert
    bl c_copy_c
    ldr x0, [sp, #200]
    bl SYM(sys_unlink)
    cmp x0, #0
    csinc x26, x26, xzr, ne

    // 5e. -wal-cert-head (preserve unreadable e.g. mode 000 when g_keep == 0, matching br active-WAL commits)
    ldr x0, [sp, #200]
    add x0, x0, x23
    ADDR x1, c_suf_cert_head
    bl c_copy_c
    ADDR x9, SYM(g_keep)
    ldr x9, [x9]
    cbnz x9, 55f
    ldr x0, [sp, #200]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #E_ACCES
    b.eq 56f
    tbnz x0, #63, 55f
    bl SYM(sys_close)
55: ldr x0, [sp, #200]
    bl SYM(sys_unlink)
    cmp x0, #0
    csinc x26, x26, xzr, ne
56:

    // Durably settle all sidecar removals before moving new DB into place
    cbz x26, .Lpc_install
    ldr x0, [sp, #192]
    bl c_fsync_dir

.Lpc_install:
    // 6. Atomically move NEW DB into place and fsync parent dir!
    mov x26, #0                     // 1: there is none in that place
    ldr x0, [sp, #176]              // new_tmp_path
    cbz x0, 69f                     // it is in its own file already
    mov x0, #AT_FDCWD
    mov x1, x22
    add x2, sp, #240
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    cset x26, eq
    ldr x0, [sp, #176]
    mov x1, x22                     // target
    bl SYM(sys_rename)
    tbnz x0, #63, .Lpc_not_moved
    str xzr, [sp, #176]
    mov x0, x19
    mov x1, x20
    ldr x2, [sp, #200]
    ldr x3, [sp, #192]
    bl SYM(commit_new_log)
    ldr x0, [sp, #192]
    bl c_fsync_dir
69:
    // 7. The engine's record of which file the database is
    ADDR x9, SYM(g_keep)
    ldr x10, [x9]
    cbz x10, 70f
    str xzr, [x9]                   // that one went with the old database
    b 71f
70: add x9, sp, #PC_ENGINE
    ldr x0, [x9, #8]
    mov x1, x22
    bl c_name_file
    mov x0, x22
    bl SYM(commit_tighten_ns)
    cbnz x26, 71f
    add x9, sp, #PC_ENGINE
    ldp x9, x10, [x9]
    orr x9, x9, x10
    tbz x9, #63, .Lpc_ok            // both are there
    ADDR x9, SYM(g_beside)
    ldr x9, [x9]
    cbnz x9, .Lpc_ok
    ldr x0, [sp, #PC_ENGINE]        // our own lock would be in the way
    tbnz x0, #63, 711f
    bl SYM(sys_close)
711: ldr x0, [sp, #(PC_ENGINE + 8)]
    tbnz x0, #63, 712f
    bl SYM(sys_close)
712: mov x9, #-1
    add x10, sp, #PC_ENGINE
    stp x9, x9, [x10]
71: ldr x0, [sp, #200]
    mov x1, x23
    mov x2, x26
    bl SYM(commit_mark_db)

.Lpc_ok:
    ADDR x9, SYM(g_pending)
    stp xzr, xzr, [x9, #PN_IMAGE]
    ADDR x9, SYM(g_peers)
    ldr x10, [x9]
    str xzr, [x9]
    cmp x10, #0
    mov x0, #-E_PEERS
    csel x0, xzr, x0, eq
    b .Lpc_cleanup

.Lpc_not_moved:
    mov x27, x0
    ADDR x9, SYM(g_keep)
    ldp x10, x0, [x9]
    cbz x10, 93f
    str xzr, [x9]
    bl c_keep_back
93: mov x0, x27
    b .Lpc_unlink_new

.Lpc_unlink_both:
    mov x27, x0
    ldr x0, [sp, #184]
    cbz x0, 91f
    bl SYM(sys_unlink)
91: mov x0, x27
.Lpc_unlink_new:
    mov x27, x0
    ldr x0, [sp, #176]
    cbz x0, 92f
    bl SYM(sys_unlink)
92: mov x0, x27
    b .Lpc_cleanup
.Lpc_locked:
    mov x0, #-E_WOULDBLOCK
    b .Lpc_cleanup
.Lpc_inval:
    mov x0, #-E_INVAL
.Lpc_err:
.Lpc_cleanup:
    mov x27, x0
    bl SYM(commit_in_place_end)
#ifdef OS_WIN
    add x9, sp, #PC_ENGINE
    ldr x0, [x9, #32]
    tbnz x0, #63, 11f
    bl SYM(sys_close)
11: add x9, sp, #PC_ENGINE
    ldr x0, [x9, #24]
    tbnz x0, #63, 12f
    bl SYM(sys_close)
12: add x9, sp, #PC_ENGINE
    ldr x0, [x9, #16]
    tbnz x0, #63, 13f
    bl SYM(sys_close)
13:
#endif
    add x9, sp, #PC_ENGINE
    ldr x0, [x9, #8]
    tbnz x0, #63, 1f
    bl SYM(sys_close)
1:  add x9, sp, #PC_ENGINE
    ldr x0, [x9]
    tbnz x0, #63, 1f
    bl SYM(sys_close)
1:
    ldr x9, [sp, #216]
    cbz x9, .Lpc_ret
    mov x0, x21
    bl SYM(hold_drop)
.Lpc_ret:
    mov x0, x27
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(240 + STAT_STRUCT + H_SIZE + PC_EXTRA)
    ret

// void commit_tighten_ns(const char *db_path):
// Under database-family locks, tightens any loose -fsqlite-ns-gate / -fsqlite-ns-use regular sidecars
// (group/other bits beyond main DB) to (mode & 07700), matching FrankenSQLite 0.4.10 sqlite.rs:18643.
FN(commit_tighten_ns)
    sub sp, sp, #(80 + 2 * STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #80..80+STAT_STRUCT-1]               = main DB stat
    // [sp, #80+STAT_STRUCT..80+2*STAT_STRUCT-1] = sidecar stat
    mov x19, x0                     // db_path
    cbz x19, 9f
    mov x0, #AT_FDCWD
    mov x1, x19
    add x2, sp, #80
    bl SYM(sys_statat)
    tbnz x0, #63, 9f
    add x9, sp, #80
    C_LOAD_MODE w20, x9             // main_mode
    ldr w21, [x9, #STAT_GID_OFF]    // main_gid
    mov x22, #0                     // db_len
0:  ldrb w9, [x19, x22]
    cbz w9, 05f
    add x22, x22, #1
    b 0b
05: add x0, x22, #32
    bl SYM(arena_alloc)
    mov x23, x0                     // pbuf
    mov x1, x19
    mov x2, x22
    bl c_memcpy
    mov x24, #0                     // 0=gate, 1=use
1:  add x0, x23, x22
    ADDR x1, c_suf_gate
    cbz x24, 2f
    ADDR x1, c_suf_use
2:  bl c_copy_c
    mov x0, #AT_FDCWD
    mov x1, x23
    add x2, sp, #(80 + STAT_STRUCT)
    bl SYM(sys_statat)
    tbnz x0, #63, 5f
    add x9, sp, #(80 + STAT_STRUCT)
    C_LOAD_MODE w10, x9             // side_mode
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 5f
    and w11, w10, #077
    cbz w11, 5f
    ldr w12, [x9, #STAT_GID_OFF]    // side_gid
    cmp w12, w21
    b.ne 3f
    and w13, w20, #077              // same gid: main's group|other
    b 4f
3:  and w13, w20, #7                // diff gid: (group & other) * 9
    ubfx w14, w20, #3, #3
    and w13, w13, w14
    add w13, w13, w13, lsl #3
4:  bic w11, w11, w13
    cbz w11, 5f
    mov x0, x23
    and w1, w10, #07700             // mode & !0o077
    bl SYM(sys_chmod)
5:  add x24, x24, #1
    cmp x24, #2
    b.lo 1b
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + 2 * STAT_STRUCT)
    ret
END(commit_tighten_ns)

// int64_t commit_write_file(PAGER *pager, const char *path, uint64_t mode):
// Creates `path` exclusively (O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC) with `mode`,
// streams all standalone pages of `pager` via c_write_pages (patching page 1 header + fsync + close).
// Returns 0 on success, or -errno on failure.
FN(commit_write_file)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // pager
    mov x20, x1                     // path
    mov x21, x2                     // mode
    mov x0, #WBUF_SIZE
    bl SYM(arena_alloc)
    mov x22, x0                     // wbuf
    mov x0, x20
    NUMBER w1, (O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC)
    mov x2, x21
    bl c_open_retry
    tbnz x0, #63, 9f
    mov x1, x19                     // pager
    mov x2, #3                      // is_pager = 3: a copy (writes page 1 rollback header + fsync + close)
    mov x3, x22                     // wbuf
    bl c_write_pages
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(commit_write_file)

// int64_t sync_settle(uint64_t status): `br` takes .sync.lock behind each such command that ends well, also where nothing changed, and so
// it makes its file. 0, or NOT_MINE if it can't be had (`br` then prints a warning). From main.S, for the commands that wrote nothing.
FN(sync_settle)
    cbnz x0, 8f
    ADDR x9, SYM(g_sync)
    ldr x10, [x9, #16]
    cbnz x10, 8f
    ldr x10, [x9]
    cbz x10, 8f                     // no tracker was opened
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(line_cmd_id)
    ADDR x10, c_sync_cmds
1:  ldrb w11, [x10], #1
    cmp w11, #0xff
    b.eq 7f
    cmp x11, x0
    b.ne 1b
    bl SYM(setup_no_db)
    cbnz x0, 7f
    bl SYM(setup_no_auto_flush)
    cbnz x0, 7f
    ADDR x9, SYM(g_sync)
    ldp x0, x1, [x9]
    bl c_sync_open
    tbnz x0, #63, 6f
    mov x1, #(LOCK_EX | LOCK_NB)
    bl SYM(sys_flock)               // the end of the program gives it back
    cbz x0, 7f
6:  ldp x29, x30, [sp], #16
    mov x0, #NOT_MINE
    ret
7:  ldp x29, x30, [sp], #16
8:  mov x0, #0
    ret
END(sync_settle)

NOTE_STACK
