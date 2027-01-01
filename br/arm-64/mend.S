// mend.S (arm64): the rows of `metadata` that `br` puts right whenever it opens a database to write, whatever the command does then, and
// also if it fails. Seven rows that have to be there, the witness of the schema (storage/sqlite.rs, open_with_timeout), and the marks of an
// issues.jsonl that was touched and says the same as before (sync/mod.rs, auto_import_probe_refreshing_witnesses).
// A command that writes has it done by tables.S in its own database, before its first change, so that the rows have br's numbers. For one
// that opens the database to write and then has nothing to change, main.S has it done at the end.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "hold.h"
#include "page.h"
#include "line.h"

// CHANGE, as api.h has it
#define CHG_PAGER 0
#define CHG_DB 8
#define CHG_SETUP 16
#define CHG_NOW 40
#define CHG_SIZE 64

// What the table says: a STR for each key of md_rows, and which of them are there
#define MD_MUST 7          // the first of them, which have to be there
#define MD_HASH 2
#define MD_MTIME 3
#define MD_BYTES 4
#define MD_WITNESS 7
#define MD_FAST 8
#define MD_UNIMPORTED 9
#define MD_KEYS 10
#define MF_HAS (16 * MD_KEYS)
#define MF_SIZE (MF_HAS + 16)

// g_mend
#define ML_SETUP 0         // SETUP *, a copy: the first tracker whose rows this command has looked at. 0: none, or one that br only reads
#define ML_DONE 8          // 1: the pager that is open has been looked after
#define ML_NEED 16         // 1: something was wrong
#define ML_TOUCH 24        // 1: issues.jsonl has other marks and the same text
#define ML_ASKED 32        // 1: there was a look
#define ML_SIZE 40

// x0 = how often the line at [sp, #32] has this option
.macro MD_FLAG option
    add x0, sp, #32
    mov w1, #\option
    bl SYM(line_flag)
.endm
// x1 = the key of this row of md_rows
.macro MD_KEY number
    ADDR x1, md_rows
    add x1, x1, #(32 * \number)
.endm

RODATA
TEXT_LIT md_k_waits, "blocked_cache_state"
TEXT_LIT md_k_flush, "needs_flush"
TEXT_LIT md_k_hash, "jsonl_content_hash"
TEXT_LIT md_k_mtime, "jsonl_mtime"
TEXT_LIT md_k_bytes, "jsonl_size"
TEXT_LIT md_k_export, "last_export_time"
TEXT_LIT md_k_import, "last_import_time"
TEXT_LIT md_k_witness, "runtime_schema_witness_v1"
TEXT_LIT md_k_fast, "jsonl_fast_witness"
TEXT_LIT md_k_unimported, "jsonl_unimported_source"
TEXT_LIT md_false, "false"
TEXT_LIT md_true, "true"
TEXT_LIT md_schema, "schema-19.contract-v19-typed-dependencies-exact-ddl-version-domain-cookie-fenced.cookie-"
// Commands that open the database to write, and take a changed issues.jsonl over first
md_both:
    .byte CMD_CREATE, CMD_UPDATE, CMD_DELETE, CMD_CLOSE, CMD_REOPEN, CMD_Q, CMD_DEFER, CMD_UNDEFER, CMD_COMMENTS_ADD
    .byte CMD_DEP_ADD, CMD_DEP_IMPORT, CMD_DEP_REMOVE, CMD_LABEL_ADD, CMD_LABEL_REMOVE, CMD_LABEL_RENAME, CMD_EPIC_CLOSE_ELIGIBLE
    .byte CMD_GATE, CMD_GATE_LIST, CMD_GATE_REPORT, CMD_CAPACITY, CMD_CAPACITY_EXEMPT, CMD_CAPACITY_RENEW, CMD_CAPACITY_REVOKE
    .byte CMD_CAPACITY_EXEMPTIONS, CMD_QUERY_SAVE, CMD_QUERY_DELETE, CMD_AUDIT_LOG, 255
