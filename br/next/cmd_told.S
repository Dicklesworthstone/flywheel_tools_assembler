// cmd_told.S (arm64): `br capabilities`, `br robot-docs guide`, and `br completions` (S33.14, S34.2-S34.4).
// Static pages packed once each in told_data.h (via tools/pack.py from text/told.txt);
// `capabilities --command <PATH>` text renders directly from its packed JSON detail via jsonv_parse;
// `robot-docs guide --json` builds from the packed guide text via out_quoted;
// `--format toon` and `--stats` run automatically through toon.S (toon_finish).
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "sysdef.h"

#define JV_NULL   0
#define JV_BOOL   1
#define JV_STR    5
#define JV_ARRAY  6
#define JV_OBJECT 7
#define JV_KIND   0
#define JV_A      8
#define JV_B      16
#define JV_SIZE   24

#define PAGE_CAP_PFX    0
#define PAGE_CAP_SFX    1
#define PAGE_CAP_JSON   2
#define PAGE_RDOCS_TXT  3
#define PAGE_COMP_BASE  4
#define PAGE_CAP_DET0   9

RODATA
#include "told_data.h"

told_s_nl:              .asciz "\n"
told_s_close_obj:       .asciz "}\n"
told_s_cmd_det_j:       .asciz ",\"command_detail\":"
told_s_cmd_det_t:       .asciz "Command detail: "
told_s_canon:           .asciz "  canonical: "
told_s_oper:            .asciz "  operation: "
told_s_ws:              .asciz "  workspace: "
told_s_examples_h:      .asciz "  examples:\n"
told_s_safety_h:        .asciz "  safety notes:\n"
told_s_args_h:          .asciz "  arguments:\n"
told_s_subs_h:          .asciz "  subcommands:\n"
told_s_indent4:         .asciz "    "
told_s_comma_sp:        .asciz ", "
told_s_option:          .asciz "option"
told_s_positional:      .asciz "positional"
told_s_req_true:        .asciz " required=true "
told_s_req_false:       .asciz " required=false "
told_s_sp:              .asciz " "

// JSON keys inside command_detail
told_k_path:            .asciz "path"
told_k_operation:       .asciz "operation"
told_k_workspace:       .asciz "workspace"
told_k_examples:        .asciz "examples"
told_k_safety_notes:    .asciz "safety_notes"
told_k_arguments:       .asciz "arguments"
told_k_subcommands:     .asciz "subcommands"
told_k_short:           .asciz "short"
told_k_long:            .asciz "long"
told_k_id:              .asciz "id"
told_k_required:        .asciz "required"
told_k_help:            .asciz "help"
told_k_name:            .asciz "name"
told_k_summary:         .asciz "summary"

// Validation error strings for `capabilities --command`
told_f_command:         .asciz "command"
told_e_empty:           .asciz "command path cannot be empty"
told_e_unk1:            .asciz "unknown command path '"
told_e_unk2:            .asciz "'. Try one of: agents, audit, blocked, capabilities, capacity, changelog, close, comments, completions, config, coordination, count, create, defer, delete, dep, doctor, epic, gate, graph, history, info, init, label, lint, list, orphans, q, query, ready, reopen, robot-docs, scheduler, schema, search, show, stale, stats, status, sync, undefer, update, vcs-status, upgrade, version, where"

// Aliases for `capabilities --command` path resolution
told_a_br:              .asciz "br"
told_a_comment:         .asciz "comment"
told_a_comments:        .asciz "comments"
told_a_completion:      .asciz "completion"
told_a_completions:     .asciz "completions"
told_a_coord:           .asciz "coord"
told_a_coordination:    .asciz "coordination"
told_a_robot_u:         .asciz "robot_docs"
told_a_robot_d:         .asciz "robot-docs"
told_a_schedule:        .asciz "schedule"
told_a_scheduler:       .asciz "scheduler"
told_a_config:          .asciz "config"
told_a_unset:           .asciz "unset"
told_a_delete:          .asciz "delete"
told_a_dep:             .asciz "dep"
told_a_rm:              .asciz "rm"
told_a_remove:          .asciz "remove"
told_a_doctor:          .asciz "doctor"

