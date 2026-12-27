// cmd_upgrade.S (arm64): `br upgrade` (check, dry-run, version, force; cli/commands/upgrade.rs).
// Translated to x86-64 by br/tools/a2x.py.
// Probes GitHub Releases API via curl (spawn.S::run_program). If curl fails (offline/proxy),
// emits br's exact IO_ERROR with context {"operation":"upgrade","reason":...} (exit 8).
// If curl succeeds (live network), returns NOT_MINE before writing or replacing any binary.
#include "asm.h"
#include "layout.h"
#include "line.h"

RODATA
upg_curl:           .asciz "curl"
upg_flag_sS:        .asciz "-sS"
upg_flag_H:         .asciz "-H"
upg_ua:             .asciz "User-Agent: br-cli"

upg_url_latest:     .asciz "https://api.github.com/repos/Dicklesworthstone/beads_rust/releases/latest"
upg_url_list:       .asciz "https://api.github.com/repos/Dicklesworthstone/beads_rust/releases?per_page=100"
upg_url_tag_pfx:    .asciz "https://api.github.com/repos/Dicklesworthstone/beads_rust/releases/tags/v"

TEXT_LIT upg_banner, "Checking for updates...\nCurrent version: 0.7.6\n"
upg_ec_io:          .asciz "IO_ERROR"
upg_k_operation:    .asciz "operation"
upg_k_reason:       .asciz "reason"
TEXT_LIT upg_v_op,  "\"upgrade\""
TEXT_LIT upg_msg_p, "Upgrade failed: "
TEXT_LIT upg_tr_1,  "TransportError: error sending request for url ("
TEXT_LIT upg_tr_2,  ")"

TEXT

upg_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

upg_memcpy:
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

