// projects.S (arm64): links to other projects, `external:PROJECT:CAPABILITY`, for the projects whose folders the configuration names
// (external_projects.PROJECT: PATH). Such a link is satisfied once a closed issue over there has the label provides:CAPABILITY.
//
// As br does it (cli/commands/mod.rs, auto_import_external_projects_if_stale, and storage/sqlite.rs, query_external_project_capabilities): it
// opens every project under its .write.lock and imports what is new there, unless the line's own tracker doesn't import. What goes wrong in
// that is not said. Then it asks the project's database as it is.
//
// A command finds out in the middle of its work that it needs them. It says so (projects_ask) and ends, parts.S looks into each project as if it
// were a part of the command, and runs the command again, which now knows. Nothing is written before the last run has its answer.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "line.h"
#include "parts.h"
#include "typed.h"
#include "hold.h"

// What a project provides: a list of these
#define PV_NEXT 0
#define PV_NAME 8                   // STR, behind "provides:"
#define PV_ISSUE 24                 // STR: whose label it is
#define PV_IS_DONE 40
#define PV_SIZE 48

#define S_IFMT 0xF000
#define S_IFREG 0x8000
#define S_IFDIR 0x4000

BSS_SYM(g_projects, 8, 3)           // 1 once this run has met a link that may lead to another project, and that `br` would ask about

RODATA
TEXT_LIT pj_labels, "labels"
TEXT_LIT pj_issues, "issues"
TEXT_LIT pj_provides, "provides:"
TEXT_LIT pj_closed, "closed"
TEXT_LIT pj_blocked, "blocked"
TEXT_LIT pj_waits, "\xe2\x8f\xb3 "
TEXT_LIT pj_done, "\xe2\x9c\x93 "
TEXT_LIT pj_here, "."
TEXT_LIT pj_beads, ".beads"
TEXT_LIT pj_beads_2, "_beads"
TEXT_LIT pj_metadata, "metadata.json"
TEXT_LIT pj_db_name, "beads.db"
TEXT_LIT pj_jsonl_name, "issues.jsonl"
TEXT_LIT pj_jsonl_old, "beads.jsonl"
pj_env_jsonl: .asciz "BEADS_JSONL="
pj_env_cache: .asciz "BEADS_CACHE_DIR="
pj_magic: .ascii "SQLite format 3\0"
#define PJ_MAGIC 16

TEXT

// pj_same(p, n, q, m) -> 1 if the two texts are equal
.p2align 2
pj_same:
    cmp x1, x3
    b.ne 8f
    cbz x1, 7f
    mov x9, x2
    mov x2, x1
    mov x1, x9
    b SYM(k_equal)
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret

// pj_is(const char *path, uint64_t kind) -> 1 if that is there, with links followed, and is of that kind (S_IFREG, S_IFDIR)
//   x19 kind
.p2align 2
pj_is:
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    add x1, sp, #32
    bl SYM(sys_stat)
    cbnz x0, 8f
    add x9, sp, #32
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #S_IFMT
    cmp x10, x19
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret

// pj_size(const char *path) -> how many bytes that file has, or -1 if it isn't there
.p2align 2
pj_size:
    sub sp, sp, #(16 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    add x1, sp, #16
    bl SYM(sys_stat)
    cbnz x0, 8f
    add x9, sp, #16
    ldr x0, [x9, #STAT_SIZE_OFF]
    b 9f
8:  mov x0, #-1
9:  ldp x29, x30, [sp]
    add sp, sp, #(16 + STAT_STRUCT)
    ret

// pj_leaf(p, n) -> 1 if the path's last name is .beads or _beads, as Path::file_name takes it: without slashes and "/." behind it
.p2align 2
pj_leaf:
1:  cbz x1, 8f
    add x9, x0, x1
    ldrb w10, [x9, #-1]
    CMP_SEP w10
    b.eq 2f
    cmp w10, #'.'
    b.ne 3f
    cmp x1, #2
    b.lo 8f
    ldrb w10, [x9, #-2]
    CMP_SEP w10
    b.ne 3f
2:  sub x1, x1, #1
    b 1b
3:  cmp x1, #6
    b.lo 8f
    b.eq 4f
    ldrb w10, [x9, #-7]
    CMP_SEP w10
    b.ne 8f
4:  sub x0, x9, #6
    ldrb w10, [x0]
    ADDR x1, pj_beads
    cmp w10, #'.'
    b.eq 5f
    ADDR x1, pj_beads_2
5:  mov x2, #6
    b SYM(k_equal)
8:  mov x0, #0
    ret

// pj_parent(const STR *path, STR *out): the folder in which the path's last name lies
.p2align 2
pj_parent:
    ldp x9, x10, [x0]
1:  cmp x10, #1
    b.ls 3f
    sub x10, x10, #1
    ldrb w11, [x9, x10]
    CMP_SEP w11
    b.ne 1b
3:  stp x9, x10, [x1]
    ret

// pj_names(PROJECT *p): what its metadata.json says: the database's path, and whether br finds anything there to import. 0, or NOT_MINE
//   x19 p
.p2align 2
pj_names:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] = STR the file, its text  [sp, #48] = STR, an error, a path  [sp, #64] = the record (TYM_SIZE)  [sp, #112] = STR, a name
    mov x19, x0
    stp xzr, xzr, [sp, #64]
    stp xzr, xzr, [sp, #80]
    ldp x0, x1, [x19, #PJ_DIR]
    ADDR x2, pj_metadata
    mov x3, #pj_metadata_len
    add x4, sp, #32
    bl SYM(path_join)
    cbz x0, 8f
    ldr x0, [sp, #32]
    add x1, sp, #32
    bl SYM(file_map)
    cbz x0, 1f
    cmn x0, #E_NOENT
    b.eq 2f
    b 8f
1:  ldp x0, x1, [sp, #32]
    bl SYM(k_utf8)
    cbz x0, 6f
    ldp x0, x1, [sp, #32]
    mov x2, #TYPED_METADATA
    add x3, sp, #64
    add x4, sp, #48
    bl SYM(typed_json)
    tbnz x0, #63, 8f
    cbnz x0, 6f

2:  ldp x9, x10, [sp, #(64 + TYM_DATABASE)]
    stp x9, x10, [sp, #112]
    add x0, sp, #112
    bl SYM(text_trim)
    ldp x2, x3, [sp, #(64 + TYM_DATABASE)]      // blank: the usual one. Else it's taken with its blanks
    ldr x9, [sp, #120]
    cbnz x9, 21f
    ADDR x2, pj_db_name
    mov x3, #pj_db_name_len
21: ldp x0, x1, [x19, #PJ_DIR]
    add x4, x19, #PJ_DB
    bl SYM(path_join)
    cbz x0, 8f
    ldr x0, [x19, #PJ_DB]
    mov x1, #S_IFREG
    bl pj_is
    cbnz x0, 7f

    ldp x9, x10, [sp, #(64 + TYM_JSONL)]
    stp x9, x10, [sp, #112]
    add x0, sp, #112
    bl SYM(text_trim)
    ldr x9, [sp, #120]
    cbz x9, 3f
    ldp x0, x1, [sp, #(64 + TYM_JSONL)]
    ADDR x2, pj_jsonl_name
    mov x3, #pj_jsonl_name_len
    bl pj_same
    cbnz x0, 3f
    ldp x2, x3, [sp, #(64 + TYM_JSONL)]
    bl pj_there
    tbnz x0, #63, 8f
    cbnz x0, 7f
    bl pj_usual                     // br may take one of these, if that name is one that it doesn't take
    cbz x0, 4f
    b 8f
3:  bl pj_usual
    tbnz x0, #63, 8f
    cbnz x0, 7f
4:  mov x9, #PJF_NOTHING
    str x9, [x19, #PJ_FLAGS]
    b 7f
6:  mov x9, #PJF_OUT                // br can't read it, and leaves the project out
    str x9, [x19, #PJ_FLAGS]
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// pj_usual(x19 = PROJECT *): 1 if issues.jsonl or beads.jsonl is there, 0, or NOT_MINE
.p2align 2
pj_usual:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x2, pj_jsonl_name
    mov x3, #pj_jsonl_name_len
    bl pj_there
    cbnz x0, 9f
    ADDR x2, pj_jsonl_old
    mov x3, #pj_jsonl_old_len
    bl pj_there
9:  ldp x29, x30, [sp], #16
    ret

// pj_there(x19 = PROJECT *, x2, x3 = a name): 1 if a file with that name is in its folder, 0, or NOT_MINE
.p2align 2
pj_there:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    ldp x0, x1, [x19, #PJ_DIR]
    add x4, sp, #16
    bl SYM(path_join)
    cbz x0, 8f
    ldp x0, x9, [sp, #16]
    stp x0, x9, [x19, #PJ_JSONL]
    mov x1, #S_IFREG
    bl pj_is
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x29, x30, [sp], #32
    ret

// pj_collect(SETUP *own, PART *part): the projects that the configuration of the tracker that is open now names, into the part. 0 or NOT_MINE
//   x19 own  x20 part  x21 the projects  x22 how many  x23 which entry  x24 PROJECT *  x25 how many there can be
//   [sp, #80] = STR name  [sp, #96] = STR value  [sp, #112] = STR, the folder that relative paths begin in  [sp, #128] = STR, the own folder without links
.p2align 2
pj_collect:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    mov x20, x1
    ADDR x0, pj_env_jsonl           // each project's files would lie there, too
    bl SYM(env_find)
    cbnz x0, 8f
    ADDR x0, pj_env_cache
    bl SYM(env_find)
    cbnz x0, 8f
    ldr x0, [x19, #SU_DIR]
    add x1, sp, #128
    bl SYM(file_canon_dir)
    cbnz x0, 8f

    ldr x23, [x20, #PT_FLAGS]       // does br import there?
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.ne 1f
    bl SYM(setup_no_db)
    cbnz x0, 1f
    bl SYM(setup_no_auto_import)
    cbnz x0, 1f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbnz x0, 1f
    mov x0, #0
    bl SYM(part_gated)              // then br has turned it off for the whole line
    cbz x0, 2f
1:  orr x23, x23, #PTF_PLAIN
2:  str x23, [x20, #PT_FLAGS]

    mov x25, #0
3:  mov x0, x25
    add x1, sp, #80
    add x2, sp, #96
    bl SYM(setup_project)
    cbz x0, 4f
    add x25, x25, #1
    b 3b
4:  mov x9, #PJ_SIZE
    mul x0, x25, x9
    bl SYM(arena_alloc)
    mov x21, x0
    mov x22, #0
    mov x23, #0
    add x0, x19, #SU_DIR
    add x1, sp, #112
    bl pj_parent
5:  cmp x23, x25
    b.hs 7f
    mov x0, x23
    add x1, sp, #80
    add x2, sp, #96
    bl SYM(setup_project)
    str x0, [sp, #144]
    add x23, x23, #1
    ldr x9, [sp, #104]
    cbnz x9, 50f
    ADDR x9, pj_here                // no path: the folder itself, so this very tracker
    mov x10, #pj_here_len
    stp x9, x10, [sp, #96]
50:
    mov x24, x21                    // the same name again: what a command's settings say counts more than what the start's do
    mov x9, #PJ_SIZE
    madd x10, x22, x9, x21
51: cmp x24, x10
    b.hs 52f
    ldp x0, x1, [sp, #80]
    ldp x2, x3, [x24, #PJ_NAME]
    str x10, [sp, #152]
    bl pj_same
    ldr x10, [sp, #152]
    cbnz x0, 53f
    add x24, x24, #PJ_SIZE
    b 51b
53: ldr x9, [sp, #144]
    ldr x10, [x24, #PJ_LAYER]
    cmp x9, x10
    b.eq 8f                         // two spellings in one: chance decides
    b 54f
52: add x22, x22, #1
54: ldr x9, [sp, #144]
    str x9, [x24, #PJ_LAYER]
    str xzr, [x24, #PJ_FLAGS]
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x24, #PJ_NAME]
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [sp, #96]
    add x4, x24, #PJ_DIR
    bl SYM(path_join)               // an absolute one stays as it is
    cbz x0, 8f
    b 5b

7:  stp x21, x22, [x20, #PT_PROJECTS]
    mov x24, x21
    mov x23, x22
71: cbz x23, 79f
    sub x23, x23, #1
    ldp x0, x1, [x24, #PJ_DIR]
    bl pj_leaf
    cbnz x0, 73f
    ldp x9, x10, [x24, #PJ_DIR]
    stp x9, x10, [sp, #96]
    mov x0, x9
    mov x1, x10
    ADDR x2, pj_beads_2
    mov x3, #pj_beads_2_len
    add x4, x24, #PJ_DIR
    bl SYM(path_join)
    cbz x0, 8f
    ldr x0, [x24, #PJ_DIR]
    mov x1, #S_IFDIR
    bl pj_is
    cbnz x0, 73f
    ldp x0, x1, [sp, #96]
    ADDR x2, pj_beads
    mov x3, #pj_beads_len
    add x4, x24, #PJ_DIR
    bl SYM(path_join)
    cbz x0, 8f
73: ldr x0, [x24, #PJ_DIR]
    mov x1, #S_IFDIR
    bl pj_is
    cbnz x0, 74f
    mov x9, #PJF_OUT                // there is no such folder
    str x9, [x24, #PJ_FLAGS]
    b 78f
74: ldr x0, [x24, #PJ_DIR]
    add x1, x24, #PJ_CANON
    bl SYM(file_canon_dir)
    cbnz x0, 8f
    mov x25, x21
75: cmp x25, x24
    b.hs 76f
    ldp x2, x3, [x25, #PJ_CANON]
    add x25, x25, #PJ_SIZE
    cbz x2, 75b
    ldp x0, x1, [x24, #PJ_CANON]
    bl pj_same
    cbz x0, 75b
    sub x9, x25, #PJ_SIZE           // two names for one tracker: it is asked once
    str x9, [x24, #PJ_SAME]
    mov x10, #PJF_OUT
    str x10, [x24, #PJ_FLAGS]
    ldr x10, [x9, #PJ_FLAGS]
    tst x10, #PJF_CLIMBS
    b.eq 78f
    ldp x0, x1, [x24, #PJ_DIR]
    bl SYM(path_climbs)
    cbnz x0, 78f
    ldr x9, [x24, #PJ_SAME]         // by this path br can import there
    ldp x10, x11, [x24, #PJ_DIR]
    stp x10, x11, [x9, #PJ_DIR]
    str xzr, [x9, #PJ_FLAGS]
    mov x0, x9
    bl pj_names
    cbnz x0, 8f
    b 78f
76: mov x0, x24
    bl pj_names
    cbnz x0, 8f
    ldp x0, x1, [x24, #PJ_CANON]
    ldp x2, x3, [sp, #128]
    bl pj_same
    cbnz x0, 77f
    ldp x0, x1, [x24, #PJ_DIR]
    bl SYM(path_climbs)
    cbz x0, 78f
    ldr x9, [x24, #PJ_FLAGS]
    orr x9, x9, #PJF_CLIMBS
    str x9, [x24, #PJ_FLAGS]
    b 78f
77: ldr x9, [x24, #PJ_FLAGS]        // the own tracker
    orr x9, x9, #PJF_OWN
    str x9, [x24, #PJ_FLAGS]
    ldr x9, [x20, #PT_FLAGS]
    tst x9, #PTF_PLAIN
    b.eq 771f
    ADDR x9, SYM(g_pending)         // `br` has written by now what is still to be written here, such as the whole database
    ldr x9, [x9, #PN_IMAGE]
    cbnz x9, 8f
    b 78f
771: add x0, sp, #96
    bl SYM(setup_db_setting)
    cbnz x0, 8f                     // the command has another database open than the one that is asked and filled here
78: add x24, x24, #PJ_SIZE
    b 71b
79: mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// uint64_t projects_known(void): for a link that leads out and keeps an issue waiting. 1 if project_has can answer: the projects have been asked, or none
// is configured. 0 if not yet: then the command goes on as without that link, and calls projects_ask where `br` asks
FN(projects_known)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_projects)
    mov x10, #1
    str x10, [x9]
    bl SYM(part_running)
    cbz x0, 1f
    ldr x9, [x0, #PT_ASKS]
    cmp x9, #PTA_KNOWN
    b.eq 7f
1:  bl SYM(setup_external_projects)
    cmp x0, #0
    cset x0, eq
    b 9f
7:  mov x0, #1
9:  ldp x29, x30, [sp], #16
    ret
END(projects_known)

// int64_t projects_links(const SET *set): the same for a command that asks only for some issues, while `br` looks at all links (storage/sqlite.rs,
// has_external_dependencies): does one of them keep an issue waiting for another project? 0 or NOT_MINE
//   x19 ISSUE *  x20 how many are left  x21 DEP *  x22 how many of them
FN(projects_links)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x0, [sp, #48]
    ldp x19, x20, [x0, #S_ISSUES]
    bl SYM(setup_external_projects)
    cbz x0, 7f
1:  cbz x20, 65f
    ldr x21, [x19, #I_DEPS]
    ldr w22, [x19, #I_NDEPS]
2:  cbz w22, 6f
    ldp x0, x1, [x21, #D_TYPE]
    bl SYM(link_kind)
    cbz x0, 5f
    cmp x0, #2
    b.eq 3f
    ldp x0, x1, [x21, #D_TARGET]
    bl SYM(id_is_external)
    cbz x0, 5f
    bl SYM(projects_known)
    b 7f
3:  ldp x0, x1, [x19, #I_ID]
    bl SYM(id_is_external)
    cbnz x0, 8f
5:  add x21, x21, #DEP_SIZE
    sub w22, w22, #1
    b 2b
6:  add x19, x19, #ISSUE_SIZE
    sub x20, x20, #1
    b 1b
65: ldr x0, [sp, #48]
    bl SYM(set_lost_waits)
    cmp x0, #2
    b.ne 7f
    bl SYM(projects_known)
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(projects_links)

// int64_t projects_ask(SETUP *own, int64_t (*handler)(void)): where `br` asks other projects, if projects_known has been called in this run. 0: all is
// known, go on. NOT_MINE: the command ends with that. Else its status, with PARTS_DONE if it has run again and is done. own: the tracker that is open now
//   x19 own  x20 handler  x21 part
FN(projects_ask)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x9, SYM(g_projects)
    ldr x9, [x9]
    cbz x9, 7f
    bl SYM(part_running)
    mov x21, x0
    cbz x21, 1f
    ldr x9, [x21, #PT_ASKS]
    cmp x9, #PTA_KNOWN
    b.eq 7f
1:  mov x0, x19                     // first it loads the whole configuration
    bl SYM(config_refused)
    cbnz x0, 9f
    bl SYM(setup_external_projects)
    cbz x0, 7f
    cbz x21, 2f
    mov x0, x19
    mov x1, x21
    bl pj_collect
    cbnz x0, 8f
    mov x9, #PTA_ASKS               // parts.S looks for it
    str x9, [x21, #PT_ASKS]
    b 8f
2:  mov x0, #PT_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    mov x9, #PTF_ALONE
    str x9, [x21, #PT_FLAGS]
    mov x0, x19
    mov x1, x21
    bl pj_collect
    cbnz x0, 8f
    mov x9, #PTA_ASKS
    str x9, [x21, #PT_ASKS]
    mov x0, x21
    mov x1, x20
    bl SYM(parts_alone)
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(projects_ask)

// uint64_t project_has(const uint8_t *p, uint64_t n): 1 if the link to external:PROJECT:CAPABILITY is satisfied, else 0
//   x19 the capability  x20 its length  x21 PROJECT *  x22 how many are left
FN(project_has)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = STR, the project
    cmp x1, #12                     // external:P:C
    b.lo 8f
    add x19, x0, #9
    sub x20, x1, #9
    mov x9, #0
1:  cmp x9, x20
    b.hs 8f
    ldrb w10, [x19, x9]
    cmp w10, #':'
    b.eq 2f
    add x9, x9, #1
    b 1b
2:  stp x19, x9, [sp, #48]
    add x10, x9, #1
    add x19, x19, x10
    subs x20, x20, x10
    b.eq 8f
    cbz x9, 8f
    bl SYM(part_running)
    cbz x0, 8f
    ldr x9, [x0, #PT_ASKS]
    cmp x9, #PTA_KNOWN
    b.ne 8f
    ldp x21, x22, [x0, #PT_PROJECTS]
3:  cbz x22, 8f
    ldp x0, x1, [sp, #48]
    ldp x2, x3, [x21, #PJ_NAME]
    bl pj_same
    cbnz x0, 4f
    add x21, x21, #PJ_SIZE
    sub x22, x22, #1
    b 3b
4:  ldr x9, [x21, #PJ_SAME]
    cmp x9, #0
    csel x21, x9, x21, ne
    ldr x0, [x21, #PJ_CAPS]
    mov x1, x19
    mov x2, x20
    bl pj_provides_it
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(project_has)

// void project_title(const uint8_t *p, uint64_t n, STR *title or 0, STR *status or 0): how `br` shows a link to external:..: an hourglass or a check mark, and
// PROJECT:CAPABILITY, or all of it if one of the two is missing. Its status is blocked or closed
//   x19 p  x20 n  x21 title  x22 status  x23 the mark
FN(project_title)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    bl SYM(project_has)
    ADDR x23, pj_waits
    ADDR x9, pj_blocked
    mov x10, #pj_blocked_len
    cbz x0, 1f
    ADDR x23, pj_done
    ADDR x9, pj_closed
    mov x10, #pj_closed_len
1:  cbz x22, 2f
    stp x9, x10, [x22]
2:  cbz x21, 9f
    add x9, x19, #9
    add x10, x19, x20
3:  cmp x9, x10                     // behind external: the first colon
    b.hs 4f
    ldrb w11, [x9], #1
    cmp w11, #':'
    b.ne 3b
    cmp x9, x10
    b.hs 4f
    add x11, x19, #10
    cmp x9, x11
    b.eq 4f
    add x19, x19, #9
    sub x20, x20, #9
4:  add x0, x20, #4                 // both marks have four bytes
    bl SYM(arena_alloc)
    add x10, x20, #4
    stp x0, x10, [x21]
    ldr w9, [x23]
    str w9, [x0]
    add x0, x0, #4
5:  cbz x20, 9f
    ldrb w9, [x19], #1
    strb w9, [x0], #1
    sub x20, x20, #1
    b 5b
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(project_title)

// pj_provides_it(the first of a list, p, n) -> 1 if that capability is in it
//   x19 the list  x20 p  x21 n
.p2align 2
pj_provides_it:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
1:  cbz x19, 8f
    mov x0, x20
    mov x1, x21
    ldp x2, x3, [x19, #PV_NAME]
    bl pj_same
    cbnz x0, 9f
    ldr x19, [x19, #PV_NEXT]
    b 1b
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// pj_label(const STR *label, const STR *issue, the list's place): if the label is provides:SOMETHING it goes in front of the list
//   x19 label  x20 issue  x21 the list's place
.p2align 2
pj_label:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldp x0, x9, [x19]
    mov x10, #pj_provides_len
    cmp x9, x10
    b.lo 9f
    ADDR x1, pj_provides
    mov x2, #pj_provides_len
    bl SYM(k_equal)
    cbz x0, 9f
    mov x0, #PV_SIZE
    bl SYM(arena_alloc)
    ldr x9, [x21]
    str x9, [x0, #PV_NEXT]
    str x0, [x21]
    ldp x9, x10, [x19]
    mov x11, #pj_provides_len
    add x9, x9, x11
    sub x10, x10, x11
    stp x9, x10, [x0, #PV_NAME]
    ldp x9, x10, [x20]
    stp x9, x10, [x0, #PV_ISSUE]
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// pj_look(void): the command's place in a run for another project: opens it as br does, with the import, and notes what it provides. A status with
// br's error where br can't: that isn't said, and the database is asked as it is. Or NOT_MINE
//   x19 part  x20 PROJECT *  x21 SETUP *  x22 ISSUE *  x23 how many are left  x24 a label  x25 how many of them
//   [sp, #80] = STR  [sp, #96] = SET
.p2align 2
pj_look:
    sub sp, sp, #(96 + SET_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    bl SYM(part_running)
    mov x19, x0
    ldr x20, [x19, #PT_PROJECT]
    str xzr, [x20, #PJ_CAPS]
    mov x0, #SU_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    ldr x9, [x20, #PJ_FLAGS]
    tst x9, #PJF_CLIMBS
    b.eq 0f
    ldr x0, [x20, #PJ_DB]
    bl pj_size
    cbz x0, 8f                      // br can't fill it
    tbnz x0, #63, 10f
0:  ADDR x9, SYM(g_ctx)             // br takes this tracker's lock first, and waits for it once. If it can't, or can't read the settings, it doesn't open it
    ldr x9, [x9, #CTX_FLAGS]
    str x9, [sp, #72]
    mov x0, x21
    ldr x1, [x20, #PJ_DIR]
    bl SYM(setup_settings_of)
    tbnz x0, #63, 8f
    cbnz x0, 6f
    add x0, sp, #80
    bl SYM(setup_db_setting)
    cbnz x0, 11f
    ldp x9, x10, [x20, #PJ_DB]
    stp x9, x10, [x21, #SU_DB]
    mov x0, x21
    bl SYM(setup_can_lock)
    tbnz x0, #63, 8f
    cbnz x0, 6f
11: ADDR x9, SYM(g_ctx)
    ldr x10, [sp, #72]
    str x10, [x9, #CTX_FLAGS]
    mov x0, #SU_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    ldr x1, [x20, #PJ_DIR]
    bl SYM(setup_open_abroad)
    ldr x9, [x21, #SU_DB]
    cbz x9, 1f                      // br reads the settings, and only then takes its lock
    str x21, [x19, #PT_SETUP]
1:  cbnz x0, 8f
    mov x0, x21
    bl SYM(part_opened)
    mov x0, x21
    add x1, sp, #96
    bl SYM(issue_all)
    cbz x0, 2f
    mov x0, x21
    bl SYM(read_failed)
    b 9f
2:  bl SYM(setup_no_db)             // its own settings can lead it away from the database that is asked afterwards
    cbnz x0, 6f
    add x0, sp, #80
    bl SYM(setup_db_setting)
    cbnz x0, 6f
    ldp x22, x23, [sp, #(96 + S_ISSUES)]
3:  cbz x23, 7f
    mov x0, x22
    mov x1, #I_STATUS
    add x2, sp, #80
    bl SYM(issue_text)
    tbnz x0, #63, 8f
    ldp x0, x1, [sp, #80]
    ADDR x2, pj_closed
    mov x3, #pj_closed_len
    bl pj_same
    cbz x0, 5f
    ldr x24, [x22, #I_LABELS]
    ldr w25, [x22, #I_NLABELS]
4:  cbz x25, 5f
    mov x0, x24
    mov x1, x22                     // I_ID is its first field
    add x2, x20, #PJ_CAPS
    bl pj_label
    add x24, x24, #16
    sub x25, x25, #1
    b 4b
5:  add x22, x22, #ISSUE_SIZE
    sub x23, x23, #1
    b 3b
10: mov x0, x21                     // there is none, and br can't make one from issues.jsonl by that path. But it takes its locks for it
    ldr x1, [x20, #PJ_DIR]
    bl SYM(setup_settings_of)
    tbnz x0, #63, 8f
    cbnz x0, 6f
    ldp x9, x10, [x20, #PJ_DB]
    stp x9, x10, [x21, #SU_DB]
    ldp x9, x10, [x20, #PJ_JSONL]
    stp x9, x10, [x21, #SU_JSONL]
    mov x0, #H_SIZE
    bl SYM(arena_alloc)
    mov x22, x0
    mov x2, x0
    mov x0, x21
    mov x1, #(HOLD_TWO | HOLD_JSONL)
    bl SYM(hold_take)
    cbnz x0, 9f
    mov x0, x22
    bl SYM(hold_drop)
6:  mov x0, #8
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(96 + SET_SIZE)
    ret

// pj_label_row(DB_ROW *, the list's place): a row of `labels`
//   x19 row  x20 the list's place
.p2align 2
pj_label_row:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR, the issue  [sp, #48] = STR, the label
    mov x19, x0
    mov x20, x1
    mov x1, #0
    add x2, sp, #32
    bl SYM(row_text)
    cmp x0, #0
    b.le 9f
    mov x0, x19
    mov x1, #1
    add x2, sp, #48
    bl SYM(row_text)
    cmp x0, #0
    b.le 9f
    add x0, sp, #48
    add x1, sp, #32
    mov x2, x20
    bl pj_label
    mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// pj_issue_row(DB_ROW *, the list's place): a row of `issues`. What a closed one provides is done
//   x19 row  x20 the list
.p2align 2
pj_issue_row:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR
    mov x19, x0
    ldr x20, [x1]
    mov x1, #7                      // status
    add x2, sp, #32
    bl SYM(row_text)
    cmp x0, #0
    b.le 9f
    ldp x0, x1, [sp, #32]
    ADDR x2, pj_closed
    mov x3, #pj_closed_len
    bl pj_same
    cbz x0, 9f
    mov x0, x19
    mov x1, #0
    add x2, sp, #32
    bl SYM(row_text)
    cmp x0, #0
    b.le 9f
1:  ldp x0, x1, [sp, #32]
    ldp x2, x3, [x20, #PV_ISSUE]
    bl pj_same
    cbz x0, 2f
    mov x9, #1
    str x9, [x20, #PV_IS_DONE]
2:  ldr x20, [x20, #PV_NEXT]
    cbnz x20, 1b
    mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// pj_wal_of(p, n) -> the path with -wal behind it, ends with a NUL
//   x19 p  x20 n
.p2align 2
pj_wal_of:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x1, #5
    bl SYM(arena_alloc)
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  add x9, x0, x20
    mov w10, #'-'
    strb w10, [x9]
    mov w10, #'w'
    strb w10, [x9, #1]
    mov w10, #'a'
    strb w10, [x9, #2]
    mov w10, #'l'
    strb w10, [x9, #3]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// pj_plain(PROJECT *): what its database says as it is. 0 or NOT_MINE
//   x19 PROJECT *  x20 DB *
.p2align 2
pj_plain:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR a file, then the list
    mov x19, x0
    str xzr, [x19, #PJ_CAPS]
    ldr x0, [x19, #PJ_DB]
    mov x1, #S_IFREG
    bl pj_is
    cbz x0, 9f                      // no database: it provides nothing
    ldr x0, [x19, #PJ_DB]           // a file that nobody may read, an empty one, and one that is no database: nothing, too
    add x1, sp, #32
    bl SYM(file_map)
    cmn x0, #E_ACCES
    b.eq 7f
    cbnz x0, 8f
    ldp x0, x1, [x19, #PJ_DB]
    bl pj_wal_of
    bl pj_size
    ldp x10, x9, [sp, #32]
    cbnz x9, 01f                    // all of it can still be in the WAL. But a file that is no database stays none
    cmp x0, #0
    b.gt 0f
    b 7f
01: mov x0, x10
    cmp x9, #PJ_MAGIC
    b.lo 7f
    ADDR x1, pj_magic
    mov x2, #PJ_MAGIC
    bl SYM(k_equal)
    cbz x0, 7f
0:  str xzr, [sp, #32]
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    ldr x0, [x19, #PJ_DB]
    mov x1, x20
    mov x2, #0
    bl SYM(db_open_image)
    cbnz x0, 8f
    mov x0, x20
    ADDR x1, pj_labels
    mov x2, #pj_labels_len
    ADDR x3, pj_label_row
    add x4, sp, #32
    bl SYM(db_rows)
    cbnz x0, 8f
    ldr x9, [sp, #32]
    cbz x9, 7f
    mov x0, x20
    ADDR x1, pj_issues
    mov x2, #pj_issues_len
    ADDR x3, pj_issue_row
    add x4, sp, #32
    bl SYM(db_rows)
    cbnz x0, 8f
    add x9, sp, #32                 // only what is done stays
1:  ldr x10, [x9]
    cbz x10, 6f
    ldr x11, [x10, #PV_IS_DONE]
    cbnz x11, 2f
    ldr x11, [x10, #PV_NEXT]
    str x11, [x9]
    b 1b
2:  add x9, x10, #PV_NEXT
    b 1b
6:  ldr x9, [sp, #32]
    str x9, [x19, #PJ_CAPS]
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// pj_said(PROJECT *): behind a run into it: if that gave br's error, the database is asked as it is. 0 or NOT_MINE
.p2align 2
pj_said:
    ldr x9, [x0, #PJ_PART]
    ldr x10, [x9, #PT_STATUS]
    cbz x10, 7f
    cmn x10, #1
    b.ne 1f
    ldr x10, [x9, #PT_FAULT]
    cbnz x10, 1f
    mov x0, #NOT_MINE
    ret
7:  mov x0, #0
    ret
1:  stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    mov x0, x9
    bl SYM(part_fresh)              // what that run still holds would be in the way
    ldr x0, [sp, #16]
    ldp x29, x30, [sp], #32
    b pj_plain

// int64_t projects_look(PART *part): parts.S asks it: looks into each project of this part. Then the command can run for it, and it has to begin afresh. 0 or
// NOT_MINE
//   x19 part  x20 PROJECT *  x21 how many are left  x22 a part of its own  x23 what this program knew before
FN(projects_look)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    bl SYM(run_state)
    mov x23, x0
    ldp x20, x21, [x19, #PT_PROJECTS]
1:  cbz x21, 7f
    ldr x9, [x20, #PJ_FLAGS]
    tst x9, #PJF_OUT
    b.ne 6f
    ldr x10, [x19, #PT_FLAGS]
    tst x10, #PTF_PLAIN
    b.ne 3f
    tst x9, #PJF_NOTHING
    b.ne 6f
    mov x0, #PT_SIZE
    bl SYM(arena_alloc)
    mov x22, x0
    str x22, [x20, #PJ_PART]
    str x20, [x22, #PT_PROJECT]
    ldr x9, [x20, #PJ_DIR]
    str x9, [x22, #PT_DIR]
    ldr x9, [x20, #PJ_FLAGS]
    tst x9, #PJF_CLIMBS
    mov x9, #PTF_NO_SYNC
    csel x9, x9, xzr, ne
    str x9, [x22, #PT_FLAGS]
    mov x0, x22
    bl SYM(part_fresh)
    mov x0, x22
    ADDR x1, pj_look
    bl SYM(part_go)
    mov x0, x20
    bl pj_said
    cbnz x0, 8f
    ldr x9, [x20, #PJ_FLAGS]
    tst x9, #PJF_OWN
    b.eq 6f
    mov x9, #1                      // the command itself will write what is new in its own tracker. (`br` has done so by now. If it still has the lock then,
    str x9, [x22, #PT_DONE]         // it waits for itself until the time is up, and goes on without another import. That wait isn't copied)
    mov x0, x22
    bl SYM(part_fresh)
    b 6f
3:  mov x0, x20
    bl pj_plain
    cbnz x0, 8f
6:  add x20, x20, #PJ_SIZE
    sub x21, x21, #1
    b 1b
7:  mov x9, #PTA_KNOWN
    str x9, [x19, #PT_ASKS]
    mov x0, x23
    bl SYM(run_from)
    bl SYM(run_over)
    mov x0, #0
    b 9f
8:  mov x0, x23
    bl SYM(run_from)
    mov x0, #NOT_MINE
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(projects_look)

// pj_within(list, other list) -> 1 if all of the first one is in the other one
//   x19, x20
.p2align 2
pj_within:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
1:  cbz x19, 7f
    mov x0, x20
    ldp x1, x2, [x19, #PV_NAME]
    bl pj_provides_it
    cbz x0, 9f
    ldr x19, [x19, #PV_NEXT]
    b 1b
7:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// int64_t projects_settle(PART *part): parts.S asks it, behind the part's own settling: what the looks imported is written, and their locks have been there.
// 0; 1 if a project says something else by now, and the command has to run again; or NOT_MINE
//   x19 PROJECT *  x20 how many are left  x21 what it provided  x22 1 if that is something else now
FN(projects_settle)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x22, #0
    ldr x9, [x0, #PT_ASKS]
    cmp x9, #PTA_KNOWN
    b.ne 7f
    ldp x19, x20, [x0, #PT_PROJECTS]
1:  cbz x20, 7f
    ldr x0, [x19, #PJ_PART]
    cbz x0, 6f
    ldr x9, [x0, #PT_DONE]
    cbnz x9, 6f
    ldr x21, [x19, #PJ_CAPS]
    ADDR x1, pj_look
    bl SYM(part_settle)
    tbnz x0, #63, 8f
    mov x0, x19
    bl pj_said
    cbnz x0, 8f
    mov x0, x21
    ldr x1, [x19, #PJ_CAPS]
    bl pj_within
    cbz x0, 2f
    ldr x0, [x19, #PJ_CAPS]
    mov x1, x21
    bl pj_within
    cbnz x0, 6f
2:  mov x22, #1
6:  add x19, x19, #PJ_SIZE
    sub x20, x20, #1
    b 1b
7:  mov x0, x22
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(projects_settle)

NOTE_STACK