// robot-docs guide JSON envelope parts
told_s_rdocs_jhead:     .asciz "{\"tool\":\"br\",\"version\":\"0.7.6\",\"contract_version\":\"br.robot_docs.v1\",\"title\":\"br Agent Guide\",\"line_count\":"
told_s_rdocs_jmid:      .asciz ",\"guide\":"
told_s_rdocs_jtail:     .asciz ",\"canonical_commands\":[{\"task\":\"discover capabilities\",\"command\":\"br capabilities --format json\"},{\"task\":\"find ready work\",\"command\":\"br ready --json\"},{\"task\":\"diagnose stale claims\",\"command\":\"br coordination status --json\"},{\"task\":\"show issue details\",\"command\":\"br show <id> --json\"},{\"task\":\"inspect JSON contracts\",\"command\":\"br schema commands --format json\"},{\"task\":\"explicitly inspect JSONL Git visibility\",\"command\":\"br vcs-status --json\"},{\"task\":\"review a required schema migration\",\"command\":\"br doctor migrate-schema plan --json\"},{\"task\":\"final JSONL export\",\"command\":\"br sync --flush-only\"}]}\n"

// completions shell names and stderr note strings
told_sh_bash:           .asciz "bash"
told_sh_zsh:            .asciz "zsh"
told_sh_fish:           .asciz "fish"
told_sh_powershell:     .asciz "powershell"
told_sh_pwsh:           .asciz "pwsh"
told_sh_elvish:         .asciz "elvish"
told_lbl_ps:            .asciz "PowerShell"
told_s_gen1:            .asciz "Generated "
told_s_gen2:            .asciz " completions to "

// 101 canonical command paths matching told_off[PAGE_CAP_DET0 + i]
told_cn_0:   .asciz "agents"
told_cn_1:   .asciz "audit"
told_cn_2:   .asciz "audit record"
told_cn_3:   .asciz "audit coordination"
told_cn_4:   .asciz "audit label"
told_cn_5:   .asciz "audit log"
told_cn_6:   .asciz "audit summary"
told_cn_7:   .asciz "blocked"
told_cn_8:   .asciz "capabilities"
told_cn_9:   .asciz "capacity"
told_cn_10:  .asciz "capacity exempt"
told_cn_11:  .asciz "capacity renew"
told_cn_12:  .asciz "capacity revoke"
told_cn_13:  .asciz "capacity exemptions"
told_cn_14:  .asciz "changelog"
told_cn_15:  .asciz "close"
told_cn_16:  .asciz "comments"
told_cn_17:  .asciz "comments add"
told_cn_18:  .asciz "comments list"
told_cn_19:  .asciz "completions"
told_cn_20:  .asciz "config"
told_cn_21:  .asciz "config list"
told_cn_22:  .asciz "config get"
told_cn_23:  .asciz "config schema"
told_cn_24:  .asciz "config set"
told_cn_25:  .asciz "config delete"
told_cn_26:  .asciz "config edit"
told_cn_27:  .asciz "config path"
told_cn_28:  .asciz "coordination"
told_cn_29:  .asciz "coordination status"
told_cn_30:  .asciz "count"
told_cn_31:  .asciz "create"
told_cn_32:  .asciz "defer"
told_cn_33:  .asciz "delete"
told_cn_34:  .asciz "dep"
told_cn_35:  .asciz "dep add"
told_cn_36:  .asciz "dep import"
told_cn_37:  .asciz "dep remove"
told_cn_38:  .asciz "dep list"
told_cn_39:  .asciz "dep tree"
told_cn_40:  .asciz "dep cycles"
told_cn_41:  .asciz "doctor"
told_cn_42:  .asciz "doctor capabilities"
told_cn_43:  .asciz "doctor robot-docs"
told_cn_44:  .asciz "doctor health"
told_cn_45:  .asciz "doctor ls"
told_cn_46:  .asciz "doctor undo"
told_cn_47:  .asciz "doctor migrate-schema"
told_cn_48:  .asciz "doctor migrate-schema recover"
told_cn_49:  .asciz "doctor migrate-schema plan"
told_cn_50:  .asciz "doctor migrate-schema apply"
told_cn_51:  .asciz "doctor migrate-schema undo"
told_cn_52:  .asciz "doctor migrate-schema heal"
told_cn_53:  .asciz "doctor explain"
told_cn_54:  .asciz "epic"
told_cn_55:  .asciz "epic status"
told_cn_56:  .asciz "epic close-eligible"
told_cn_57:  .asciz "gate"
told_cn_58:  .asciz "gate report"
told_cn_59:  .asciz "gate list"
told_cn_60:  .asciz "graph"
told_cn_61:  .asciz "history"
told_cn_62:  .asciz "history list"
told_cn_63:  .asciz "history diff"
told_cn_64:  .asciz "history restore"
told_cn_65:  .asciz "history prune"
told_cn_66:  .asciz "info"
told_cn_67:  .asciz "init"
told_cn_68:  .asciz "label"
told_cn_69:  .asciz "label add"
told_cn_70:  .asciz "label remove"
told_cn_71:  .asciz "label list"
told_cn_72:  .asciz "label list-all"
told_cn_73:  .asciz "label rename"
told_cn_74:  .asciz "lint"
told_cn_75:  .asciz "list"
told_cn_76:  .asciz "orphans"
told_cn_77:  .asciz "q"
told_cn_78:  .asciz "query"
told_cn_79:  .asciz "query save"
told_cn_80:  .asciz "query run"
told_cn_81:  .asciz "query list"
told_cn_82:  .asciz "query delete"
told_cn_83:  .asciz "ready"
told_cn_84:  .asciz "reopen"
told_cn_85:  .asciz "robot-docs"
told_cn_86:  .asciz "robot-docs guide"
told_cn_87:  .asciz "scheduler"
told_cn_88:  .asciz "schema"
told_cn_89:  .asciz "search"
told_cn_90:  .asciz "show"
told_cn_91:  .asciz "stale"
told_cn_92:  .asciz "stats"
told_cn_93:  .asciz "status"
told_cn_94:  .asciz "sync"
told_cn_95:  .asciz "undefer"
told_cn_96:  .asciz "update"
told_cn_97:  .asciz "vcs-status"
told_cn_98:  .asciz "upgrade"
told_cn_99:  .asciz "version"
told_cn_100: .asciz "where"