// int64_t cmd_upgrade(void) -> exit status or NOT_MINE
FN(cmd_upgrade)
    sub sp, sp, #288
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..111]  LINE (32B)
    // [sp, #112..127] url STR
    // [sp, #128..143] reason STR
    // [sp, #144..159] reason_json STR
    // [sp, #160..191] ctx_vals STR[2] (32B)
    // [sp, #192..207] ctx_keys char*[2] (16B)
    // [sp, #208..223] ctx_obj STR
    // [sp, #224..255] msg_parts STR[2] (32B)

    mov x0, #CMD_UPGRADE
    add x1, sp, #80
    bl SYM(line_command)
    cbnz x0, 97f

    ldr w9, [sp, #(80 + L_NWORDS)]
    cbnz w9, 97f

    // Read command options: --check, --dry-run, --version, --quiet
    add x0, sp, #80
    mov w1, #OPT_CHECK
    bl SYM(line_flag)
    cmp x0, #0
    cset x19, ne                    // is_check

    add x0, sp, #80
    mov w1, #OPT_DRY_RUN
    bl SYM(line_flag)
    cmp x0, #0
    cset x20, ne                    // is_dry

    add x0, sp, #80
    mov w1, #OPT_VERSION
    bl SYM(line_value)
    mov x21, x0                     // ver_cstr_or_0

    add x0, sp, #80
    mov w1, #OPT_QUIET
    bl SYM(line_flag)
    cmp x0, #0
    cset x22, ne                    // is_quiet

    bl SYM(error_is_json)
    mov x23, x0                     // is_json

    // If plain interactive upgrade (not check/dry/json/quiet), ensure not Rich TTY
    orr x9, x19, x20
    orr x9, x9, x22
    orr x9, x9, x23
    cbnz x9, 1f
    bl SYM(rich_mode)
    tbnz x0, #63, 97f
    cbnz x0, 97f

1:  // Select target URL
    orr x9, x19, x20
    cbz x9, 2f
    ADDR x0, upg_url_latest
    bl upg_c_len
    ADDR x9, upg_url_latest
    stp x9, x0, [sp, #112]
    b 5f

2:  cbz x21, 4f
    // Strip optional leading 'v' or 'V'
    ldrb w9, [x21]
    cbz w9, 97f
    cmp w9, #'v'
    b.eq 21f
    cmp w9, #'V'
    b.ne 22f
21: add x21, x21, #1
    ldrb w9, [x21]
    cbz w9, 97f
22: mov x0, x21
    bl upg_c_len
    mov x24, x0                     // ver_len
    ADDR x0, upg_url_tag_pfx
    bl upg_c_len
    mov x25, x0                     // pfx_len
    add x0, x25, x24
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x26, x0
    add x9, x25, x24
    stp x26, x9, [sp, #112]
    ADDR x1, upg_url_tag_pfx
    mov x2, x25
    bl upg_memcpy
    add x0, x26, x25
    mov x1, x21
    mov x2, x24
    bl upg_memcpy
    b 5f

4:  ADDR x0, upg_url_list
    bl upg_c_len
    ADDR x9, upg_url_list
    stp x9, x0, [sp, #112]

5:  // Probe URL with curl via spawn.S::run_program (same pattern as cmd_version.S)
    mov x0, #48                     // argv[6]
    bl SYM(arena_alloc)
    mov x24, x0
    ADDR x9, upg_curl
    str x9, [x24, #0]
    ADDR x9, upg_flag_sS
    str x9, [x24, #8]
    ADDR x9, upg_flag_H
    str x9, [x24, #16]
    ADDR x9, upg_ua
    str x9, [x24, #24]
    ldr x9, [sp, #112]              // url cstr
    str x9, [x24, #32]
    str xzr, [x24, #40]

    mov x0, #RUN_SIZE
    bl SYM(arena_alloc)
    mov x25, x0
    ADDR x9, upg_curl
    str x9, [x25, #RUN_NAME]
    str x24, [x25, #RUN_ARGV]
    mov w9, #RUN_NOTHING
    str w9, [x25, #RUN_IN]
    mov w9, #RUN_NOTHING
    str w9, [x25, #RUN_OUT]
    mov w9, #RUN_NOTHING
    str w9, [x25, #RUN_ERR]
    mov x9, #15000                  // 15s limit
    str x9, [x25, #RUN_LIMIT]
    mov x0, x25
    bl SYM(run_program)
    tbnz x0, #63, 97f
    cbnz x0, 10f                    // failed to spawn or timeout -> transport error
    ldr x9, [x25, #RUN_STATUS]
    cbz x9, 97f                     // curl succeeded (live network) -> NOT_MINE!

10: // Curl failed (offline / transport failure)
    // Print plain-text banner first if !check && !dry && !json && !quiet
    orr x9, x19, x20
    orr x9, x9, x22
    orr x9, x9, x23
    cbnz x9, 11f
    ADDR x0, upg_banner
    mov x1, #upg_banner_len
    bl SYM(out_bytes)

11: // Build reason = "TransportError: error sending request for url (<url>)"
    ldr x24, [sp, #120]             // url_len
    mov x9, #upg_tr_1_len
    mov x10, #upg_tr_2_len
    add x0, x24, x9
    add x0, x0, x10
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x25, x0
    mov x9, #upg_tr_1_len
    mov x10, #upg_tr_2_len
    add x11, x24, x9
    add x11, x11, x10
    stp x25, x11, [sp, #128]
    ADDR x1, upg_tr_1
    mov x2, #upg_tr_1_len
    bl upg_memcpy
    mov x9, #upg_tr_1_len
    add x0, x25, x9
    ldr x1, [sp, #112]
    mov x2, x24
    bl upg_memcpy
    mov x9, #upg_tr_1_len
    add x0, x25, x9
    add x0, x0, x24
    ADDR x1, upg_tr_2
    mov x2, #upg_tr_2_len
    bl upg_memcpy

    // Build context JSON: {"operation":"upgrade","reason":<jstr(reason)>}
    ldp x0, x1, [sp, #128]
    add x2, sp, #144
    bl SYM(err_jtext)

    ADDR x9, upg_k_operation
    ADDR x10, upg_k_reason
    stp x9, x10, [sp, #192]
    ADDR x9, upg_v_op
    mov x10, #upg_v_op_len
    stp x9, x10, [sp, #160]
    ldp x9, x10, [sp, #144]
    stp x9, x10, [sp, #176]

    add x0, sp, #192
    add x1, sp, #160
    mov x2, #2
    add x3, sp, #208
    bl SYM(err_ctx_object)

    // msg_parts = ["Upgrade failed: ", reason]
    ADDR x9, upg_msg_p
    mov x10, #upg_msg_p_len
    stp x9, x10, [sp, #224]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [sp, #240]

    ADDR x0, upg_ec_io
    add x1, sp, #224
    mov x2, #2
    mov x3, #0
    add x4, sp, #208
    bl SYM(error_put)
    b 99f

97: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #288
    ret
END(cmd_upgrade)

NOTE_STACK
