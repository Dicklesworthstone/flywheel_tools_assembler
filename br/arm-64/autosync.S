// autosync.S (arm64): `.sync.lock` around the import before a command (main.rs, "Phase 3: Auto-Import"). `br` takes the lock for that import
// without waiting, and drops it before the command itself. If somebody else has it, the import is left out, and the command answers from the
// database as it is, just as with --no-auto-import. Some commands then look at issues.jsonl once more by themselves, without the lock
// (auto_import_storage_ctx_if_stale): those import it all the same, but only behind their first checks.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"

#define STATUS_VALIDATION 4

BSS_SYM(g_autosync, 24, 3)          // STR: the tracker's folder. u64: 0 no import was needed, 1 it had the lock, 2 it was done without it

TEXT_LIT as_name, SEP_S ".sync.lock"

RODATA
as_startup:         // should_auto_import(): the commands with that import. Behind the first 0xff those that look again by themselves
    .byte CMD_LIST, CMD_SHOW, CMD_SEARCH, CMD_COORDINATION, CMD_COORDINATION_STATUS, CMD_READY, CMD_SCHEDULER, CMD_BLOCKED, CMD_COUNT, CMD_STALE
    .byte CMD_STATS, CMD_STATUS, CMD_CHANGELOG, CMD_GRAPH, CMD_CREATE, CMD_DELETE, CMD_Q, CMD_COMMENTS, CMD_COMMENTS_LIST, CMD_DEP
    .byte CMD_DEP_LIST, CMD_DEP_TREE, CMD_DEP_CYCLES, CMD_LABEL, CMD_LABEL_LIST_ALL, CMD_LABEL_RENAME, CMD_EPIC, CMD_EPIC_STATUS
    .byte CMD_EPIC_CLOSE_ELIGIBLE, CMD_GATE, CMD_GATE_LIST, CMD_CAPACITY, CMD_CAPACITY_EXEMPTIONS, CMD_QUERY, CMD_QUERY_SAVE, CMD_QUERY_RUN
    .byte CMD_QUERY_LIST, CMD_QUERY_DELETE, 0xff
    .byte CMD_UPDATE, CMD_CLOSE, CMD_REOPEN, CMD_DEFER, CMD_UNDEFER, CMD_COMMENTS_ADD, CMD_DEP_ADD, CMD_DEP_IMPORT, CMD_DEP_REMOVE, CMD_LABEL_ADD
    .byte CMD_LABEL_REMOVE, CMD_GATE_REPORT, CMD_CAPACITY_EXEMPT, CMD_CAPACITY_RENEW, CMD_CAPACITY_REVOKE, 0xff
    .byte CMD_LINT, CMD_LABEL_LIST, 0xff          // these only where an id is given
TEXT
.p2align 2

// as_open(x0 = STR *dir, w1 = flags): .sync.lock, or -errno
as_open:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0]
    mov w21, w1
    add x0, x20, #16
    bl SYM(arena_alloc)
    mov x22, x0
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    strb w10, [x22, x9]
    add x9, x9, #1
    b 1b
2:  add x11, x22, x20
    ADDR x12, as_name
    mov x13, #as_name_len
    mov x9, #0
3:  ldrb w10, [x12, x9]
    strb w10, [x11, x9]
    add x9, x9, #1
    cmp x9, x13
    b.lo 3b
    mov x0, x22
    mov w1, w21
    mov x2, #0666
    bl SYM(sys_open)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// as_kind(void) -> 0: no import before the command. 1: that one is the only one. 2: the command looks again by itself
as_kind:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    bl SYM(line_cmd_id)
    ADDR x9, as_startup
    mov x10, #0                     // which of the three lists
1:  ldrb w11, [x9], #1
    cmp w11, #0xff
    b.eq 2f
    cmp x11, x0
    b.ne 1b
    cmp x10, #2
    add x10, x10, #1
    csel x0, x0, x10, eq
    b.ne 9f
    add x1, sp, #16                 // LINE
    bl SYM(line_command)
    cbnz x0, 8f
    ldr w9, [sp, #(16 + L_NWORDS)]
    cmp w9, #0
    cset x0, ne
    add x0, x0, #1
    b 9f
2:  add x10, x10, #1
    cmp x10, #3
    b.lo 1b
8:  mov x0, #0
9:  ldp x29, x30, [sp], #48
    ret

// int64_t autosync_due(void): 1 if `br` looks at the start of this command whether issues.jsonl has changed, else 0
FN(autosync_due)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl as_kind
    cmp x0, #0
    cset x0, ne
    ldp x29, x30, [sp], #16
    ret
END(autosync_due)

// int64_t autosync_skips(const SETUP *): asked where an import is due before the command. 1 if `br` leaves it out, since somebody else has
// the lock: then setup_no_auto_import() says so from now on. Else 0
FN(autosync_skips)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ADDR x19, SYM(g_autosync)
    ldr x9, [x19, #16]
    cbnz x9, 8f                     // that is settled
    ldp x9, x10, [x0, #SU_DIR]
    stp x9, x10, [x19]
    bl as_kind
    mov x20, x0
    cbz x20, 8f
    mov x0, x19
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_CLOEXEC)
    bl as_open
    cmn x0, #E_NOENT
    b.eq 5f
    tbnz x0, #63, 8f                // import.S has that looked at
    mov x21, x0
    mov x1, #(LOCK_EX | LOCK_NB)
    bl SYM(sys_flock)
    mov x22, x0
    mov x0, x21
    bl SYM(sys_close)
    cmn x22, #E_WOULDBLOCK
    b.ne 5f
    mov x9, #2
    str x9, [x19, #16]
    cmp x20, #2
    b.eq 8f
    bl SYM(setup_leave_import)
    mov x0, #1
    b 9f
5:  mov x9, #1
    str x9, [x19, #16]
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(autosync_skips)

// int64_t autosync_settle(uint64_t status): from main.S, when the answer is complete. The import had the lock: its file is there from now on. It
// was done without the lock, and the command then stopped at a check: whether `br` had come to its import by then isn't known here. 0 or NOT_MINE
FN(autosync_settle)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    ADDR x0, SYM(g_autosync)
    ldr x9, [x0, #16]
    cbz x9, 8f
    cmp x9, #2
    b.eq 2f
    NUMBER w1, (O_RDWR | O_CREAT | O_CLOEXEC)
    bl as_open
    tbnz x0, #63, 8f
    bl SYM(sys_close)
    b 8f
2:  bl SYM(setup_no_auto_import)
    cbnz x0, 8f
    ldr x10, [sp, #16]
    cmp x10, #STATUS_VALIDATION
    b.eq 9f
8:  mov x0, #0
    ldp x29, x30, [sp], #32
    ret
9:  mov x0, #NOT_MINE
    ldp x29, x30, [sp], #32
    ret
END(autosync_settle)

NOTE_STACK