// .. that only open it to write
md_opens: .byte CMD_AUDIT_SUMMARY, CMD_CONFIG_DELETE, 255
RELRO
.p2align 3
md_rows:                            // the key, its length, what br puts there if it isn't, and that text's length
    .quad md_k_waits, md_k_waits_len, md_false, 0
    .quad md_k_flush, md_k_flush_len, md_false, md_false_len
    .quad md_k_hash, md_k_hash_len, md_false, 0
    .quad md_k_mtime, md_k_mtime_len, md_false, 0
    .quad md_k_bytes, md_k_bytes_len, md_false, 0
    .quad md_k_export, md_k_export_len, md_false, 0
    .quad md_k_import, md_k_import_len, md_false, 0
    .quad md_k_witness, md_k_witness_len, 0, 0
    .quad md_k_fast, md_k_fast_len, 0, 0
    .quad md_k_unimported, md_k_unimported_len, 0, 0
BSS_SYM(g_mend, ML_SIZE, 3)
// 1 while mend_settle writes: nothing but rows of `metadata`, so an index of somebody's on another table doesn't matter to tables.S
BSS_SYM(g_mend_alone, 8, 3)
BSS_SYM(g_mend_reads, 8, 3)         // 1: this command only reads, and br has opened the database to write
TEXT

// md_among(x0 = a number, x1 = bytes that 255 ends) -> 1 or 0
md_among:
1:  ldrb w9, [x1], #1
    cmp w9, #255
    b.eq 2f
    cmp x9, x0
    b.ne 1b
    mov x0, #1
    ret
2:  mov x0, #0
    ret

// md_same(x0 = const STR *, x1 = const STR *) -> 1 or 0
md_same:
    ldp x9, x2, [x0]
    ldp x1, x10, [x1]
    cmp x2, x10
    b.ne 1f
    mov x0, x9
    b SYM(k_equal)
1:  mov x0, #0
    ret

// md_kind() -> 0 this command only reads the database, or doesn't open it. 1 it opens it to write. 2 the same, and it looks at issues.jsonl first
//   x19 the command  [sp, #32] LINE
md_kind:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x9, SYM(g_mend_reads)
    ldr x9, [x9]
    cbnz x9, 2f                     // and it looks at issues.jsonl
    bl SYM(part_is_abroad)
    cbnz x0, 2f                     // another tracker, which a route names, br always opens to write
    bl SYM(line_cmd_id)
    tbnz x0, #63, 8f
    mov x19, x0
    ADDR x1, md_both
    bl md_among
    cbnz x0, 2f
    mov x0, x19
    ADDR x1, md_opens
    bl md_among
    cbnz x0, 1f
    cmp x19, #CMD_LABEL_LIST
    b.eq 3f
    cmp x19, #CMD_LINT
    b.eq 3f
    cmp x19, #CMD_STATS
    b.eq 3f
    cmp x19, #CMD_STATUS
    b.eq 3f
    cmp x19, #CMD_ORPHANS
    b.eq 5f
    cmp x19, #CMD_SYNC
    b.ne 8f
    mov x0, x19
    add x1, sp, #32
    bl md_line
    cbnz x0, 8f
    MD_FLAG OPT_STATUS
    cbnz x0, 8f
    MD_FLAG OPT_RECONCILE
    cbz x0, 1f
    MD_FLAG OPT_DRY_RUN
    cbnz x0, 8f
    b 1f
