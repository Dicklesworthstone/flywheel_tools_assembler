// cmd_graph.S (arm64): `br graph ISSUE` and `br graph --all` (cli/commands/graph.rs): who waits for an issue, directly or through others, or with
// --dependencies for whom it waits; and all open issues in the groups that hang together.
// An issue is a number here: its place in the set, and behind the set come the ids that are only named in dependencies.
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "panel.h"
#include "asked.h"

#define GR_LINE 0
#define GR_SETUP L_SIZE
#define GR_SET (GR_SETUP + SU_SIZE)
#define GR_COUNT (GR_SET + SET_SIZE)       // u64: how many nodes
#define GR_OTHERS (GR_COUNT + 8)           // STR[]: the ids that no issue has
#define GR_ARCS (GR_OTHERS + 8)            // AR[]: the edges
#define GR_NARCS (GR_ARCS + 8)
#define GR_TURNED (GR_NARCS + 8)           // u64: 0 if the second of an edge waits for the first, 1 if the first waits for the second
#define GR_MODE (GR_TURNED + 8)            // u64: SORT_*, for gr_order
#define GR_TEMP (GR_MODE + 8)              // u32[]: room for gr_sort
#define GR_DEPTH (GR_TEMP + 8)             // u32[]: how far each node is from a root, by the longest way
#define GR_ROOTS (GR_DEPTH + 8)            // u8[]: 1 for a root
#define GR_LIST (GR_ROOTS + 8)             // u32[]: the nodes in the order in which they are shown
#define GR_NLIST (GR_LIST + 8)
#define GR_GROUPS (GR_NLIST + 8)           // GP[], with --all
#define GR_NGROUPS (GR_GROUPS + 8)
#define GR_FOR (GR_NGROUPS + 8)            // ROWS: for whom a node waits
#define GR_TEXT (GR_FOR + 16)              // TXT *: where gr_say puts what it says, 0 for the answer itself
#define GR_ID (GR_TEXT + 8)                // STR, STR, STR, u64: the node that gr_node read
#define GR_TITLE (GR_ID + 16)
#define GR_STATE (GR_TITLE + 16)
#define GR_PRIORITY (GR_STATE + 16)
#define GR_FLAGS (GR_PRIORITY + 8)         // u64: GF_*
#define GR_RICH (GR_FLAGS + 8)             // u64: what rich_mode says
#define GR_LINKS (GR_RICH + 8)             // DEP[], for gr_order
#define GR_NO_DB (GR_LINKS + 8)            // u64: 1 without a database
#define GR_SIZE (GR_NO_DB + 8)
#define GF_ALL 1
#define GF_COMPACT 2
#define GF_DOT 4

// AR, an edge: two u32. The first is the nearer one to where a walk begins
#define AR_NEAR 0
#define AR_FAR 4
#define AR_SIZE 8

// ROWS: the edges by one of their ends. u32 *at: those of node k are at[k] up to at[k + 1]; u32 *: their other ends
#define RO_AT 0
#define RO_ENDS 8

// GP: a group of issues that hang together
#define GP_NODES 0         // u32: its first place in GR_LIST
#define GP_NNODES 4        // u32
#define GP_ARCS 8          // u32: its first edge
#define GP_NARCS 12        // u32
#define GP_SIZE 16

#define SORT_SHOWN 0       // by priority, and then by id
#define SORT_ID 1
#define SORT_LINK 2        // links of the issue whose links are GR_LINKS: by the id that they name, and then by their kind

.macro SAY label                           // into the answer
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm
.macro TELL label                          // into the answer, or the text
    ADDR x0, \label
    mov x1, #\label\()_len
    bl gr_say
.endm
.macro STYLE style:vararg                  // of the text, from here on
    mov x0, #\style
    bl gr_style
.endm

RODATA
TEXT_LIT gr_open, "open"
TEXT_LIT gr_in_progress, "in_progress"
TEXT_LIT gr_blocked, "blocked"
TEXT_LIT gr_deferred, "deferred"
TEXT_LIT gr_closed, "closed"
TEXT_LIT gr_tombstone, "tombstone"
TEXT_LIT gr_missing, "[missing issue: "
gr_field: .asciz "issue"
TEXT_LIT gr_no_word, "Issue ID required unless --all is specified"

TEXT_LIT gr_dependents, "dependents"
TEXT_LIT gr_dependencies, "dependencies"
TEXT_LIT gr_head_dependents, "Dependents of "
TEXT_LIT gr_head_dependencies, "Dependencies of "
TEXT_LIT gr_by_depth, " by depth ("
TEXT_LIT gr_total, " total):\n\n"
TEXT_LIT gr_no, "No "
TEXT_LIT gr_for, " for "
TEXT_LIT gr_found, " found"
TEXT_LIT gr_none_active, "No active issues found\n"
TEXT_LIT gr_none_open, "No open/in_progress/blocked issues found"
TEXT_LIT gr_line, "\n"
TEXT_LIT gr_two_lines, "\n\n"
TEXT_LIT gr_indent, "  "
TEXT_LIT gr_space, " "
TEXT_LIT gr_colon, ": "
TEXT_LIT gr_comma, ", "
TEXT_LIT gr_semicolon, "; "
TEXT_LIT gr_from, " <- "
TEXT_LIT gr_arrow, "\342\206\220 "                         // ←
TEXT_LIT gr_ball, "\342\227\217 "                          // ●
TEXT_LIT gr_p, "[P"
TEXT_LIT gr_p_end, "]"
TEXT_LIT gr_state, "["
TEXT_LIT gr_root, " (root)"
TEXT_LIT gr_waits, " depends on: "
TEXT_LIT gr_none, "none"

TEXT_LIT gr_graph, "Dependency graph: "
TEXT_LIT gr_issues_in, " issues in "
TEXT_LIT gr_components, " component(s)\n\n"
TEXT_LIT gr_component, "Component "
TEXT_LIT gr_open_paren, " ("
TEXT_LIT gr_issues_roots, " issues, roots: "
TEXT_LIT gr_depth_end, ", by depth):\n"

TEXT_LIT gr_title, "Dependency Graph"
TEXT_LIT gr_root_is, "Root: "
TEXT_LIT gr_layered, "Layered view; shared "
TEXT_LIT gr_layered_end, " list all blockers in this graph.\n\n"
TEXT_LIT gr_layered_all, "Layered view; shared dependents list all blockers within each component.\n"
TEXT_LIT gr_issue, " issue"
TEXT_LIT gr_issues, " issues"
TEXT_LIT gr_in, " in "
TEXT_LIT gr_one_group, " component\n"
TEXT_LIT gr_more_groups, " components\n"
TEXT_LIT gr_roots_are, ", roots: "
TEXT_LIT gr_roots_end, ")\n"

TEXT_LIT gr_js_root, "{\"root\":"
TEXT_LIT gr_js_nodes, ",\"nodes\":["
TEXT_LIT gr_js_edges, "],\"edges\":["
TEXT_LIT gr_js_count, "],\"count\":"
TEXT_LIT gr_js_id, "{\"id\":"
TEXT_LIT gr_js_title, ",\"title\":"
TEXT_LIT gr_js_status, ",\"status\":"
TEXT_LIT gr_js_priority, ",\"priority\":"
TEXT_LIT gr_js_depth, ",\"depth\":"
TEXT_LIT gr_js_close, "}"
TEXT_LIT gr_js_end, "}\n"
TEXT_LIT gr_js_comma, ","
TEXT_LIT gr_js_pair, "["
TEXT_LIT gr_js_pair_end, "]"
TEXT_LIT gr_js_components, "{\"components\":["
TEXT_LIT gr_js_component, "{\"nodes\":["
TEXT_LIT gr_js_roots, "],\"roots\":["
TEXT_LIT gr_js_component_end, "]}"
TEXT_LIT gr_js_nodes_total, "],\"total_nodes\":"
TEXT_LIT gr_js_components_total, ",\"total_components\":"

TEXT_LIT gr_dot_head, "digraph dependencies {\n    node [shape=box, style=\"rounded,filled\", fontname=\"sans-serif\"];\n"
TEXT_LIT gr_dot_end, "}\n"
TEXT_LIT gr_dot_indent, "    "
TEXT_LIT gr_dot_group, "    subgraph cluster_"
TEXT_LIT gr_dot_label, " {\n        label=\"Component "
TEXT_LIT gr_dot_label_end, "\";\n"
TEXT_LIT gr_dot_group_end, "    }\n"
TEXT_LIT gr_dot_quote, "\""
TEXT_LIT gr_dot_node, "\" [label=\""
TEXT_LIT gr_dot_title, "\\n"
TEXT_LIT gr_dot_p, " [P"
TEXT_LIT gr_dot_fill, "]\", fillcolor=\""
TEXT_LIT gr_dot_node_end, "\"];\n"
TEXT_LIT gr_dot_root_end, "\", penwidth=2];\n"
TEXT_LIT gr_dot_to, "\" -> \""
gr_dot_quoted: .ascii "\\\\", "\\\""
TEXT_LIT gr_lightblue, "lightblue"
TEXT_LIT gr_khaki, "khaki"
TEXT_LIT gr_lightcoral, "lightcoral"
TEXT_LIT gr_lightcyan, "lightcyan"
TEXT_LIT gr_lightgrey, "lightgrey"
TEXT_LIT gr_grey, "grey"
TEXT_LIT gr_white, "white"

RELRO
.p2align 3
gr_states:                 // a status, and its color in a picture
    .quad gr_open, gr_open_len, gr_lightblue, gr_lightblue_len
    .quad gr_in_progress, gr_in_progress_len, gr_khaki, gr_khaki_len
    .quad gr_blocked, gr_blocked_len, gr_lightcoral, gr_lightcoral_len
    .quad gr_deferred, gr_deferred_len, gr_lightcyan, gr_lightcyan_len
    .quad gr_closed, gr_closed_len, gr_lightgrey, gr_lightgrey_len
    .quad gr_tombstone, gr_tombstone_len, gr_grey, gr_grey_len
    .quad 0, 0, gr_white, gr_white_len
#define STATES_AT_A_TERMINAL 5             // the first ones have a style of their own there

TEXT

// In all of this x19 is the GR.