RELRO
    .p2align 3
told_comp_labels:
    .quad told_sh_bash
    .quad told_sh_zsh
    .quad told_sh_fish
    .quad told_lbl_ps
    .quad told_sh_elvish

    .p2align 3
told_cap_names:
    .quad told_cn_0,  told_cn_1,  told_cn_2,  told_cn_3,  told_cn_4,  told_cn_5,  told_cn_6,  told_cn_7
    .quad told_cn_8,  told_cn_9,  told_cn_10, told_cn_11, told_cn_12, told_cn_13, told_cn_14, told_cn_15
    .quad told_cn_16, told_cn_17, told_cn_18, told_cn_19, told_cn_20, told_cn_21, told_cn_22, told_cn_23
    .quad told_cn_24, told_cn_25, told_cn_26, told_cn_27, told_cn_28, told_cn_29, told_cn_30, told_cn_31
    .quad told_cn_32, told_cn_33, told_cn_34, told_cn_35, told_cn_36, told_cn_37, told_cn_38, told_cn_39
    .quad told_cn_40, told_cn_41, told_cn_42, told_cn_43, told_cn_44, told_cn_45, told_cn_46, told_cn_47
    .quad told_cn_48, told_cn_49, told_cn_50, told_cn_51, told_cn_52, told_cn_53, told_cn_54, told_cn_55
    .quad told_cn_56, told_cn_57, told_cn_58, told_cn_59, told_cn_60, told_cn_61, told_cn_62, told_cn_63
    .quad told_cn_64, told_cn_65, told_cn_66, told_cn_67, told_cn_68, told_cn_69, told_cn_70, told_cn_71
    .quad told_cn_72, told_cn_73, told_cn_74, told_cn_75, told_cn_76, told_cn_77, told_cn_78, told_cn_79
    .quad told_cn_80, told_cn_81, told_cn_82, told_cn_83, told_cn_84, told_cn_85, told_cn_86, told_cn_87
    .quad told_cn_88, told_cn_89, told_cn_90, told_cn_91, told_cn_92, told_cn_93, told_cn_94, told_cn_95
    .quad told_cn_96, told_cn_97, told_cn_98, told_cn_99, told_cn_100, 0

TEXT

// told_page(x0=page_idx, x1=STR *out): unpacks told_data.h page into arena and writes (ptr, len) to *out.
told_page:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x1
    ADDR x9, told_off
    add x9, x9, x0, lsl #2
    ldp w20, w21, [x9]              // start, end
    add x0, x21, #32
    bl SYM(arena_alloc)
    mov x22, x0
    ADDR x0, told_packed
    mov x1, x22
    mov x2, x21
    bl SYM(unpack)
    add x9, x22, x20
    sub x10, x21, x20
    stp x9, x10, [x19]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// told_put_c(x0=cstr): writes NUL-terminated C string to stdout buffer.
told_put_c:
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

// told_put_padded(x0=ptr, x1=len, x2=width): outputs (ptr, len) then max(0, width - len) spaces.
told_put_padded:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    mov x20, x2
    bl SYM(out_bytes)
    cmp x19, x20
    b.hs 1f
    sub x0, x20, x19
    bl SYM(out_spaces)
1:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// told_jv_str(x0=const JSONV *obj, x1=key_cstr, x2=STR *out) -> 1 if key is JV_STR, else 0 (zeros *out)
told_jv_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    stp xzr, xzr, [x21]
    mov x0, x20
    bl SYM(c_length)
    mov x2, x0
    mov x0, x19
    mov x1, x20
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 9f
    ldp x9, x10, [x0, #JV_A]
    stp x9, x10, [x21]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// told_render_detail_text(x0=detail_json_p, x1=detail_json_n) -> 0 ok or NOT_MINE
// Renders the plain-text detail body for `capabilities --command` directly from its JSON detail object.
told_render_detail_text:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..103]  JSONV root (24)
    // [sp, #104..135] JSONV_ERR (32)
    // [sp, #136..151] STR tmp1 (short / name / general)
    // [sp, #152..167] STR tmp2 (long / summary)
    // [sp, #168..183] STR tmp3 (id / help)
    // [sp, #184..199] saved arg obj ptr, req bool
    add x2, sp, #80
    add x3, sp, #104
    bl SYM(jsonv_parse)
    cbnz x0, 97f
    ldr x9, [sp, #(80 + JV_KIND)]
    cmp x9, #JV_OBJECT
    b.ne 97f

    // "  canonical: <path>  operation: <operation>  workspace: <workspace>\n"
    ADDR x0, told_s_canon
    bl told_put_c
    add x0, sp, #80
    ADDR x1, told_k_path
    add x2, sp, #136
    bl told_jv_str
    ldp x0, x1, [sp, #136]
    bl SYM(out_bytes)
    ADDR x0, told_s_oper
    bl told_put_c
    add x0, sp, #80
    ADDR x1, told_k_operation
    add x2, sp, #136
    bl told_jv_str
    ldp x0, x1, [sp, #136]
    bl SYM(out_bytes)
    ADDR x0, told_s_ws
    bl told_put_c
    add x0, sp, #80
    ADDR x1, told_k_workspace
    add x2, sp, #136
    bl told_jv_str
    ldp x0, x1, [sp, #136]
    bl SYM(out_bytes)
    ADDR x0, told_s_nl
    bl told_put_c

    // examples: array of strings
    add x0, sp, #80
    ADDR x1, told_k_examples
    mov x2, #8
    bl SYM(jsonv_get)
    cbz x0, 20f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_ARRAY
    b.ne 20f
    ldp x19, x20, [x0, #JV_A]       // elems, count
    cbz x20, 20f
    ADDR x0, told_s_examples_h
    bl told_put_c
10: cbz x20, 20f
    ldr x9, [x19, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 11f
    ADDR x0, told_s_indent4
    bl told_put_c
    ldp x0, x1, [x19, #JV_A]
    bl SYM(out_bytes)
    ADDR x0, told_s_nl
    bl told_put_c
11: add x19, x19, #JV_SIZE
    sub x20, x20, #1
    b 10b

20: // safety_notes: array of strings
    add x0, sp, #80
    ADDR x1, told_k_safety_notes
    mov x2, #12
    bl SYM(jsonv_get)
    cbz x0, 30f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_ARRAY
    b.ne 30f
    ldp x19, x20, [x0, #JV_A]
    cbz x20, 30f
    ADDR x0, told_s_safety_h
    bl told_put_c
21: cbz x20, 30f
    ldr x9, [x19, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 22f
    ADDR x0, told_s_indent4
    bl told_put_c
    ldp x0, x1, [x19, #JV_A]
    bl SYM(out_bytes)
    ADDR x0, told_s_nl
    bl told_put_c
22: add x19, x19, #JV_SIZE
    sub x20, x20, #1
    b 21b

30: // arguments: array of objects
    add x0, sp, #80
    ADDR x1, told_k_arguments
    mov x2, #9
    bl SYM(jsonv_get)
    cbz x0, 50f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_ARRAY
    b.ne 50f
    ldp x19, x20, [x0, #JV_A]       // cur arg obj, rem
    cbz x20, 50f
    ADDR x0, told_s_args_h
    bl told_put_c
31: cbz x20, 50f
    ldr x9, [x19, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.ne 39f
    mov x0, x19
    ADDR x1, told_k_short
    add x2, sp, #136
    bl told_jv_str
    mov x21, x0                     // has_short
    mov x0, x19
    ADDR x1, told_k_long
    add x2, sp, #152
    bl told_jv_str
    mov x22, x0                     // has_long
    mov x0, x19
    ADDR x1, told_k_id
    add x2, sp, #168
    bl told_jv_str

    ADDR x0, told_s_indent4
    bl told_put_c
    orr x23, x21, x22               // is_option = has_short || has_long
    cbnz x23, 32f
    // positional: display = id
    ldp x0, x1, [sp, #168]
    mov x2, #22
    bl told_put_padded
    b 35f
32: // option: emit short, (", " if both), long, then pad to 22
    mov x24, #0                     // printed len
    cbz x21, 33f
    ldp x0, x1, [sp, #136]
    add x24, x24, x1
    bl SYM(out_bytes)
    cbz x22, 34f
    ADDR x0, told_s_comma_sp
    mov x1, #2
    add x24, x24, #2
    bl SYM(out_bytes)
33: ldp x0, x1, [sp, #152]
    add x24, x24, x1
    bl SYM(out_bytes)
34: cmp x24, #22
    b.hs 35f
    sub x0, x24, #22
    neg x0, x0
    bl SYM(out_spaces)

35: ADDR x0, told_s_sp
    mov x1, #1
    bl SYM(out_bytes)
    cbz x23, 36f
    ADDR x0, told_s_option
    mov x1, #6
    mov x2, #10
    bl told_put_padded
    b 37f
36: ADDR x0, told_s_positional
    mov x1, #10
    mov x2, #10
    bl told_put_padded

37: mov x0, x19
    ADDR x1, told_k_required
    mov x2, #8
    bl SYM(jsonv_get)
    mov x25, #0
    cbz x0, 371f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_BOOL
    b.ne 371f
    ldr x25, [x0, #JV_A]
371: ADDR x0, told_s_req_true
    ADDR x9, told_s_req_false
    cmp x25, #0
    csel x0, x0, x9, ne
    bl told_put_c

    mov x0, x19
    ADDR x1, told_k_help
    add x2, sp, #168
    bl told_jv_str
    cbz x0, 38f
    ldp x0, x1, [sp, #168]
    bl SYM(out_bytes)
38: ADDR x0, told_s_nl
    bl told_put_c
39: add x19, x19, #JV_SIZE
    sub x20, x20, #1
    b 31b

50: // subcommands: array of objects
    add x0, sp, #80
    ADDR x1, told_k_subcommands
    mov x2, #11
    bl SYM(jsonv_get)
    cbz x0, 80f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_ARRAY
    b.ne 80f
    ldp x19, x20, [x0, #JV_A]
    cbz x20, 80f
    ADDR x0, told_s_subs_h
    bl told_put_c
51: cbz x20, 80f
    ldr x9, [x19, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.ne 59f
    ADDR x0, told_s_indent4
    bl told_put_c
    mov x0, x19
    ADDR x1, told_k_name
    add x2, sp, #136
    bl told_jv_str
    ldp x0, x1, [sp, #136]
    mov x2, #22
    bl told_put_padded
    ADDR x0, told_s_sp
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x19
    ADDR x1, told_k_summary
    add x2, sp, #152
    bl told_jv_str
    cbz x0, 52f
    ldp x0, x1, [sp, #152]
    bl SYM(out_bytes)
52: ADDR x0, told_s_nl
    bl told_put_c
59: add x19, x19, #JV_SIZE
    sub x20, x20, #1
    b 51b

80: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// told_resolve_cmd(x0=raw_p, x1=raw_n) -> 0..100 canonical index, -1 empty, -2 unknown
told_resolve_cmd:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..143]  STR words[5] (80 bytes: up to 4 words + overflow flag)
    // [sp, #144..223] char joined[80]
    mov x19, x0                     // cur
    add x20, x0, x1                 // end
    mov x21, #0                     // nwords

1:  mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
    cmp x19, x20
    b.hs 10f
    mov x22, x19                    // word start
2:  cmp x19, x20
    b.hs 3f
    mov x0, x19
    mov x1, x20
    bl SYM(white)
    cbnz x0, 3f
    add x19, x19, #1
    b 2b
3:  cmp x21, #5
    b.hs 4f
    add x9, sp, #64
    add x9, x9, x21, lsl #4
    sub x10, x19, x22
    stp x22, x10, [x9]
4:  add x21, x21, #1
    b 1b

10: // Empty check
    cbz x21, 91f
    // Strip leading "br" if present
    mov x22, #0                     // start_idx
    ldp x0, x1, [sp, #64]
    ADDR x2, told_a_br
    bl SYM(text_is)
    cbz x0, 11f
    mov x22, #1
    sub x21, x21, #1
    cbz x21, 91f                    // "br" alone -> empty!

11: cmp x21, #3
    b.hi 92f                        // > 3 segments -> unknown

    // Canonicalize seg 0 aliases
    add x23, sp, #64
    add x23, x23, x22, lsl #4       // &words[start_idx]
    ldp x0, x1, [x23]
    ADDR x2, told_a_comment
    bl SYM(text_is)
    cbz x0, 12f
    ADDR x9, told_a_comments
    mov x10, #8
    stp x9, x10, [x23]
    b 20f
12: ldp x0, x1, [x23]
    ADDR x2, told_a_completion
    bl SYM(text_is)
    cbz x0, 13f
    ADDR x9, told_a_completions
    mov x10, #11
    stp x9, x10, [x23]
    b 20f
13: ldp x0, x1, [x23]
    ADDR x2, told_a_coord
    bl SYM(text_is)
    cbz x0, 14f
    ADDR x9, told_a_coordination
    mov x10, #12
    stp x9, x10, [x23]
    b 20f
14: ldp x0, x1, [x23]
    ADDR x2, told_a_robot_u
    bl SYM(text_is)
    cbz x0, 15f
    ADDR x9, told_a_robot_d
    mov x10, #10
    stp x9, x10, [x23]
    b 20f
15: ldp x0, x1, [x23]
    ADDR x2, told_a_schedule
    bl SYM(text_is)
    cbz x0, 20f
    ADDR x9, told_a_scheduler
    mov x10, #9
    stp x9, x10, [x23]

20: // Canonicalize seg 1 aliases when nwords >= 2
    cmp x21, #2
    b.lo 30f
    add x24, x23, #16               // &words[start_idx + 1]
    ldp x0, x1, [x23]
    ADDR x2, told_a_config
    bl SYM(text_is)
    cbz x0, 21f
    ldp x0, x1, [x24]
    ADDR x2, told_a_unset
    bl SYM(text_is)
    cbz x0, 30f
    ADDR x9, told_a_delete
    mov x10, #6
    stp x9, x10, [x24]
    b 30f
21: ldp x0, x1, [x23]
    ADDR x2, told_a_dep
    bl SYM(text_is)
    cbz x0, 22f
    ldp x0, x1, [x24]
    ADDR x2, told_a_rm
    bl SYM(text_is)
    cbz x0, 30f
    ADDR x9, told_a_remove
    mov x10, #6
    stp x9, x10, [x24]
    b 30f
22: ldp x0, x1, [x23]
    ADDR x2, told_a_doctor
    bl SYM(text_is)
    cbz x0, 30f
    ldp x0, x1, [x24]
    ADDR x2, told_a_robot_u
    bl SYM(text_is)
    cbz x0, 30f
    ADDR x9, told_a_robot_d
    mov x10, #10
    stp x9, x10, [x24]

30: // Join segments with single space into [sp, #144] (max 78 bytes)
    add x9, sp, #144                // dst
    mov x10, #0                     // total
    mov x11, #0                     // i
31: cmp x11, x21
    b.hs 35f
    cbz x11, 32f
    cmp x10, #78
    b.hs 92f
    mov w12, #' '
    strb w12, [x9, x10]
    add x10, x10, #1
32: add x12, x23, x11, lsl #4
    ldp x13, x14, [x12]             // wp, wn
    add x15, x10, x14
    cmp x15, #78
    b.hi 92f
    mov x15, #0
33: cmp x15, x14
    b.hs 34f
    ldrb w12, [x13, x15]
    strb w12, [x9, x10]
    add x10, x10, #1
    add x15, x15, #1
    b 33b
34: add x11, x11, #1
    b 31b
35: strb wzr, [x9, x10]

    // Lookup in told_cap_names
    ADDR x19, told_cap_names
    mov x20, #0
40: ldr x1, [x19, x20, lsl #3]
    cbz x1, 92f
    add x0, sp, #144
    bl SYM(c_equal)
    cbnz x0, 41f
    add x20, x20, #1
    b 40b
41: mov x0, x20
    b 99f

91: mov x0, #-1                     // empty
    b 99f
92: mov x0, #-2                     // unknown
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// ============================================================================
// FN(cmd_capabilities)(void) -> exit status or NOT_MINE
// ============================================================================
FN(cmd_capabilities)
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..95]   LINE (32)
    // [sp, #96..111]  STR s1
    // [sp, #112..127] STR s2
    bl SYM(line_cmd_id)
    cmp x0, #CMD_CAPABILITIES
    b.ne 97f
    mov x0, #CMD_CAPABILITIES
    add x1, sp, #64
    bl SYM(line_command)
    cbnz x0, 97f
    ldr w9, [sp, #(64 + L_NWORDS)]
    cbnz w9, 97f
    add x0, sp, #64
    mov w1, #OPT_JSONL
    bl SYM(line_flag)
    cbnz x0, 97f

    // Output mode from CTX_FLAGS (already resolved by line_read + format_flags)
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_FLAGS]
    tst x19, #F_JSON
    b.ne 10f
    tst x19, #F_QUIET
    b.ne 80f                        // quiet text mode -> exit 0 BEFORE validating --command!

10: add x0, sp, #64
    mov w1, #OPT_COMMAND
    bl SYM(line_value)
    mov x20, x0                     // raw --command C string, or 0
    cbnz x20, 20f

    // Base capabilities (no --command)
    tst x19, #F_JSON
    b.eq 15f
    mov x0, #PAGE_CAP_JSON
    add x1, sp, #96
    bl told_page
    ldp x0, x1, [sp, #96]
    sub x1, x1, #1                  // strip trailing \n
    bl SYM(out_bytes)
    ADDR x0, told_s_close_obj
    mov x1, #2
    bl SYM(out_bytes)
    b 80f

15: mov x0, #PAGE_CAP_PFX
    add x1, sp, #96
    bl told_page
    ldp x0, x1, [sp, #96]
    bl SYM(out_bytes)
    mov x0, #PAGE_CAP_SFX
    add x1, sp, #96
    bl told_page
    ldp x0, x1, [sp, #96]
    bl SYM(out_bytes)
    b 80f

20: // --command <raw>
    mov x0, x20
    bl SYM(c_length)
    mov x21, x0                     // raw_n
    mov x0, x20
    mov x1, x21
    bl told_resolve_cmd
    mov x22, x0                     // idx or -1/-2
    cmn x22, #1
    b.eq 60f
    cmn x22, #2
    b.eq 61f

    // Unpack detail JSON page (strip trailing \n)
    add x0, x22, #PAGE_CAP_DET0
    add x1, sp, #112
    bl told_page
    ldr x9, [sp, #120]
    sub x9, x9, #1
    str x9, [sp, #120]

    tst x19, #F_JSON
    b.eq 25f
    mov x0, #PAGE_CAP_JSON
    add x1, sp, #96
    bl told_page
    ldp x0, x1, [sp, #96]
    sub x1, x1, #1
    bl SYM(out_bytes)
    ADDR x0, told_s_cmd_det_j
    mov x1, #18
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #112]
    bl SYM(out_bytes)
    ADDR x0, told_s_close_obj
    mov x1, #2
    bl SYM(out_bytes)
    b 80f

25: // Text with command detail
    mov x0, #PAGE_CAP_PFX
    add x1, sp, #96
    bl told_page
    ldp x0, x1, [sp, #96]
    bl SYM(out_bytes)
    ADDR x0, told_s_cmd_det_t
    mov x1, #16
    bl SYM(out_bytes)
    mov x0, x20
    mov x1, x21
    bl SYM(out_bytes)
    ADDR x0, told_s_nl
    mov x1, #1
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #112]
    bl told_render_detail_text
    cbnz x0, 97f
    ADDR x0, told_s_nl
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, #PAGE_CAP_SFX
    add x1, sp, #96
    bl told_page
    ldp x0, x1, [sp, #96]
    bl SYM(out_bytes)
    b 80f

60: // Empty command path validation error
    ADDR x0, told_f_command
    ADDR x1, told_e_empty
    mov x2, #28
    bl SYM(error_validation)
    b 99f

61: // Unknown command path validation error: "unknown command path '<raw>'. Try one of: ..."
    ADDR x0, told_e_unk2
    bl SYM(c_length)
    mov x23, x0                     // unk2_len
    add x0, x21, x23
    add x0, x0, #32
    bl SYM(arena_alloc)
    mov x24, x0                     // buf
    // Copy told_e_unk1 (22 bytes)
    ADDR x9, told_e_unk1
    mov x10, #0
611: ldrb w11, [x9, x10]
    cbz w11, 612f
    strb w11, [x24, x10]
    add x10, x10, #1
    b 611b
612: // Copy raw (x20, x21)
    mov x12, #0
613: cmp x12, x21
    b.hs 614f
    ldrb w11, [x20, x12]
    strb w11, [x24, x10]
    add x10, x10, #1
    add x12, x12, #1
    b 613b
614: // Copy told_e_unk2 (x23 bytes)
    ADDR x9, told_e_unk2
    mov x12, #0
615: cmp x12, x23
    b.hs 616f
    ldrb w11, [x9, x12]
    strb w11, [x24, x10]
    add x10, x10, #1
    add x12, x12, #1
    b 615b
616: ADDR x0, told_f_command
    mov x1, x24
    mov x2, x10
    bl SYM(error_validation)
    b 99f

80: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret
END(cmd_capabilities)

// ============================================================================
// FN(cmd_robot_docs)(void) -> exit status or NOT_MINE
// ============================================================================
FN(cmd_robot_docs)
    sub sp, sp, #112
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..63] LINE (32)
    // [sp, #64..79] STR guide
    bl SYM(line_cmd_id)
    cmp x0, #CMD_ROBOT_DOCS_GUIDE
    b.ne 97f
    mov x0, #CMD_ROBOT_DOCS_GUIDE
    add x1, sp, #32
    bl SYM(line_command)
    cbnz x0, 97f
    ldr w9, [sp, #(32 + L_NWORDS)]
    cbnz w9, 97f
    add x0, sp, #32
    mov w1, #OPT_JSONL
    bl SYM(line_flag)
    cbnz x0, 97f

    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_FLAGS]
    tst x19, #F_JSON
    b.ne 10f
    tst x19, #F_QUIET
    b.ne 80f

10: mov x0, #PAGE_RDOCS_TXT
    add x1, sp, #64
    bl told_page
    tst x19, #F_JSON
    b.eq 20f

    // Build robot-docs guide JSON from packed guide text
    ldp x9, x10, [sp, #64]
    mov x20, #0                     // line_count
11: cbz x10, 12f
    ldrb w11, [x9], #1
    cmp w11, #10
    cinc x20, x20, eq
    sub x10, x10, #1
    b 11b
12: ADDR x0, told_s_rdocs_jhead
    bl told_put_c
    mov x0, x20
    bl SYM(out_u64)
    ADDR x0, told_s_rdocs_jmid
    bl told_put_c
    ldp x0, x1, [sp, #64]
    bl SYM(out_quoted)
    ADDR x0, told_s_rdocs_jtail
    bl told_put_c
    b 80f

20: ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
80: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #112
    ret
END(cmd_robot_docs)

// ============================================================================
// FN(cmd_completions)(void) -> exit status or NOT_MINE
// ============================================================================
FN(cmd_completions)
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]   LINE (32)
    // [sp, #80..95]   STR script
    // [sp, #96..111]  STR os_err
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMPLETIONS
    b.ne 97f
    mov x0, #CMD_COMPLETIONS
    add x1, sp, #48
    bl SYM(line_command)
    cbnz x0, 97f

    // Completions never converts output to TOON
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]

    add x0, sp, #48
    mov w1, #OPT_JSONL
    bl SYM(line_flag)
    cbnz x0, 97f
    ldr w9, [sp, #(48 + L_NWORDS)]
    cmp w9, #1
    b.ne 97f

    ldr x9, [sp, #(48 + L_WORDS)]
    ldr x19, [x9]                   // shell C string

    mov x20, #0
    mov x0, x19
    ADDR x1, told_sh_bash
    bl SYM(c_equal)
    cbnz x0, 10f
    mov x20, #1
    mov x0, x19
    ADDR x1, told_sh_zsh
    bl SYM(c_equal)
    cbnz x0, 10f
    mov x20, #2
    mov x0, x19
    ADDR x1, told_sh_fish
    bl SYM(c_equal)
    cbnz x0, 10f
    mov x20, #3
    mov x0, x19
    ADDR x1, told_sh_powershell
    bl SYM(c_equal)
    cbnz x0, 10f
    mov x0, x19
    ADDR x1, told_sh_pwsh
    bl SYM(c_equal)
    cbnz x0, 10f
    mov x20, #4
    mov x0, x19
    ADDR x1, told_sh_elvish
    bl SYM(c_equal)
    cbz x0, 97f

10: add x0, x20, #PAGE_COMP_BASE
    add x1, sp, #80
    bl told_page

    add x0, sp, #48
    mov w1, #OPT_OUTPUT
    bl SYM(line_value)
    mov x21, x0                     // output_path C string, or 0
    cbnz x21, 20f

    ldp x0, x1, [sp, #80]
    bl SYM(out_bytes)
    b 80f

20: // Write script to output_path (O_WRONLY | O_CREAT | O_TRUNC, 0666)
    mov x0, x21
    NUMBER w1, (O_WRONLY | O_CREAT | O_TRUNC)
    mov x2, #0666
    bl SYM(sys_open)
    tbnz x0, #63, 30f
    mov x22, x0                     // fd
    ldp x1, x2, [sp, #80]
    bl SYM(write_all)
    mov x19, x0                     // write_all result
    mov x0, x22
    bl SYM(sys_close)
    mov x0, x19
    tbnz x0, #63, 30f

    // Emit "Generated <label> completions to <path>\n" to stderr (CTX_NOTE)
    ADDR x0, told_s_gen1
    bl told_put_c
    ADDR x9, told_comp_labels
    ldr x0, [x9, x20, lsl #3]
    bl told_put_c
    ADDR x0, told_s_gen2
    bl told_put_c
    mov x0, x21
    bl told_put_c
    ADDR x0, told_s_nl
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, #0
    bl SYM(out_as_note)
    b 80f

30: // I/O error via errors.S
    add x1, sp, #96
    bl SYM(error_os)
    cmn x0, #1
    b.eq 97f
    ldp x0, x1, [sp, #96]
    bl SYM(error_io)
    b 99f

80: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret
END(cmd_completions)

NOTE_STACK