3:  mov x0, x19
    add x1, sp, #32
    bl md_line
    cbnz x0, 8f
    cmp x19, #CMD_LABEL_LIST        // of one issue it opens to write, whatever the line says
    b.ne 4f
    ldr w9, [sp, #(32 + L_NWORDS)]
    cbz w9, 8f
    b 2f
4:  bl md_quick
    cbnz x0, 8f
    cmp x19, #CMD_LINT
    b.ne 41f
    ldr w9, [sp, #(32 + L_NWORDS)]
    cbz w9, 8f
    b 2f
41: MD_FLAG OPT_NO_ACTIVITY
    cbnz x0, 8f
    b 2f
5:  mov x0, x19
    add x1, sp, #32
    bl md_line
    cbnz x0, 8f
    MD_FLAG OPT_FIX
    cbnz x0, 2f
    bl md_quick
    cbnz x0, 8f
    b 2f
1:  mov x0, #1
    b 9f
2:  mov x0, #2
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// md_line(x0 = the command, x1 = LINE *): the line's own options. 0 or NOT_MINE. The flags stay as they are
md_line:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_FLAGS]
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x19, [x9, #CTX_FLAGS]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// md_quick() -> 1 if the line has both options with which br reads without a lock
md_quick:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov w0, #OPT_NO_AUTO_IMPORT
    bl SYM(line_global)
    cbz x0, 9f
    mov w0, #OPT_NO_AUTO_FLUSH
    bl SYM(line_global)
    cmp x0, #0
    cset x0, ne
9:  ldp x29, x30, [sp], #16
    ret

// md_row(x0 = const DB_ROW *, x1 = MF_*): its value, if it is one of the keys. The last one counts. 0 or NOT_MINE
md_row:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x1
    add x1, sp, #64
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #64]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x20, x21, [sp, #(64 + DV_PTR)]
    ADDR x22, md_rows
    mov x23, #0
1:  ldr x9, [x22, #8]
    cmp x9, x21
    b.ne 2f
    ldr x0, [x22]
    mov x1, x20
    mov x2, x21
    bl SYM(k_equal)
    cbnz x0, 3f
2:  add x22, x22, #32
    add x23, x23, #1
    cmp x23, #MD_KEYS
    b.lo 1b
    b 8f
3:  mov x10, #1
    lsl x10, x10, x23
    ldr x9, [x19, #MF_HAS]
    orr x9, x9, x10
    str x9, [x19, #MF_HAS]
    add x10, x19, x23, lsl #4
    stp xzr, xzr, [x10]
    ldr x9, [sp, #(64 + DV_SIZE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x11, x12, [sp, #(64 + DV_SIZE + DV_PTR)]
    stp x11, x12, [x10]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// md_read(x0 = const DB *, x1 = MF_*) -> 0 or NOT_MINE
md_read:
    mov x3, x1
    mov x9, #0
1:  add x10, x3, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #MF_SIZE
    b.lo 1b
    ldr w1, [x0, #DB_ROOT_METADATA]
    ADDR x2, md_row
    b SYM(tree_walk)

// md_witness(x0 = the number of the schema in the first page, x1 = STR *): what the witness has to be for it
md_witness:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..51]: digits
    mov w19, w0
    mov x20, x1
    mov x0, #(md_schema_len + 16)
    bl SYM(arena_alloc)
    str x0, [x20]
    ADDR x1, md_schema
    mov x2, #0
    mov x3, #md_schema_len
1:  ldrb w9, [x1, x2]
    strb w9, [x0, x2]
    add x2, x2, #1
    cmp x2, x3
    b.lo 1b
    add x4, sp, #52                 // the number, from its end
    mov w10, #10
2:  udiv w9, w19, w10
    msub w11, w9, w10, w19
    add w11, w11, #'0'
    sub x4, x4, #1
    strb w11, [x4]
    mov w19, w9
    cbnz w19, 2b
    add x5, sp, #52
3:  ldrb w9, [x4]
    strb w9, [x0, x2]
    add x4, x4, #1
    add x2, x2, #1
    cmp x4, x5
    b.lo 3b
    str x2, [x20, #8]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// md_touched(x0 = const MF_*, x1 = SETUP *) -> 1 if issues.jsonl says what it said before and has other marks than those in the rows
//   x19 MF_*  x20 setup  [sp, #32] STR witness, mtime, size  [sp, #80] STR the file  [sp, #96] hash  [sp, #128] hash in hex
md_touched:
    sub sp, sp, #208
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr w9, [x20, #SU_HAS_JSONL]
    cbz w9, 8f
    bl SYM(setup_no_auto_import)
    cbnz x0, 8f
    bl SYM(open_refused_warned)
    cbnz x0, 8f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbnz x0, 8f
    ldr x9, [x19, #(16 * MD_HASH + 8)]
    cmp x9, #64
    b.ne 8f
    ADDR x9, md_true
    mov x10, #md_true_len
    stp x9, x10, [sp, #80]
    add x0, x19, #(16 * MD_UNIMPORTED)
    add x1, sp, #80
    bl md_same
    cbnz x0, 8f
    ldr x0, [x20, #SU_JSONL]
    add x1, x19, #(16 * MD_HASH)
    add x2, sp, #32
    add x3, sp, #48
    add x4, sp, #64
    bl SYM(jsonl_witness)
    cbnz x0, 8f
    add x0, x19, #(16 * MD_FAST)
    add x1, sp, #32
    bl md_same
    cbz x0, 1f
    add x0, x19, #(16 * MD_MTIME)
    add x1, sp, #48
    bl md_same
    cbz x0, 7f
    add x0, x19, #(16 * MD_BYTES)
    add x1, sp, #64
    bl md_same
    cbz x0, 7f
    b 8f
1:  ldr x0, [x20, #SU_JSONL]
    add x1, sp, #80
    bl SYM(file_map)
    cbnz x0, 8f
    ldp x0, x1, [sp, #80]
    add x2, sp, #96
    bl SYM(jsonl_content_hash)
    add x0, sp, #96
    add x1, sp, #128
    bl SYM(hex32)
    ldr x0, [x19, #(16 * MD_HASH)]
    add x1, sp, #128
    mov x2, #64
    bl SYM(k_equal)
    b 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #208
    ret

// uint64_t mend_opens(void): 1 this command opens the database to write, 0 it only reads it, or there is none
FN(mend_opens)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(setup_no_db)
    cbnz x0, 8f
    bl md_kind
    cmp x0, #0
    cset x0, ne
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret
END(mend_opens)

// void mend_look(const DB *db, const SETUP *setup): store_ready, once the rows of `metadata` can be read. What a command that writes would
// find wrong is kept for mend_rows and mend_settle. It changes nothing
//   x19 DB  x20 g_mend  x21 md_kind  [sp, #48] STR  [sp, #64] MF_*
FN(mend_look)
    sub sp, sp, #(64 + MF_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ADDR x20, SYM(g_mend)
    ldr x9, [x20, #ML_ASKED]
    cbnz x9, 9f
    mov x9, #1
    str x9, [x20, #ML_ASKED]
    mov x19, x0
    mov x21, x1
    bl SYM(setup_no_db)
    cbnz x0, 9f
    bl md_kind
    cbz x0, 9f
    str x0, [sp, #40]
    mov x0, #SU_SIZE                // the command's own may be gone when the rows are written
    bl SYM(arena_alloc)
    mov x9, #0
1:  ldr x10, [x21, x9]
    str x10, [x0, x9]
    add x9, x9, #8
    cmp x9, #SU_SIZE
    b.lo 1b
    str x0, [x20, #ML_SETUP]
    mov x0, x19
    add x1, sp, #64
    bl md_read
    cbnz x0, 9f
    ldr x9, [sp, #40]
    cmp x9, #2
    b.ne 2f
    add x0, sp, #64
    ldr x1, [x20, #ML_SETUP]
    bl md_touched
    str x0, [x20, #ML_TOUCH]
2:  add x0, sp, #64
    ldr w1, [x19, #DB_SCHEMA_COOKIE]
    add x2, sp, #48
    bl md_wrong
    str x0, [x20, #ML_NEED]
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + MF_SIZE)
    ret
END(mend_look)

// void mend_reads(const DB *db, const SETUP *setup): mend_look for a command that only reads, where br opens the database to write in spite of it
FN(mend_reads)
    ADDR x9, SYM(g_mend)
    ldr x10, [x9, #ML_SETUP]
    cbnz x10, 1f                    // the command is one that has it looked at anyway
    str xzr, [x9, #ML_ASKED]
    mov x10, #1
    ADDR x9, SYM(g_mend_reads)
    str x10, [x9]
    b SYM(mend_look)
1:  ret
END(mend_reads)

// md_wrong(x0 = const MF_*, w1 = the schema's number, x2 = STR *: the witness as it has to be) -> 1 if a row is missing or the witness is
// another one, else 0
md_wrong:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x2
    mov w0, w1
    mov x1, x2
    bl md_witness
    ldr x9, [x19, #MF_HAS]
    and x9, x9, #((1 << MD_MUST) - 1)
    cmp x9, #((1 << MD_MUST) - 1)
    b.ne 1f
    add x0, x19, #(16 * MD_WITNESS)
    mov x1, x20
    bl md_same
    eor x0, x0, #1
    b 9f
1:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// void mend_begin(void): pager_open, whose pager nobody has looked after yet
FN(mend_begin)
    ADDR x9, SYM(g_mend)
    str xzr, [x9, #ML_DONE]
    ret
END(mend_begin)

// int64_t mend_rows(CHANGE *change, const DB *view): the first thing in a database that is about to change (tables.S). 0 or NOT_MINE
//   x19 change  x20 view  x21 row of md_rows  x22 its number  [sp, #48] STR key  [sp, #64] STR value  [sp, #80] STR mtime, size  [sp, #112] MF_*
FN(mend_rows)
    ADDR x9, SYM(g_mend)
    ldr x10, [x9, #ML_DONE]
    cbz x10, 1f
    mov x0, #0
    ret
1:  sub sp, sp, #(112 + MF_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x10, #1                     // the changes below come here again
    str x10, [x9, #ML_DONE]
    mov x19, x0
    mov x20, x1
    mov x0, x20
    add x1, sp, #112
    bl md_read
    cbnz x0, 9f
    ADDR x21, md_rows
    mov x22, #0
2:  ldr x9, [sp, #(112 + MF_HAS)]
    lsr x9, x9, x22
    and x9, x9, #1
    cbnz x9, 3f
    mov x0, x19
    mov x1, x21
    add x2, x21, #16
    bl SYM(change_metadata)
    cbnz x0, 9f
3:  add x21, x21, #32
    add x22, x22, #1
    cmp x22, #MD_MUST
    b.lo 2b
    ldr x0, [x19, #CHG_PAGER]
    mov w1, #1
    bl SYM(pager_read)
    cbz x0, 9f
    ldr w0, [x0, #40]               // big-endian
    rev w0, w0
    add x1, sp, #64
    bl md_witness
    add x0, sp, #(112 + 16 * MD_WITNESS)
    add x1, sp, #64
    bl md_same
    cbnz x0, 4f
    mov x0, x19
    MD_KEY MD_WITNESS
    add x2, sp, #64
    bl SYM(change_metadata)
    cbnz x0, 9f
4:  ADDR x9, SYM(g_mend)
    ldr x10, [x9, #ML_TOUCH]
    cbz x10, 8f
    ldr x9, [x9, #ML_SETUP]
    ldr x0, [x9, #SU_JSONL]
    add x1, sp, #(112 + 16 * MD_HASH)
    add x2, sp, #64
    add x3, sp, #80
    add x4, sp, #96
    bl SYM(jsonl_witness)
    cbnz x0, 8f                     // it is gone: br leaves the rows then as well
    mov x0, x19
    MD_KEY MD_MTIME
    add x2, sp, #80
    bl SYM(change_metadata)
    cbnz x0, 9f
    mov x0, x19
    MD_KEY MD_BYTES
    add x2, sp, #96
    bl SYM(change_metadata)
    cbnz x0, 9f
    mov x0, x19
    MD_KEY MD_FAST
    add x2, sp, #64
    bl SYM(change_metadata)
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + MF_SIZE)
    ret
END(mend_rows)

// int64_t mend_settle(uint64_t status): main.S, once the command has its answer, and it ended with this status. If the rows were wrong and the command hasn't written them itself,
// they are written now. 0 or NOT_MINE
//   x19 setup  x20 DB  x21 g_mend  x22 status
#define MS_KEPT 64         /* what the answer is: its length, note, fault and notice */
#define MS_MF 112
#define MS_CHANGE (MS_MF + MF_SIZE)
#define MS_HOLD (MS_CHANGE + CHG_SIZE)
#define MS_PAGER (MS_HOLD + H_SIZE)
#define MS_FRAME (MS_PAGER + PG_SIZE)

// uint64_t mend_due(void): 1 if mend_settle would write something, else 0
FN(mend_due)
    ADDR x9, SYM(g_mend)
    ldr x10, [x9, #ML_NEED]
    ldr x11, [x9, #ML_TOUCH]
    orr x10, x10, x11
    cmp x10, #0
    cset x0, ne
    ret
END(mend_due)

FN(mend_settle)
    ADDR x9, SYM(g_mend)
    ldr x10, [x9, #ML_NEED]
    ldr x11, [x9, #ML_TOUCH]
    orr x10, x10, x11
    cbz x10, 11f
    ADDR x10, SYM(g_commit_busy)
    ldr x10, [x10]
    cbz x10, 1f                     // or the command has waited for another program's writer already
11: mov x0, #0
    ret
1:  sub sp, sp, #MS_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x21, x9
    mov x22, x0
    ldr x19, [x21, #ML_SETUP]
    mov x10, #1
    ADDR x9, SYM(g_mend_alone)
    str x10, [x9]
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_LEN]
    ldr x11, [x9, #CTX_FAULT]
    stp x10, x11, [sp, #MS_KEPT]
    ldp x10, x11, [x9, #CTX_NOTE]
    stp x10, x11, [sp, #(MS_KEPT + 16)]
    ADDR x9, SYM(g_notice)
    ldp x10, x11, [x9]
    stp x10, x11, [sp, #(MS_KEPT + 32)]
    mov x9, #MS_MF
2:  add x10, sp, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #MS_FRAME
    b.lo 2b
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    mov x0, x19
    mov x1, #(HOLD_TWO | HOLD_OPENERS_EX | HOLD_OPENERS_TRY) // not that of issues.jsonl: br leaves none behind here
    add x2, sp, #MS_HOLD
    bl SYM(unsaved_hold)
    cbnz x0, 8f
    ldr x0, [x19, #SU_DB]
    mov x1, x20
    bl SYM(db_open)
    cbz x0, 4f
35: cbz x22, 7f
    ldp x10, x11, [sp, #MS_KEPT]    // the command has said why nothing can be written here, and br comes no further either
    ADDR x9, SYM(g_ctx)
    str x10, [x9, #CTX_OUT_LEN]
    str x11, [x9, #CTX_FAULT]
    ldp x10, x11, [sp, #(MS_KEPT + 16)]
    stp x10, x11, [x9, #CTX_NOTE]
    ldp x10, x11, [sp, #(MS_KEPT + 32)]
    ADDR x9, SYM(g_notice)
    stp x10, x11, [x9]
    mov x0, #0
    b 7f
4:  mov x0, x20                     // as it is now: the command may have written it, or an import before it
    add x1, sp, #MS_MF
    bl md_read
    cbnz x0, 7f
    add x0, sp, #MS_MF
    ldr w1, [x20, #DB_SCHEMA_COOKIE]
    add x2, sp, #48
    bl md_wrong
    cbnz x0, 3f
    ldr x9, [x21, #ML_TOUCH]
    cbz x9, 7f                      // x0 is 0
    add x0, sp, #MS_MF
    mov x1, x19
    bl md_touched
    str x0, [x21, #ML_TOUCH]
    cbz x0, 7f
3:  mov x0, x19                     // not store_ready: br writes them also where it then refuses, with an issues.jsonl that wasn't imported
    mov x1, x20
    bl SYM(write_ready_rows)
    cbz x0, 5f
    cmn x0, #2                      // beside a damaged certificate br can't write them either, and says nothing
    b.ne 35b
    mov x0, #0
    b 7f
5:  mov x0, x20
    add x1, sp, #MS_PAGER
    bl SYM(pager_open)
    cbnz x0, 7f
    add x9, sp, #MS_PAGER
    stp x9, x20, [sp, #(MS_CHANGE + CHG_PAGER)]
    str x19, [sp, #(MS_CHANGE + CHG_SETUP)]
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    stp x10, x11, [sp, #(MS_CHANGE + CHG_NOW)]
    add x0, sp, #MS_CHANGE
    mov x1, x20
    bl SYM(mend_rows)
    cbnz x0, 7f
    add x0, sp, #MS_PAGER
    mov x1, x19
    add x2, sp, #MS_HOLD
    bl SYM(pager_commit)
    cbz x0, 7f
    ADDR x9, SYM(g_commit_busy)
    ldr x9, [x9]
    cmp x9, #1
    b.ne 7f
    mov x0, #0                      // br gives these up, and answers
7:  mov x22, x0
    add x0, sp, #MS_HOLD
    bl SYM(hold_drop)
    mov x0, x22
8:  ADDR x9, SYM(g_mend_alone)
    str xzr, [x9]
    cmp x0, #0
    csetm x0, ne
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #MS_FRAME
    ret
END(mend_settle)

// void mend_clear(void): clears pending deferred metadata mends after a command has moved/replaced the database family.
FN(mend_clear)
    ADDR x9, SYM(g_mend)
    stp xzr, xzr, [x9, #ML_NEED]
    ret
END(mend_clear)
NOTE_STACK