// gr_id(node) -> STR *: its id (leaf)
.p2align 2
gr_id:
    ldr x9, [x19, #(GR_SET + S_COUNT)]
    cmp x0, x9
    b.hs 1f
    ldr x9, [x19, #(GR_SET + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    madd x0, x0, x10, x9            // I_ID is its first field
    ret
1:  sub x0, x0, x9
    ldr x9, [x19, #GR_OTHERS]
    add x0, x9, x0, lsl #4
    ret

// gr_priority(node) -> it (leaf)
.p2align 2
gr_priority:
    ldr x9, [x19, #(GR_SET + S_COUNT)]
    cmp x0, x9
    b.hs 1f
    ldr x9, [x19, #(GR_SET + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    madd x9, x0, x10, x9
    ldr w0, [x9, #I_PRIORITY]
    ret
1:  mov x0, #2
    ret

// gr_order(a, b) -> below 0, 0, above 0, by GR_MODE
//   x20, x21 a and b
.p2align 2
gr_order:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    mov x20, x0
    mov x21, x1
    ldr x9, [x19, #GR_MODE]
    cmp x9, #SORT_ID
    b.eq 2f
    b.lo 1f
    ldr x9, [x19, #GR_LINKS]
    mov x10, #DEP_SIZE
    madd x20, x20, x10, x9
    madd x21, x21, x10, x9
    add x0, x20, #D_TARGET
    add x1, x21, #D_TARGET
    bl SYM(k_compare)
    cbnz x0, 9f
    add x0, x20, #D_TYPE
    add x1, x21, #D_TYPE
    bl SYM(k_compare)
    b 9f
1:  bl gr_priority
    str x0, [sp, #32]
    mov x0, x21
    bl gr_priority
    ldr x9, [sp, #32]
    sub x0, x9, x0
    cbnz x0, 9f
2:  mov x0, x21
    bl gr_id
    mov x21, x0
    mov x0, x20
    bl gr_id
    mov x1, x21
    bl SYM(k_compare)
9:  ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// gr_sort(u32 *p, n, SORT_*): puts them in order, there. Merges ever longer runs
//   x20 where they are  x21 how many  x22 the other place  x23 how long a run is  x24, x25 the next of the first run, and its end
//   x26, x27 those of the second  x28 how many are in the other place
.p2align 2
gr_sort:
    cmp x1, #2
    b.hs 1f
    ret
1:  stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    stp x22, x23, [sp, #32]
    stp x24, x25, [sp, #48]
    stp x26, x27, [sp, #64]
    stp x28, x0, [sp, #80]
    str x2, [x19, #GR_MODE]
    mov x20, x0
    mov x21, x1
    ldr x22, [x19, #GR_TEMP]
    mov x23, #1
2:  mov x28, #0
3:  cmp x28, x21
    b.hs 8f
    mov x24, x28
    add x25, x24, x23
    cmp x25, x21
    csel x25, x25, x21, lo
    mov x26, x25
    add x27, x26, x23
    cmp x27, x21
    csel x27, x27, x21, lo
4:  cmp x24, x25
    b.hs 5f
    cmp x26, x27
    b.hs 6f
    ldr w0, [x20, x26, lsl #2]
    ldr w1, [x20, x24, lsl #2]
    bl gr_order
    tbz x0, #63, 6f                 // the second one only if it is before the first
5:  cmp x26, x27
    b.hs 3b
    ldr w9, [x20, x26, lsl #2]
    add x26, x26, #1
    b 7f
6:  ldr w9, [x20, x24, lsl #2]
    add x24, x24, #1
7:  str w9, [x22, x28, lsl #2]
    add x28, x28, #1
    b 4b
8:  mov x9, x20
    mov x20, x22
    mov x22, x9
    lsl x23, x23, #1
    cmp x23, x21
    b.lo 2b
    ldr x9, [sp, #88]
    cmp x9, x20
    b.eq 9f
    mov x10, #0
81: ldr w11, [x20, x10, lsl #2]
    str w11, [x9, x10, lsl #2]
    add x10, x10, #1
    cmp x10, x21
    b.lo 81b
9:  ldr x28, [sp, #80]
    ldp x26, x27, [sp, #64]
    ldp x24, x25, [sp, #48]
    ldp x22, x23, [sp, #32]
    ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// gr_rows(end, ROWS *out): the edges by this end of theirs (AR_NEAR or AR_FAR), in their order
//   x20 the end  x21 out
.p2align 2
gr_rows:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    mov x20, x0
    mov x21, x1
    ldr x0, [x19, #GR_COUNT]
    lsl x0, x0, #2
    add x0, x0, #8
    bl SYM(arena_alloc)
    str x0, [x21, #RO_AT]
    ldr x0, [x19, #GR_NARCS]
    lsl x0, x0, #2
    add x0, x0, #8
    bl SYM(arena_alloc)
    str x0, [x21, #RO_ENDS]
    ldr x9, [x21, #RO_AT]           // how many there are of k goes to at[k + 2]
    ldr x10, [x19, #GR_ARCS]
    ldr x11, [x19, #GR_NARCS]
    add x10, x10, x20
1:  cbz x11, 2f
    ldr w12, [x10], #AR_SIZE
    add x12, x9, x12, lsl #2
    ldr w13, [x12, #8]
    add w13, w13, #1
    str w13, [x12, #8]
    sub x11, x11, #1
    b 1b
2:  ldr x11, [x19, #GR_COUNT]       // and where they begin to at[k + 1]
    add x10, x9, #4
    mov w13, #0
3:  cbz x11, 4f
    ldr w12, [x10, #4]!
    add w13, w13, w12
    str w13, [x10]
    sub x11, x11, #1
    b 3b
4:  ldr x10, [x19, #GR_ARCS]        // each one that comes to its place moves that on: in the end at[k + 1] is where they end
    ldr x11, [x19, #GR_NARCS]
    mov x14, #(AR_NEAR + AR_FAR)
    sub x14, x14, x20               // the other end
5:  cbz x11, 6f
    ldr w12, [x10, x20]
    ldr w13, [x10, x14]
    add x12, x9, x12, lsl #2
    ldr w15, [x12, #4]
    str w13, [x0, x15, lsl #2]
    add w15, w15, #1
    str w15, [x12, #4]
    add x10, x10, #AR_SIZE
    sub x11, x11, #1
    b 5b
6:  ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// gr_row(node, ROWS *, SORT_*) -> u32 *: its other ends in order, and one that is there twice still is. x1: behind the last
//   x20 the first
.p2align 2
gr_row:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x20, [sp, #16]
    ldr x9, [x1, #RO_AT]
    ldr x10, [x1, #RO_ENDS]
    add x9, x9, x0, lsl #2
    ldr w11, [x9]
    ldr w12, [x9, #4]
    add x20, x10, x11, lsl #2
    sub x1, x12, x11
    add x9, x10, x12, lsl #2
    str x9, [sp, #24]
    mov x0, x20
    bl gr_sort
    mov x0, x20
    ldr x1, [sp, #24]
    ldr x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// gr_depths(): GR_DEPTH, from the edges and GR_ROOTS. Nodes in a circle count as one (Tarjan's way finds them), and a depth is the longest way from a root
// to it, over nodes that a root leads to
//   x20 at  x21 ends  x22 when a node was seen first, from 1  x23 the first that it leads back to  x24 its circle, from 1; 0 while it is on x25
//   x25 the nodes whose circle isn't known yet  x26 those that are being looked at  x27 the next edge of each  x28 all nodes, circle by circle
.p2align 2
gr_depths:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    stp x22, x23, [sp, #32]
    stp x24, x25, [sp, #48]
    stp x26, x27, [sp, #64]
    str x28, [sp, #80]
    // [sp, #96] ROWS  [sp, #112] what a circle's depth is, u32[]  [sp, #120] is a root before it, u32[]
    mov x0, #AR_NEAR
    add x1, sp, #96
    bl gr_rows
    ldr x20, [x19, #GR_COUNT]
    add x20, x20, #2
    lsl x20, x20, #2
    mov x9, #10
    mul x0, x20, x9
    bl SYM(arena_alloc)
    mov x22, x0
    add x23, x22, x20
    add x24, x23, x20
    add x25, x24, x20
    add x26, x25, x20
    add x27, x26, x20
    add x28, x27, x20
    add x9, x28, x20
    str x9, [sp, #112]
    add x9, x9, x20
    str x9, [sp, #120]
    add x9, x9, x20
    str x9, [x19, #GR_DEPTH]
    ldp x20, x21, [sp, #96]
    mov x9, #0                      // how many were seen
    mov x10, #0                     // how many there are in x25, x26, x28
    mov x11, #0
    mov x12, #0
    mov x13, #0                     // the circles so far
    mov x14, #0                     // where the next look begins
1:  ldr x0, [x19, #GR_COUNT]
    cmp x14, x0
    b.hs 7f
    mov x15, x14
    add x14, x14, #1
    ldr w0, [x22, x15, lsl #2]
    cbnz w0, 1b
2:  add x9, x9, #1                  // node x15 is new
    str w9, [x22, x15, lsl #2]
    str w9, [x23, x15, lsl #2]
    str w15, [x25, x10, lsl #2]
    add x10, x10, #1
    str w15, [x26, x11, lsl #2]
    add x11, x11, #1
    ldr w0, [x20, x15, lsl #2]
    str w0, [x27, x15, lsl #2]
3:  sub x0, x11, #1                 // the node that was begun last
    ldr w15, [x26, x0, lsl #2]
    add x1, x20, x15, lsl #2
    ldr w1, [x1, #4]
    ldr w0, [x27, x15, lsl #2]
    cmp w0, w1
    b.hs 4f
    ldr w2, [x21, x0, lsl #2]       // its next edge goes there
    add w0, w0, #1
    str w0, [x27, x15, lsl #2]
    ldr w3, [x22, x2, lsl #2]
    cbz w3, 35f
    ldr w0, [x24, x2, lsl #2]
    cbnz w0, 3b
    ldr w0, [x23, x15, lsl #2]
    cmp w3, w0
    csel w0, w3, w0, lo
    str w0, [x23, x15, lsl #2]
    b 3b
35: mov x15, x2
    b 2b
4:  sub x11, x11, #1                // it has no more
    ldr w0, [x23, x15, lsl #2]
    ldr w1, [x22, x15, lsl #2]
    cmp w0, w1
    b.ne 6f
    add x13, x13, #1                // it leads back to none before it: what is above it is its circle
5:  sub x10, x10, #1
    ldr w2, [x25, x10, lsl #2]
    str w13, [x24, x2, lsl #2]
    str w2, [x28, x12, lsl #2]
    add x12, x12, #1
    cmp w2, w15
    b.ne 5b
6:  cbz x11, 1b
    sub x1, x11, #1
    ldr w2, [x26, x1, lsl #2]
    ldr w3, [x23, x2, lsl #2]
    cmp w0, w3
    csel w3, w0, w3, lo
    str w3, [x23, x2, lsl #2]
    b 3b

7:  ldp x9, x10, [sp, #112]
    ldr x11, [x19, #GR_ROOTS]
    mov x14, #0
71: cmp x14, x12
    b.hs 8f
    ldrb w0, [x11, x14]
    cbz w0, 72f
    ldr w1, [x24, x14, lsl #2]
    mov w0, #1
    str w0, [x10, x1, lsl #2]
72: add x14, x14, #1
    b 71b
8:  cbz x14, 9f                     // a circle was found behind all that it leads to: so backwards each comes behind all that lead to it
    sub x14, x14, #1
    ldr w15, [x28, x14, lsl #2]
    ldr w13, [x24, x15, lsl #2]
    ldr w0, [x10, x13, lsl #2]
    cbz w0, 8b
    ldr w1, [x9, x13, lsl #2]
    add w1, w1, #1                  // the depth of those that it leads to
    add x2, x20, x15, lsl #2
    ldr w0, [x2]
    ldr w2, [x2, #4]
81: cmp w0, w2
    b.hs 8b
    ldr w3, [x21, x0, lsl #2]
    add w0, w0, #1
    ldr w3, [x24, x3, lsl #2]
    cmp w3, w13
    b.eq 81b
    mov w4, #1
    str w4, [x10, x3, lsl #2]
    ldr w4, [x9, x3, lsl #2]
    cmp w4, w1
    csel w4, w1, w4, lo
    str w4, [x9, x3, lsl #2]
    b 81b
9:  ldr x11, [x19, #GR_DEPTH]
91: cmp x14, x12
    b.hs 92f
    ldr w0, [x24, x14, lsl #2]
    ldr w0, [x9, x0, lsl #2]
    str w0, [x11, x14, lsl #2]
    add x14, x14, #1
    b 91b
92: ldr x28, [sp, #80]
    ldp x26, x27, [sp, #64]
    ldp x24, x25, [sp, #48]
    ldp x22, x23, [sp, #32]
    ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// gr_room(): GR_COUNT is known, and GR_NARCS at least as large as it will be: room for the edges, the roots, the list and gr_sort
//   x20 u32s for each node or edge, whichever are more
.p2align 2
gr_room:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x20, [sp, #16]
    ldr x20, [x19, #GR_NARCS]
    lsl x0, x20, #3
    add x0, x0, #8
    bl SYM(arena_alloc)
    str x0, [x19, #GR_ARCS]
    ldr x9, [x19, #GR_COUNT]
    cmp x20, x9
    csel x20, x9, x20, lo
    lsl x20, x20, #2
    add x0, x20, #8
    bl SYM(arena_alloc)
    str x0, [x19, #GR_TEMP]
    add x0, x20, #8
    bl SYM(arena_alloc)
    str x0, [x19, #GR_LIST]
    ldr x0, [x19, #GR_COUNT]
    add x0, x0, #8
    bl SYM(arena_alloc)
    str x0, [x19, #GR_ROOTS]
    ldr x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// gr_links() -> how many dependencies all issues have together (leaf)
.p2align 2
gr_links:
    mov x0, #0
    ldr x9, [x19, #(GR_SET + S_LOST)]
    cbz x9, 0f
    ldr x0, [x9, #LO_NDEPS]
0:  ldr x9, [x19, #(GR_SET + S_ISSUES)]
    ldr x10, [x19, #(GR_SET + S_COUNT)]
1:  cbz x10, 2f
    ldr w11, [x9, #I_NDEPS]
    add x0, x0, x11
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 1b
2:  ret

// gr_outside(x0 = STR *): the node of an id that no issue has, a new one at x26 if there is none yet. It is gr_around's own: x25 ids -> nodes,
// x26 the nodes so far, and it changes x27. x1 is where the length of x25 is: 2^k - 1
gr_outside:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    // [sp, #32] a node
    mov x20, x0
    mov x21, x1
    ldp x0, x1, [x20]
    bl SYM(k_hash)
    mov w27, w0
5:  and x27, x27, x21
    ldr w0, [x25, x27, lsl #2]
    cbz w0, 6f
    str x0, [sp, #32]
    bl gr_id
    mov x1, x20
    bl SYM(k_compare)
    cmp x0, #0
    ldr x0, [sp, #32]
    b.eq 7f
    add x27, x27, #1
    b 5b
6:  mov x0, x26
    str w0, [x25, x27, lsl #2]
    add x26, x26, #1
    bl gr_id
    ldp x9, x10, [x20]
    stp x9, x10, [x0]
    sub x0, x26, #1
7:  ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// gr_around(root): the edges on the ways from the root, and the nodes on them in the order in which a walk into the depth comes to them; and their depths
//   x20 the issue  x21 how many are left  x22 its next dependency  x23 how many are left, or 2^k - 1  x24 the kind  x25 ids -> nodes: u32[2^k], 0 is empty
//   x26 the nodes so far  x27 the edges so far  x28 the next edge
.p2align 2
gr_around:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    stp x22, x23, [sp, #32]
    stp x24, x25, [sp, #48]
    stp x26, x27, [sp, #64]
    stp x28, x0, [sp, #80]
    // [sp, #96] ROWS  [sp, #112] 2^k - 1  [sp, #120] a node
    bl SYM(setup_no_db)
    str x0, [x19, #GR_NO_DB]
    bl gr_links
    mov x27, x0
    add x9, x0, x0
    mov x10, #16
1:  cmp x10, x9
    b.hs 2f
    lsl x10, x10, #1
    b 1b
2:  sub x9, x10, #1
    str x9, [sp, #112]
    lsl x0, x10, #2
    bl SYM(arena_alloc)
    mov x25, x0
    lsl x0, x27, #4
    add x0, x0, #16
    bl SYM(arena_alloc)
    str x0, [x19, #GR_OTHERS]
    ldr x26, [x19, #(GR_SET + S_COUNT)]
    add x9, x26, x27                // as many nodes as there can be
    str x9, [x19, #GR_COUNT]
    str x27, [x19, #GR_NARCS]
    bl gr_room
    ldr x28, [x19, #GR_ARCS]
    ldr x20, [x19, #(GR_SET + S_ISSUES)]
    ldr x21, [x19, #(GR_SET + S_COUNT)]
3:  cbz x21, 10f
    ldr x22, [x20, #I_DEPS]
    ldr w23, [x20, #I_NDEPS]
4:  cbz w23, 9f
    ldp x0, x1, [x22, #D_TYPE]
    bl SYM(link_kind)
    mov x24, x0
    cbz x24, 8f
    add x0, x19, #GR_SET
    ldp x1, x2, [x22, #D_TARGET]
    bl SYM(set_find)
    tbz x0, #63, 7f
    ldr x9, [x19, #GR_NO_DB]        // no issue has it. br's import leaves out such a link, and without a database it imports each time
    cbz x9, 45f
    ldp x0, x1, [x22, #D_TARGET]
    bl SYM(id_is_external)
    cbz x0, 8f
45: add x0, x22, #D_TARGET
    ldr x1, [sp, #112]
    bl gr_outside
7:  ldr x9, [x19, #(GR_SET + S_COUNT)]      // this issue x9 waits for x0; of a parent the other way round: it waits for its children
    sub x9, x9, x21
71: cmp x24, #2
    csel x10, x0, x9, eq
    csel x11, x9, x0, eq
    ldr x9, [x19, #GR_TURNED]
    cmp x9, #0
    csel x12, x11, x10, eq          // the one nearer to the root
    csel x13, x10, x11, eq
    stp w12, w13, [x28], #AR_SIZE
    cbz x20, 93f
8:  add x22, x22, #DEP_SIZE
    sub w23, w23, #1
    b 4b
9:  add x20, x20, #ISSUE_SIZE
    sub x21, x21, #1
    b 3b

10: ldr x9, [x19, #(GR_SET + S_LOST)]       // links whose own issue is gone: x20 is 0, x21 how many are left
    cbz x9, 95f
    ldp x22, x21, [x9, #LO_DEPS]
    mov x20, #0
91: cbz x21, 95f
    ldp x0, x1, [x22, #D_TYPE]
    bl SYM(link_kind)
    mov x24, x0
    cbz x24, 93f
    add x0, x22, #D_ISSUE_ID
    ldr x1, [sp, #112]
    bl gr_outside
    str x0, [sp, #120]
    add x0, x19, #GR_SET
    ldp x1, x2, [x22, #D_TARGET]
    bl SYM(set_find)
    tbz x0, #63, 92f
    add x0, x22, #D_TARGET
    ldr x1, [sp, #112]
    bl gr_outside
92: ldr x9, [sp, #120]
    b 71b
93: add x22, x22, #DEP_SIZE
    sub x21, x21, #1
    b 91b

95: str x26, [x19, #GR_COUNT]
    ldr x9, [x19, #GR_ARCS]
    sub x27, x28, x9
    lsr x27, x27, #3
    str x27, [x19, #GR_NARCS]
    mov x0, #AR_NEAR
    add x1, sp, #96
    bl gr_rows
    lsl x0, x27, #3                 // those of the walk are other ones, in its order
    add x0, x0, #8
    bl SYM(arena_alloc)
    str x0, [x19, #GR_ARCS]
    mov x28, x0
    mov x0, x26
    bl SYM(arena_alloc)
    mov x25, x0                     // u8[]: 1 for a node that waits for its turn or had it
    lsl x0, x26, #2
    bl SYM(arena_alloc)
    mov x24, x0                     // u32[]: those that wait for their turn
    ldr x9, [sp, #88]
    str w9, [x24]
    mov w10, #1
    strb w10, [x25, x9]
    ldr x11, [x19, #GR_ROOTS]
    strb w10, [x11, x9]
    mov x23, #1                     // how many of them
    mov x26, #0                     // how many had it
11: cbz x23, 15f
    sub x23, x23, #1
    ldr w20, [x24, x23, lsl #2]
    ldr x9, [x19, #GR_LIST]
    str w20, [x9, x26, lsl #2]
    add x26, x26, #1
    mov x0, x20
    add x1, sp, #96
    mov x2, #SORT_SHOWN
    bl gr_row
    mov x9, #-1                     // the last one first
12: cmp x1, x0
    b.eq 11b
    ldr w10, [x1, #-4]!
    cmp x10, x9
    b.eq 12b
    mov x9, x10
    stp w20, w10, [x28], #AR_SIZE
    ldrb w11, [x25, x10]
    cbnz w11, 12b
    mov w11, #1
    strb w11, [x25, x10]
    str w10, [x24, x23, lsl #2]
    add x23, x23, #1
    b 12b
15: str x26, [x19, #GR_NLIST]
    ldr x9, [x19, #GR_ARCS]
    sub x9, x28, x9
    lsr x9, x9, #3
    str x9, [x19, #GR_NARCS]
    bl gr_depths
    ldr x28, [sp, #80]
    ldp x26, x27, [sp, #64]
    ldp x24, x25, [sp, #48]
    ldp x22, x23, [sp, #32]
    ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// gr_active(ISSUE *) -> 1 if --all shows it (leaf but for k_equal)
//   x20 the issue
.p2align 2
gr_active:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x20, [sp, #16]
    mov x20, x0
    ldr w9, [x20, #I_BITS]
    tst w9, #IB_TEMPLATE
    b.ne 8f
    ldp x0, x2, [x20, #I_STATUS]
    ADDR x1, gr_closed
    mov x9, #gr_closed_len
    cmp x2, x9
    b.eq 1f
    ADDR x1, gr_tombstone
    mov x9, #gr_tombstone_len
    cmp x2, x9
    b.ne 7f
1:  bl SYM(k_equal)
    cbnz x0, 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// gr_first(x0 = u32 *up, w1 = a node) -> w0 the first of its group, and the way there gets shorter (leaf). It changes x9, x10
.p2align 2
gr_first:
1:  ldr w9, [x0, x1, lsl #2]
    cmp w9, w1
    b.eq 2f
    ldr w10, [x0, x9, lsl #2]
    str w10, [x0, x1, lsl #2]
    mov w1, w10
    b 1b
2:  mov w0, w1
    ret

// gr_all(): every issue that isn't done, their edges and depths, and the groups that hang together, the largest one first
//   x20 KEY[]: the active issues by priority, the newest first  x21 how many  x22 u8[]: 1 for an active one  x23 the issue, or the link  x24 how many
//   links it has, or what is left  x25 their order  x26 how many had their turn, and then how many edges  x27 the next edge, and then u32[]: the group of its first node  x28 the next key
.p2align 2
gr_all:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    stp x22, x23, [sp, #32]
    stp x24, x25, [sp, #48]
    stp x26, x27, [sp, #64]
    str x28, [sp, #80]
    // [sp, #96] u32[]: the first node of a node's group  [sp, #104] how many groups  [sp, #112] u32[]: how many nodes a group has, in their order
    ldr x24, [x19, #(GR_SET + S_COUNT)]
    str x24, [x19, #GR_COUNT]
    bl gr_links
    str x0, [x19, #GR_NARCS]
    bl gr_room
    add x0, x24, #1
    bl SYM(arena_alloc)
    mov x22, x0
    lsl x0, x24, #4
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x20, x0
    ldr x0, [x19, #GR_NARCS]
    lsl x0, x0, #2
    add x0, x0, #8
    bl SYM(arena_alloc)
    mov x25, x0
    mov x21, #0
    ldr x23, [x19, #(GR_SET + S_ISSUES)]
    mov x26, #0
1:  cmp x26, x24
    b.hs 3f
    mov x0, x23
    bl gr_active
    cbz x0, 2f
    mov w9, #1
    strb w9, [x22, x26]
    ISSUE_ORDER x9, x23, I_CREATED_SEC, I_CREATED_ORDER, x11
    ldr w10, [x23, #I_CREATED_NS]
    mov x11, #0x8000000000          // 2^39: no date is before it, or 2^40 behind it
    add x9, x9, x11
    mov x11, #0xffffffffff
    eor x9, x9, x11                 // the newest first
    mvn w10, w10
    ldr w12, [x23, #I_PRIORITY]
    orr x9, x9, x12, lsl #40
    add x11, x20, x21, lsl #4
    str x9, [x11, #K_HIGH]
    str w10, [x11, #K_LOW]
    str w26, [x11, #K_INDEX]
    add x21, x21, #1
2:  add x23, x23, #ISSUE_SIZE
    add x26, x26, #1
    b 1b
3:  mov x0, x20
    mov x1, x21
    ldr x2, [x19, #(GR_SET + S_ISSUES)]
    bl SYM(keys_sorted)
    mov x20, x0

    ldr x27, [x19, #GR_ARCS]        // the edges, issue by issue, in the order in which br's database has them
    mov x28, #0
4:  cmp x28, x21
    b.hs 10f
    add x9, x20, x28, lsl #4
    ldr w9, [x9, #K_INDEX]
    str x9, [sp, #120]
    ldr x10, [x19, #(GR_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x9, x9, x11, x10
    ldr w24, [x9, #I_NDEPS]
    cbz w24, 9f
    ldr x9, [x9, #I_DEPS]
    str x9, [x19, #GR_LINKS]
    mov x9, #0
5:  str w9, [x25, x9, lsl #2]
    add x9, x9, #1
    cmp x9, x24
    b.lo 5b
    mov x0, x25
    mov x1, x24
    mov x2, #SORT_LINK
    bl gr_sort
    mov x26, #0
6:  ldr w9, [x25, x26, lsl #2]
    add x26, x26, #1
    ldr x10, [x19, #GR_LINKS]
    mov x11, #DEP_SIZE
    madd x23, x9, x11, x10
    ldp x0, x1, [x23, #D_TYPE]
    bl SYM(link_kind)
    cbz x0, 8f
    str x0, [sp, #88]
    add x0, x19, #GR_SET
    ldp x1, x2, [x23, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 8f
    ldrb w9, [x22, x0]
    cbz w9, 8f
    ldr x10, [sp, #120]
    ldr x9, [sp, #88]
    cmp x9, #2                      // a parent waits for its child
    csel x12, x10, x0, eq
    csel x13, x0, x10, eq
    stp w12, w13, [x27], #AR_SIZE
8:  cmp x26, x24
    b.lo 6b
9:  add x28, x28, #1
    b 4b
10: ldr x9, [x19, #GR_ARCS]
    sub x9, x27, x9
    lsr x26, x9, #3
    str x26, [x19, #GR_NARCS]

    ldr x23, [x19, #GR_ROOTS]       // roots: those that wait for nobody
    mov x9, #0
    ldr x10, [x19, #GR_COUNT]
11: cmp x9, x10
    b.hs 12f
    ldrb w11, [x22, x9]
    strb w11, [x23, x9]
    add x9, x9, #1
    b 11b
12: ldr x9, [x19, #GR_ARCS]
    mov x10, x26
13: cbz x10, 14f
    ldr w11, [x9, #AR_FAR]
    strb wzr, [x23, x11]
    add x9, x9, #AR_SIZE
    sub x10, x10, #1
    b 13b
14: bl gr_depths

    ldr x0, [x19, #GR_COUNT]        // which ones hang together
    lsl x0, x0, #2
    add x0, x0, #8
    bl SYM(arena_alloc)
    str x0, [sp, #96]
    ldr x9, [x19, #GR_COUNT]
    mov x10, #0
15: cmp x10, x9
    b.hs 16f
    str w10, [x0, x10, lsl #2]
    add x10, x10, #1
    b 15b
16: ldr x23, [x19, #GR_ARCS]
    mov x24, x26
17: cbz x24, 18f
    ldr x0, [sp, #96]
    ldr w1, [x23, #AR_NEAR]
    bl gr_first
    mov w11, w0
    ldr x0, [sp, #96]
    ldr w1, [x23, #AR_FAR]
    bl gr_first
    ldr x9, [sp, #96]
    str w11, [x9, x0, lsl #2]
    add x23, x23, #AR_SIZE
    sub x24, x24, #1
    b 17b

18: ldr x0, [x19, #GR_COUNT]        // a number for each group, in the order in which the issues come to them
    lsl x0, x0, #2
    add x0, x0, #8
    bl SYM(arena_alloc)
    mov x27, x0                     // at its first node: the number, from 1
    add x0, x21, #2
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    str x0, [sp, #112]
    mov x23, #0
    mov x28, #0
19: cmp x28, x21
    b.hs 21f
    ldr x0, [sp, #96]
    add x9, x20, x28, lsl #4
    ldr w1, [x9, #K_INDEX]
    bl gr_first
    ldr w9, [x27, x0, lsl #2]
    cbnz w9, 20f
    add x23, x23, #1
    mov w9, w23
    str w9, [x27, x0, lsl #2]
20: ldr x10, [sp, #112]
    ldr w11, [x10, x9, lsl #2]
    add w11, w11, #1
    str w11, [x10, x9, lsl #2]
    add x28, x28, #1
    b 19b
21: str x23, [x19, #GR_NGROUPS]
    lsl x0, x23, #4                 // GP_SIZE
    add x0, x0, #16
    bl SYM(arena_alloc)
    str x0, [x19, #GR_GROUPS]
    add x0, x21, #2                 // u32[]: how many groups have so many nodes, and then where the first of them goes
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    ldr x9, [sp, #112]
    mov x10, #1
22: cmp x10, x23
    b.hi 23f
    ldr w11, [x9, x10, lsl #2]
    ldr w12, [x0, x11, lsl #2]
    add w12, w12, #1
    str w12, [x0, x11, lsl #2]
    add x10, x10, #1
    b 22b
23: mov x10, x21                    // the largest ones first
    mov w11, #0
24: ldr w12, [x0, x10, lsl #2]
    str w11, [x0, x10, lsl #2]
    add w11, w11, w12
    cbz x10, 25f
    sub x10, x10, #1
    b 24b
25: ldr x13, [x19, #GR_GROUPS]
    mov x10, #1
26: cmp x10, x23
    b.hi 27f
    ldr w11, [x9, x10, lsl #2]      // group x10 has w11 nodes, and is shown as number w12
    ldr w12, [x0, x11, lsl #2]
    add w14, w12, #1
    str w14, [x0, x11, lsl #2]
    str w12, [x9, x10, lsl #2]
    add x14, x13, x12, lsl #4
    str w11, [x14, #GP_NNODES]
    add x10, x10, #1
    b 26b

27: mov x28, #0                     // the nodes: by group, depth, priority and id
28: cmp x28, x21
    b.hs 29f
    ldr x0, [sp, #96]
    add x9, x20, x28, lsl #4
    ldr w1, [x9, #K_INDEX]
    mov w12, w1
    bl gr_first
    ldr w9, [x27, x0, lsl #2]
    ldr x10, [sp, #112]
    ldr w9, [x10, x9, lsl #2]
    ldr x10, [x19, #GR_DEPTH]
    ldr w10, [x10, x12, lsl #2]
    orr x9, x10, x9, lsl #32
    ldr x10, [x19, #(GR_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x10, x12, x11, x10
    ldr w10, [x10, #I_PRIORITY]
    add x11, x20, x28, lsl #4
    str x9, [x11, #K_HIGH]
    str w10, [x11, #K_LOW]
    add x28, x28, #1
    b 28b
29: mov x0, x20
    mov x1, x21
    ldr x2, [x19, #(GR_SET + S_ISSUES)]
    bl SYM(keys_sorted)
    ldr x9, [x19, #GR_LIST]
    str x21, [x19, #GR_NLIST]
    mov x10, #0
30: cmp x10, x21
    b.hs 31f
    add x11, x0, x10, lsl #4
    ldr w11, [x11, #K_INDEX]
    str w11, [x9, x10, lsl #2]
    add x10, x10, #1
    b 30b

31: ldr x23, [x19, #GR_ARCS]        // and the edges by group
    mov x24, x26
32: cbz x24, 33f
    ldr x0, [sp, #96]
    ldr w1, [x23, #AR_NEAR]
    bl gr_first
    ldr w9, [x27, x0, lsl #2]
    ldr x10, [sp, #112]
    ldr w9, [x10, x9, lsl #2]
    ldr x10, [x19, #GR_GROUPS]
    add x9, x10, x9, lsl #4
    ldr w10, [x9, #GP_NARCS]
    add w10, w10, #1
    str w10, [x9, #GP_NARCS]
    add x23, x23, #AR_SIZE
    sub x24, x24, #1
    b 32b
33: ldr x9, [x19, #GR_GROUPS]
    ldr x10, [x19, #GR_NGROUPS]
    mov w11, #0
    mov w12, #0
34: cbz x10, 35f
    str w11, [x9, #GP_NODES]
    str w12, [x9, #GP_ARCS]
    ldr w13, [x9, #GP_NNODES]
    add w11, w11, w13
    ldr w13, [x9, #GP_NARCS]
    str wzr, [x9, #GP_NARCS]        // counted again as they come
    add w12, w12, w13
    add x9, x9, #GP_SIZE
    sub x10, x10, #1
    b 34b
35: lsl x0, x26, #3
    add x0, x0, #8
    bl SYM(arena_alloc)
    mov x28, x0
    ldr x23, [x19, #GR_ARCS]
    mov x24, x26
36: cbz x24, 37f
    ldr x0, [sp, #96]
    ldr w1, [x23, #AR_NEAR]
    bl gr_first
    ldr w9, [x27, x0, lsl #2]
    ldr x10, [sp, #112]
    ldr w9, [x10, x9, lsl #2]
    ldr x10, [x19, #GR_GROUPS]
    add x9, x10, x9, lsl #4
    ldr w10, [x9, #GP_ARCS]
    ldr w11, [x9, #GP_NARCS]
    add w10, w10, w11
    add w11, w11, #1
    str w11, [x9, #GP_NARCS]
    ldr x11, [x23], #AR_SIZE
    str x11, [x28, x10, lsl #3]
    sub x24, x24, #1
    b 36b
37: str x28, [x19, #GR_ARCS]
    ldr x28, [sp, #80]
    ldp x26, x27, [sp, #64]
    ldp x24, x25, [sp, #48]
    ldp x22, x23, [sp, #32]
    ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// ---- What is said of it

// gr_say(p, n): into the answer, or into the text of a panel
.p2align 2
gr_say:
    ldr x9, [x19, #GR_TEXT]
    cbz x9, 1f
    mov x2, x1
    mov x1, x0
    mov x0, x9
    b SYM(txt_put)
1:  b SYM(out_bytes)

// gr_style(style): of what comes next in a panel. In lines there is none
.p2align 2
gr_style:
    ldr x9, [x19, #GR_TEXT]
    cbz x9, 1f
    mov x1, x0
    mov x0, x9
    b SYM(txt_open)
1:  ret

// gr_count(number)
.p2align 2
gr_count:
    ldr x9, [x19, #GR_TEXT]
    cbz x9, 1f
    mov x1, x0
    mov x0, x9
    b SYM(txt_number)
1:  b SYM(out_u64)

// gr_say_str(STR *)
.p2align 2
gr_say_str:
    ldp x0, x1, [x0]
    b gr_say

// gr_spaces(depth): two for each
.p2align 2
gr_spaces:
    lsl x0, x0, #1
    ldr x9, [x19, #GR_TEXT]
    cbz x9, 1f
    mov x1, x0
    mov x0, x9
    b SYM(txt_spaces)
1:  b SYM(out_spaces)

// gr_say_id(node): its id, for a terminal
//   x20 the STR
.p2align 2
gr_say_id:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    bl gr_id
    ldp x9, x10, [x0]
    stp x9, x10, [sp, #16]
    add x0, sp, #16
    bl SYM(text_clean)
    ldp x0, x1, [sp, #16]
    bl gr_say
    ldp x29, x30, [sp], #32
    ret

// gr_say_ids(u32 *, u32 *end): their ids with commas between them, each once: the same ones stand together
//   x20 the next  x21 the end
.p2align 2
gr_say_ids:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    mov x20, x0
    mov x21, x1
1:  cmp x20, x21
    b.hs 9f
    ldr w0, [x20], #4
    bl gr_say_id
2:  cmp x20, x21
    b.hs 9f
    ldr w9, [x20]
    ldr w10, [x20, #-4]
    cmp w9, w10
    b.ne 3f
    add x20, x20, #4
    b 2b
3:  TELL gr_comma
    b 1b
9:  ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// gr_say_waits(node): for whom it waits, if for anybody
.p2align 2
gr_say_waits:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x1, x19, #GR_FOR
    mov x2, #SORT_ID
    bl gr_row
    cmp x0, x1
    b.eq 9f
    stp x0, x1, [sp, #16]
    STYLE ST_DIM
    TELL gr_waits
    ldp x0, x1, [sp, #16]
    bl gr_say_ids
9:  ldp x29, x30, [sp], #32
    ret

// gr_node(node, for a terminal) -> 0, and what it is, in GR_ID and so on; or NOT_MINE
//   x20 the issue, or the id  x21 for a terminal
.p2align 2
gr_node:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    mov x21, x1
    mov x20, x0
    bl gr_priority
    str x0, [x19, #GR_PRIORITY]
    ldr x9, [x19, #(GR_SET + S_COUNT)]
    cmp x20, x9
    mov x0, x20
    b.hs 1f
    bl gr_id
    mov x20, x0
    ldp x9, x10, [x20, #I_ID]
    stp x9, x10, [x19, #GR_ID]
    ldp x9, x10, [x20, #I_STATUS]
    stp x9, x10, [x19, #GR_STATE]
    mov x0, x20
    mov x1, #I_TITLE
    add x2, x19, #GR_TITLE
    bl SYM(issue_text)
    cbz x0, 5f
    mov x0, #NOT_MINE
    b 9f
1:  bl gr_id                        // no issue has this id
    mov x20, x0
    ldp x9, x10, [x20]
    stp x9, x10, [x19, #GR_ID]
    ADDR x9, gr_tombstone
    mov x10, #gr_tombstone_len
    stp x9, x10, [x19, #GR_STATE]
    ldr x0, [x20, #8]
    add x0, x0, #(gr_missing_len + 1)
    bl SYM(arena_alloc)
    str x0, [x19, #GR_TITLE]
    ADDR x9, gr_missing
    mov x10, #gr_missing_len
2:  ldrb w11, [x9], #1
    strb w11, [x0], #1
    subs x10, x10, #1
    b.ne 2b
    ldp x9, x10, [x20]
3:  cbz x10, 4f
    ldrb w11, [x9], #1
    strb w11, [x0], #1
    sub x10, x10, #1
    b 3b
4:  mov w11, #']'
    strb w11, [x0], #1
    ldr x9, [x19, #GR_TITLE]
    sub x0, x0, x9
    str x0, [x19, #(GR_TITLE + 8)]
5:  cbz x21, 8f
    add x0, x19, #GR_ID
    bl SYM(text_clean)
    add x0, x19, #GR_TITLE
    bl SYM(text_clean)
    add x0, x19, #GR_STATE
    bl SYM(text_clean)
8:  mov x0, #0
9:  ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// gr_is_state(which of gr_states) -> 1 if GR_STATE is that (leaf but for k_equal)
.p2align 2
gr_is_state:
    ADDR x9, gr_states
    add x9, x9, x0, lsl #5
    ldp x1, x2, [x9]
    ldr x10, [x19, #(GR_STATE + 8)]
    cmp x2, x10
    b.ne 1f
    ldr x0, [x19, #GR_STATE]
    b SYM(k_equal)
1:  mov x0, #0
    ret

// gr_badges(): " [P2] [open]" of the node that gr_node read
//   x20 which state
.p2align 2
gr_badges:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x20, [sp, #16]
    TELL gr_space
    ldr x0, [x19, #GR_PRIORITY]
    bl SYM(style_priority)
    bl gr_style
    TELL gr_p
    ldr x0, [x19, #GR_PRIORITY]
    bl gr_count
    TELL gr_p_end
    STYLE PC_PLAIN
    TELL gr_space
    mov x20, #0
1:  mov x0, x20
    bl gr_is_state
    cbnz x0, 2f
    add x20, x20, #1
    cmp x20, #STATES_AT_A_TERMINAL
    b.lo 1b
    mov x0, #ST_DIM
    b 3f
2:  add x0, x19, #GR_STATE
    bl SYM(style_state)
3:  bl gr_style
    TELL gr_state
    add x0, x19, #GR_STATE
    bl gr_say_str
    TELL gr_p_end
    ldr x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// gr_in_dot(STR *): a text between the quotes of a picture. The STR is clean behind it
//   x20 the text  x21 what is left of it
.p2align 2
gr_in_dot:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    mov x20, x0
    bl SYM(text_clean)
    ldp x20, x21, [x20]
1:  mov x1, #0                      // up to the next quote or backslash
2:  cmp x1, x21
    b.hs 3f
    ldrb w9, [x20, x1]
    cmp w9, #'"'
    b.eq 3f
    cmp w9, #0x5c
    b.eq 3f
    add x1, x1, #1
    b 2b
3:  mov x0, x20
    add x20, x20, x1
    sub x21, x21, x1
    bl SYM(out_bytes)
    cbz x21, 9f
    ldrb w9, [x20], #1
    sub x21, x21, #1
    ADDR x0, gr_dot_quoted
    cmp w9, #'"'
    b.ne 4f
    add x0, x0, #2
4:  mov x1, #2
    bl SYM(out_bytes)
    b 1b
9:  ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// gr_dot_nodes(first in GR_LIST, how many, an indent more) -> 0 or NOT_MINE
//   x20 the next  x21 how many are left  x22 an indent more
.p2align 2
gr_dot_nodes:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    str x22, [sp, #32]
    ldr x9, [x19, #GR_LIST]
    add x20, x9, x0, lsl #2
    mov x21, x1
    mov x22, x2
1:  cbz x21, 8f
    ldr w0, [x20]
    mov x1, #0
    bl gr_node
    cbnz x0, 9f
    SAY gr_dot_indent
    cbz x22, 2f
    SAY gr_dot_indent
2:  SAY gr_dot_quote
    add x0, x19, #GR_ID
    bl gr_in_dot
    SAY gr_dot_node
    add x0, x19, #GR_ID
    bl gr_in_dot
    SAY gr_dot_title
    add x0, x19, #GR_TITLE
    bl gr_in_dot
    SAY gr_dot_p
    ldr x0, [x19, #GR_PRIORITY]
    bl SYM(out_u64)
    SAY gr_dot_fill
    mov x0, #0
3:  str x0, [sp, #40]
    ADDR x9, gr_states
    add x9, x9, x0, lsl #5
    ldr x10, [x9]
    cbz x10, 4f
    bl gr_is_state
    mov x9, x0
    ldr x0, [sp, #40]
    cbnz x9, 4f
    add x0, x0, #1
    b 3b
4:  ADDR x9, gr_states
    ldr x0, [sp, #40]
    add x9, x9, x0, lsl #5
    ldp x0, x1, [x9, #16]
    bl SYM(out_bytes)
    ldr w9, [x20], #4
    ldr x10, [x19, #GR_ROOTS]
    ldrb w9, [x10, x9]
    cbnz w9, 5f
    SAY gr_dot_node_end
    b 6f
5:  SAY gr_dot_root_end
6:  sub x21, x21, #1
    b 1b
8:  mov x0, #0
9:  ldr x22, [sp, #32]
    ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// gr_ends(AR *) -> x0 the one that waits, x1 the one that it waits for (leaf)
.p2align 2
gr_ends:
    ldp w10, w11, [x0]
    ldr x9, [x19, #GR_TURNED]
    cmp x9, #0
    csel x0, x11, x10, eq
    csel x1, x10, x11, eq
    ret

// gr_dot_arcs(): all edges, in a picture
//   x20 the next  x21 how many are left
.p2align 2
gr_dot_arcs:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    ldr x20, [x19, #GR_ARCS]
    ldr x21, [x19, #GR_NARCS]
1:  cbz x21, 9f
    mov x0, x20
    bl gr_ends
    str x1, [sp, #32]
    bl gr_id
    ldp x9, x10, [x0]
    stp x9, x10, [sp, #48]
    SAY gr_dot_indent
    SAY gr_dot_quote
    add x0, sp, #48
    bl gr_in_dot
    SAY gr_dot_to
    ldr x0, [sp, #32]
    bl gr_id
    ldp x9, x10, [x0]
    stp x9, x10, [sp, #48]
    add x0, sp, #48
    bl gr_in_dot
    SAY gr_dot_label_end
    add x20, x20, #AR_SIZE
    sub x21, x21, #1
    b 1b
9:  ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// gr_dot() -> 0 or NOT_MINE: a picture for Graphviz. It is no JSON, whatever --format says
//   x20 the group  x21 its number
.p2align 2
gr_dot:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
    SAY gr_dot_head
    ldr x9, [x19, #GR_FLAGS]
    tst x9, #GF_ALL
    b.ne 1f
    mov x0, #0
    ldr x1, [x19, #GR_NLIST]
    mov x2, #0
    bl gr_dot_nodes
    cbnz x0, 9f
    b 3f
1:  ldr x20, [x19, #GR_GROUPS]
    mov x21, #0
2:  ldr x9, [x19, #GR_NGROUPS]
    cmp x21, x9
    b.hs 3f
    SAY gr_dot_group
    mov x0, x21
    bl SYM(out_u64)
    SAY gr_dot_label
    add x21, x21, #1
    mov x0, x21
    bl SYM(out_u64)
    SAY gr_dot_label_end
    ldr w0, [x20, #GP_NODES]
    ldr w1, [x20, #GP_NNODES]
    mov x2, #1
    bl gr_dot_nodes
    cbnz x0, 9f
    SAY gr_dot_group_end
    add x20, x20, #GP_SIZE
    b 2b
3:  bl gr_dot_arcs
    SAY gr_dot_end
    mov x0, #0
9:  ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// gr_json_nodes(first in GR_LIST, how many) -> 0 or NOT_MINE
//   x20 the next  x21 how many are left
.p2align 2
gr_json_nodes:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    ldr x9, [x19, #GR_LIST]
    add x20, x9, x0, lsl #2
    mov x21, x1
1:  cbz x21, 8f
    ldr w0, [x20]
    mov x1, #0
    bl gr_node
    cbnz x0, 9f
    SAY gr_js_id
    ldp x0, x1, [x19, #GR_ID]
    bl SYM(out_quoted)
    SAY gr_js_title
    ldp x0, x1, [x19, #GR_TITLE]
    bl SYM(out_quoted)
    SAY gr_js_status
    ldp x0, x1, [x19, #GR_STATE]
    bl SYM(out_quoted)
    SAY gr_js_priority
    ldr x0, [x19, #GR_PRIORITY]
    bl SYM(out_u64)
    SAY gr_js_depth
    ldr w9, [x20], #4
    ldr x10, [x19, #GR_DEPTH]
    ldr w0, [x10, x9, lsl #2]
    bl SYM(out_u64)
    SAY gr_js_close
    subs x21, x21, #1
    b.eq 8f
    SAY gr_js_comma
    b 1b
8:  mov x0, #0
9:  ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// gr_json_arcs(the first, how many)
//   x20 the next  x21 how many are left
.p2align 2
gr_json_arcs:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    ldr x9, [x19, #GR_ARCS]
    add x20, x9, x0, lsl #3
    mov x21, x1
1:  cbz x21, 9f
    SAY gr_js_pair
    mov x0, x20
    bl gr_ends
    str x1, [sp, #32]
    bl gr_id
    ldp x0, x1, [x0]
    bl SYM(out_quoted)
    SAY gr_js_comma
    ldr x0, [sp, #32]
    bl gr_id
    ldp x0, x1, [x0]
    bl SYM(out_quoted)
    SAY gr_js_pair_end
    add x20, x20, #AR_SIZE
    subs x21, x21, #1
    b.eq 9f
    SAY gr_js_comma
    b 1b
9:  ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// gr_group_roots(GP *) -> u32 *: its roots by id. x1: behind the last
//   x20 the first  x21 behind the last
.p2align 2
gr_group_roots:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    str x0, [sp, #32]
    ldr w0, [x0, #GP_NNODES]
    lsl x0, x0, #2
    add x0, x0, #8
    bl SYM(arena_alloc)
    mov x20, x0
    mov x21, x0
    ldr x9, [sp, #32]
    ldr w10, [x9, #GP_NODES]
    ldr w11, [x9, #GP_NNODES]
    ldr x12, [x19, #GR_LIST]
    add x12, x12, x10, lsl #2
    ldr x13, [x19, #GR_ROOTS]
1:  cbz x11, 3f
    ldr w9, [x12], #4
    ldrb w10, [x13, x9]
    cbz w10, 2f
    str w9, [x21], #4
2:  sub x11, x11, #1
    b 1b
3:  mov x0, x20
    sub x1, x21, x20
    lsr x1, x1, #2
    mov x2, #SORT_ID
    bl gr_sort
    mov x0, x20
    mov x1, x21
    ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// gr_json() -> 0 or NOT_MINE
//   x20 the group  x21 how many are left  x22, x23 its roots
.p2align 2
gr_json:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    stp x22, x23, [sp, #32]
    ldr x9, [x19, #GR_FLAGS]
    tst x9, #GF_ALL
    b.ne 1f
    SAY gr_js_root
    ldr x9, [x19, #GR_LIST]
    ldr w0, [x9]
    bl gr_id
    ldp x0, x1, [x0]
    bl SYM(out_quoted)
    SAY gr_js_nodes
    mov x0, #0
    ldr x1, [x19, #GR_NLIST]
    bl gr_json_nodes
    cbnz x0, 9f
    SAY gr_js_edges
    mov x0, #0
    ldr x1, [x19, #GR_NARCS]
    bl gr_json_arcs
    SAY gr_js_count
    ldr x0, [x19, #GR_NLIST]
    bl SYM(out_u64)
    b 8f
1:  SAY gr_js_components
    ldr x20, [x19, #GR_GROUPS]
    ldr x21, [x19, #GR_NGROUPS]
2:  cbz x21, 6f
    SAY gr_js_component
    ldr w0, [x20, #GP_NODES]
    ldr w1, [x20, #GP_NNODES]
    bl gr_json_nodes
    cbnz x0, 9f
    SAY gr_js_edges
    ldr w0, [x20, #GP_ARCS]
    ldr w1, [x20, #GP_NARCS]
    bl gr_json_arcs
    SAY gr_js_roots
    mov x0, x20
    bl gr_group_roots
    mov x22, x0
    mov x23, x1
3:  cmp x22, x23
    b.hs 5f
    ldr w0, [x22], #4
    bl gr_id
    ldp x0, x1, [x0]
    bl SYM(out_quoted)
    cmp x22, x23
    b.hs 5f
    SAY gr_js_comma
    b 3b
5:  SAY gr_js_component_end
    add x20, x20, #GP_SIZE
    subs x21, x21, #1
    b.eq 6f
    SAY gr_js_comma
    b 2b
6:  SAY gr_js_nodes_total
    ldr x0, [x19, #GR_NLIST]
    bl SYM(out_u64)
    SAY gr_js_components_total
    ldr x0, [x19, #GR_NGROUPS]
    bl SYM(out_u64)
8:  SAY gr_js_end
    mov x0, #0
9:  ldp x22, x23, [sp, #32]
    ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// gr_noun(): "dependents" or "dependencies"
.p2align 2
gr_noun:
    ldr x9, [x19, #GR_TURNED]
    cbnz x9, 1f
    ADDR x0, gr_dependents
    mov x1, #gr_dependents_len
    b gr_say
1:  ADDR x0, gr_dependencies
    mov x1, #gr_dependencies_len
    b gr_say

// gr_compact(): the edges of a walk in one line, by the one that is waited for: the root first, then by id
//   x20 the next of them  x21 the end  x22 the first
.p2align 2
gr_compact:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    stp x22, x23, [sp, #32]
    // [sp, #48] ROWS: who waits for a node  [sp, #64] the root
    mov x0, #AR_NEAR
    ldr x9, [x19, #GR_TURNED]
    cbz x9, 1f
    mov x0, #AR_FAR
1:  add x1, sp, #48
    bl gr_rows
    ldr x0, [x19, #GR_NLIST]
    lsl x0, x0, #2
    add x0, x0, #8
    bl SYM(arena_alloc)
    mov x20, x0
    mov x21, x0
    ldr x9, [x19, #GR_LIST]
    ldr w10, [x9], #4
    str x10, [sp, #64]
    mov x0, x10
    bl gr_say_id
    ldr x9, [x19, #GR_LIST]
    ldr x10, [x19, #GR_NLIST]
    ldr x11, [sp, #48]
2:  subs x10, x10, #1               // all others that somebody waits for
    b.eq 3f
    ldr w12, [x9, #4]!
    add x13, x11, x12, lsl #2
    ldp w13, w14, [x13]
    cmp w13, w14
    b.eq 2b
    str w12, [x21], #4
    b 2b
3:  mov x0, x20
    sub x1, x21, x20
    lsr x1, x1, #2
    mov x2, #SORT_ID
    bl gr_sort
    ldr x0, [sp, #64]               // the root: with nobody who waits for it, it stands there alone
    ldr x11, [sp, #48]
    add x13, x11, x0, lsl #2
    ldp w13, w14, [x13]
    cmp w13, w14
    b.ne 5f
4:  cmp x20, x21
    b.hs 9f
    TELL gr_semicolon
    ldr w0, [x20]
    bl gr_say_id
    ldr w0, [x20], #4
5:  add x1, sp, #48
    mov x2, #SORT_ID
    bl gr_row
    stp x0, x1, [sp, #64]
    TELL gr_from
    ldp x0, x1, [sp, #64]
    bl gr_say_ids
    b 4b
9:  TELL gr_line
    ldp x22, x23, [sp, #32]
    ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// gr_lines_one() -> 0 or NOT_MINE: the walk in lines
//   x20 the next node  x21 how many are left
.p2align 2
gr_lines_one:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    ldr x20, [x19, #GR_LIST]
    ldr x21, [x19, #GR_NLIST]
    ldr x9, [x19, #GR_TURNED]
    cbnz x9, 1f
    SAY gr_head_dependents
    b 2f
1:  SAY gr_head_dependencies
2:  ldr w0, [x20]
    bl gr_say_id
    SAY gr_by_depth
    sub x0, x21, #1
    bl SYM(out_u64)
    SAY gr_total
    ldr w0, [x20], #4
    mov x1, #1
    bl gr_node
    cbnz x0, 9f
    SAY gr_indent
    bl gr_line_node
    SAY gr_root
    b 4f
3:  ldr w0, [x20]
    mov x1, #1
    bl gr_node
    cbnz x0, 9f
    ldr w9, [x20]
    ldr x10, [x19, #GR_DEPTH]
    ldr w0, [x10, x9, lsl #2]
    add x0, x0, #1
    bl gr_spaces
    SAY gr_arrow
    bl gr_line_node
    ldr w0, [x20], #4
    bl gr_say_waits
4:  SAY gr_line
    subs x21, x21, #1
    b.ne 3b
    mov x0, #0
9:  ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// gr_line_node(): "ID: TITLE [P2] [open]" of the node that gr_node read
.p2align 2
gr_line_node:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    add x0, x19, #GR_ID
    bl gr_say_str
    SAY gr_colon
    add x0, x19, #GR_TITLE
    bl gr_say_str
    bl gr_badges
    ldp x29, x30, [sp], #16
    ret

// gr_say_roots(GP *): the ids of its roots, or "none"
.p2align 2
gr_say_roots:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl gr_group_roots
    cmp x0, x1
    b.eq 1f
    bl gr_say_ids
    b 9f
1:  TELL gr_none
9:  ldp x29, x30, [sp], #16
    ret

// gr_lines_all() -> 0 or NOT_MINE: the groups in lines
//   x20 the group  x21 how many had their turn  x22 its next node  x23 how many are left
.p2align 2
gr_lines_all:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    stp x22, x23, [sp, #32]
    SAY gr_graph
    ldr x0, [x19, #GR_NLIST]
    bl SYM(out_u64)
    SAY gr_issues_in
    ldr x0, [x19, #GR_NGROUPS]
    bl SYM(out_u64)
    SAY gr_components
    ldr x20, [x19, #GR_GROUPS]
    mov x21, #0
1:  ldr x9, [x19, #GR_NGROUPS]
    cmp x21, x9
    b.hs 8f
    add x21, x21, #1
    SAY gr_component
    mov x0, x21
    bl SYM(out_u64)
    ldr x9, [x19, #GR_LIST]
    ldr w10, [x20, #GP_NODES]
    add x22, x9, x10, lsl #2
    ldr w23, [x20, #GP_NNODES]
    ldr x9, [x19, #GR_FLAGS]
    tst x9, #GF_COMPACT
    b.eq 2f
    SAY gr_colon
    mov x0, x22
    add x1, x22, x23, lsl #2
    bl gr_say_ids
    b 5f
2:  SAY gr_open_paren
    mov x0, x23
    bl SYM(out_u64)
    SAY gr_issues_roots
    mov x0, x20
    bl gr_say_roots
    SAY gr_depth_end
3:  ldr w0, [x22]
    mov x1, #1
    bl gr_node
    cbnz x0, 9f
    ldr w9, [x22]
    ldr x10, [x19, #GR_DEPTH]
    ldr w0, [x10, x9, lsl #2]
    add x0, x0, #1
    bl gr_spaces
    bl gr_line_node
    ldr w9, [x22]
    ldr x10, [x19, #GR_ROOTS]
    ldrb w9, [x10, x9]
    cbz w9, 4f
    SAY gr_root
4:  ldr w0, [x22], #4
    bl gr_say_waits
    SAY gr_line
    subs x23, x23, #1
    b.ne 3b
5:  SAY gr_line
    add x20, x20, #GP_SIZE
    b 1b
8:  mov x0, #0
9:  ldp x22, x23, [sp, #32]
    ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// gr_new_text(): from here on all that is said goes into a text
.p2align 2
gr_new_text:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, #ST_NONE
    bl SYM(txt_new)
    str x0, [x19, #GR_TEXT]
    ldp x29, x30, [sp], #16
    ret

// gr_panel() -> 0 or NOT_MINE: that text, in a panel
.p2align 2
gr_panel:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, #ST_BOLD
    ADDR x1, gr_title
    mov x2, #gr_title_len
    bl SYM(txt_styled)
    mov x1, x0
    ldr x0, [x19, #GR_TEXT]
    mov x2, #ST_NONE
    bl SYM(panel_out)
    ldp x29, x30, [sp], #16
    ret

// gr_panel_node(): "ID TITLE [P2] [open]" of the node that gr_node read
.p2align 2
gr_panel_node:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    STYLE ST_SECTION
    add x0, x19, #GR_ID
    bl gr_say_str
    STYLE PC_PLAIN
    TELL gr_space
    add x0, x19, #GR_TITLE
    bl gr_say_str
    bl gr_badges
    ldp x29, x30, [sp], #16
    ret

// gr_panel_none() -> 0 or NOT_MINE: a root with nothing around it, in a panel
.p2align 2
gr_panel_none:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl gr_new_text
    ldr x9, [x19, #GR_LIST]
    ldr w0, [x9]
    mov x1, #1
    bl gr_node
    cbnz x0, 9f
    STYLE ST_SUCCESS
    TELL gr_ball
    STYLE ST_SECTION
    add x0, x19, #GR_ID
    bl gr_say_str
    STYLE PC_PLAIN
    TELL gr_space
    add x0, x19, #GR_TITLE
    bl gr_say_str
    TELL gr_two_lines
    STYLE ST_DIM
    TELL gr_no
    bl gr_noun
    TELL gr_found
    STYLE PC_PLAIN
    TELL gr_line
    bl gr_panel
9:  ldp x29, x30, [sp], #16
    ret

// gr_panel_one() -> 0 or NOT_MINE: the walk in a panel
//   x20 the next node  x21 how many are left
.p2align 2
gr_panel_one:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    bl gr_new_text
    ldr x20, [x19, #GR_LIST]
    ldr x21, [x19, #GR_NLIST]
    ldr w0, [x20]
    mov x1, #1
    bl gr_node
    cbnz x0, 9f
    STYLE ST_DIM
    TELL gr_root_is
    STYLE ST_SECTION
    add x0, x19, #GR_ID
    bl gr_say_str
    STYLE PC_PLAIN
    TELL gr_space
    STYLE ST_BOLD
    add x0, x19, #GR_TITLE
    bl gr_say_str
    STYLE PC_PLAIN
    TELL gr_two_lines
    STYLE ST_DIM
    sub x0, x21, #1
    bl gr_count
    TELL gr_space
    ldr x9, [x19, #GR_TURNED]
    ADDR x0, gr_dependents
    ADDR x10, gr_dependencies
    mov x1, #gr_dependents_len
    mov x11, #gr_dependencies_len
    cmp x9, #0
    csel x0, x0, x10, eq
    csel x1, x1, x11, eq
    cmp x21, #2                     // one: "dependent", and "dependencie"
    b.ne 1f
    sub x1, x1, #1
1:  bl gr_say
    TELL gr_two_lines
    STYLE ST_DIM
    TELL gr_layered
    bl gr_noun
    TELL gr_layered_end
    STYLE ST_SUCCESS
    TELL gr_ball
    bl gr_panel_node
    STYLE ST_DIM
    TELL gr_root
    add x20, x20, #4
    b 3f
2:  ldr w0, [x20]
    mov x1, #1
    bl gr_node
    cbnz x0, 9f
    ldr w9, [x20]
    ldr x10, [x19, #GR_DEPTH]
    ldr w0, [x10, x9, lsl #2]
    bl gr_spaces
    STYLE ST_DIM
    TELL gr_arrow
    bl gr_panel_node
    ldr w0, [x20], #4
    bl gr_say_waits
3:  STYLE PC_PLAIN
    TELL gr_line
    subs x21, x21, #1
    b.ne 2b
    bl gr_panel
9:  ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// gr_issue_count(number): "1 issue", "2 issues"
.p2align 2
gr_issue_count:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    bl gr_count
    ldr x9, [sp, #16]
    cmp x9, #1
    b.eq 1f
    TELL gr_issues
    b 9f
1:  TELL gr_issue
9:  ldp x29, x30, [sp], #32
    ret

// gr_panel_all() -> 0 or NOT_MINE: the groups in a panel
//   x20 the group  x21 how many had their turn  x22 its next node  x23 how many are left
.p2align 2
gr_panel_all:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    stp x22, x23, [sp, #32]
    // [sp, #48] STR
    bl gr_new_text
    STYLE ST_SECTION
    ldr x0, [x19, #GR_NLIST]
    bl gr_issue_count
    TELL gr_in
    ldr x0, [x19, #GR_NGROUPS]
    bl gr_count
    ldr x9, [x19, #GR_NGROUPS]
    cmp x9, #1
    b.eq 1f
    TELL gr_more_groups
    b 2f
1:  TELL gr_one_group
2:  STYLE ST_DIM
    TELL gr_layered_all
    ldr x20, [x19, #GR_GROUPS]
    mov x21, #0
3:  ldr x9, [x19, #GR_NGROUPS]
    cmp x21, x9
    b.hs 8f
    add x21, x21, #1
    STYLE PC_PLAIN
    TELL gr_line
    STYLE ST_BOLD
    TELL gr_component
    mov x0, x21
    bl gr_count
    STYLE ST_DIM
    TELL gr_open_paren
    ldr w0, [x20, #GP_NNODES]
    bl gr_issue_count
    TELL gr_roots_are
    mov x0, x20
    bl gr_say_roots
    TELL gr_roots_end
    ldr x9, [x19, #GR_LIST]
    ldr w10, [x20, #GP_NODES]
    add x22, x9, x10, lsl #2
    ldr w23, [x20, #GP_NNODES]
4:  ldr w0, [x22]
    mov x1, #0
    bl gr_node
    cbnz x0, 9f
    ldp x0, x1, [x19, #GR_TITLE]
    bl SYM(text_width)
    str x0, [sp, #48]
    add x0, x19, #GR_ID
    bl SYM(text_clean)
    add x0, x19, #GR_STATE
    bl SYM(text_clean)
    add x0, x19, #GR_TITLE
    bl SYM(text_clean)
    ldr x9, [sp, #48]
    cmp x9, #40
    b.ls 5f
    ldp x9, x10, [x19, #GR_TITLE]
    stp x9, x10, [sp, #48]
    add x0, sp, #48
    mov x1, #40
    add x2, x19, #GR_TITLE
    bl SYM(text_cut)
5:  STYLE PC_PLAIN
    ldr w9, [x22]
    ldr x10, [x19, #GR_DEPTH]
    ldr w0, [x10, x9, lsl #2]
    add x0, x0, #1
    bl gr_spaces
    bl gr_panel_node
    ldr w0, [x22], #4
    ldr x10, [x19, #GR_ROOTS]
    ldrb w9, [x10, x0]
    cbz w9, 6f
    STYLE ST_DIM
    TELL gr_root
    b 7f
6:  bl gr_say_waits
7:  STYLE PC_PLAIN
    TELL gr_line
    subs x23, x23, #1
    b.ne 4b
    add x20, x20, #GP_SIZE
    b 3b
8:  bl gr_panel
9:  ldp x22, x23, [sp, #32]
    ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t cmd_graph(void): `br graph [ISSUE] [--all] [--dependencies] [--compact] [--dot]`
//   x19 GR  x20 GR_FLAGS  x21 F_JSON, or 0  x22 1 for --quiet
FN(cmd_graph)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] SETUP *, ISSUE *
    mov x0, #GR_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, #CMD_GRAPH
    add x1, x19, #GR_LINE
    bl SYM(asked_line)
    cbnz x0, 99f
    mov x20, #0
    add x0, x19, #GR_LINE
    mov w1, #OPT_ALL
    bl SYM(line_flag)
    cbz x0, 1f
    orr x20, x20, #GF_ALL
1:  add x0, x19, #GR_LINE
    mov w1, #OPT_COMPACT
    bl SYM(line_flag)
    cbz x0, 2f
    orr x20, x20, #GF_COMPACT
2:  add x0, x19, #GR_LINE
    mov w1, #OPT_DOT
    bl SYM(line_flag)
    cbz x0, 3f
    orr x20, x20, #GF_DOT
3:  str x20, [x19, #GR_FLAGS]
    add x0, x19, #GR_LINE
    mov w1, #OPT_DEPENDENCIES
    bl SYM(line_flag)
    cmp x0, #0
    cset x0, ne
    str x0, [x19, #GR_TURNED]
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    and x21, x9, #F_JSON
    mov x22, #0
    cbnz x21, 4f
    tst x9, #F_QUIET
    cset x22, ne
    cbnz x22, 4f
    tst x20, #GF_DOT
    b.ne 4f
    bl SYM(rich_mode)
    tbnz x0, #63, 99f
    str x0, [x19, #GR_RICH]

4:  tst x20, #GF_ALL
    b.ne 10f
    ldr w9, [x19, #(GR_LINE + L_NWORDS)]
    cbz w9, 20f
    ldr x9, [x19, #(GR_LINE + L_WORDS)]
    ldr x0, [x9]
    add x1, sp, #48
    add x2, sp, #56
    bl SYM(issue_asked)
    cbnz x0, 99f
    cbnz x22, 96f
    ldr x0, [sp, #48]
    add x1, x19, #GR_SET
    bl SYM(issue_all)
    cbnz x0, 98f
    add x0, x19, #GR_SET
    ldr x9, [sp, #56]
    ldp x1, x2, [x9, #I_ID]
    bl SYM(set_find)
    tbnz x0, #63, 98f
    bl gr_around
    b 30f

10: add x0, x19, #GR_SETUP
    add x1, x19, #GR_SET
    bl SYM(asked_set)
    cbnz x0, 99f
    add x0, x19, #GR_SETUP
    bl SYM(config_refused)
    cbnz x0, 99f
    cbnz x22, 96f
    bl gr_all
    b 30f

20: add x0, x19, #GR_SETUP          // neither an issue nor --all
    add x1, x19, #GR_SET
    bl SYM(asked_set)
    cbnz x0, 99f
    add x0, x19, #GR_SETUP
    bl SYM(config_refused)
    cbnz x0, 99f
    ADDR x0, gr_field
    ADDR x1, gr_no_word
    mov x2, #gr_no_word_len
    bl SYM(error_validation)
    b 99f

30: tst x20, #GF_DOT
    b.eq 31f
    bl gr_dot
    b 99f
31: cbz x21, 32f
    bl gr_json
    b 99f
32: mov x0, #AR_FAR                 // for whom each one waits
    ldr x9, [x19, #GR_TURNED]
    cbz x9, 33f
    mov x0, #AR_NEAR
33: add x1, x19, #GR_FOR
    bl gr_rows
    ldr x21, [x19, #GR_RICH]
    ldr x22, [x19, #GR_NLIST]
    tst x20, #GF_ALL
    b.ne 40f
    cmp x22, #1
    b.ne 35f
    cbnz x21, 34f
    SAY gr_no
    bl gr_noun
    SAY gr_for
    ldr x9, [x19, #GR_LIST]
    ldr w0, [x9]
    bl gr_say_id
    SAY gr_line
    b 96f
34: bl gr_panel_none
    b 99f
35: tst x20, #GF_COMPACT
    b.eq 36f
    bl gr_compact
    b 96f
36: cbnz x21, 37f
    bl gr_lines_one
    b 99f
37: bl gr_panel_one
    b 99f

40: cbnz x22, 42f
    cbnz x21, 41f
    SAY gr_none_active
    b 96f
41: bl gr_new_text
    STYLE ST_DIM
    TELL gr_none_open
    STYLE PC_PLAIN
    TELL gr_line
    bl gr_panel
    b 99f
42: tst x20, #GF_COMPACT
    b.ne 43f
    cbz x21, 43f
    bl gr_panel_all
    b 99f
43: bl gr_lines_all
    b 99f
96: mov x0, #0
    b 99f
98: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(cmd_graph)
