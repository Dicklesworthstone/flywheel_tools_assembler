// cmd_upgrade.S (arm64): `br upgrade` (--check, --dry-run, --version, --force, --json, -q).
// Translated to x86-64 by br/tools/a2x.py.
// Queries THIS repository's GitHub Releases (Dicklesworthstone/flywheel_tools_assembler) via curl
// (spawn.S::run_program), compares versions, verifies SHA-256 against <archive>.sha256, extracts
// `br` from .tar.gz or .zip in-process (pure RFC 1951/1952 DEFLATE+gzip+tar/zip, zero external
// archiver spawns), and atomically replaces the running executable via file_put_mode.
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "sysdef.h"
#include "panel.h"

#define UPG_CUR_VER "0.7.6"
#define UPG_CURL_WORDS 26           // with room for the header, the token, the address and the end

#ifdef BR_FOR_X64
#ifdef OS_MAC
#define UPG_TARGET "darwin_amd64"
#else
#define UPG_TARGET "linux_amd64"
#endif
#else
#ifdef OS_MAC
#define UPG_TARGET "darwin_arm64"
#else
#define UPG_TARGET "linux_arm64"
#endif
#endif

// JSONV constants (matching jsonv.S)
#define JV_STR    5
#define JV_ARRAY  6
#define JV_OBJECT 7
#define JV_KIND   0
#define JV_A      8
#define JV_B      16
#define JV_SIZE   24

// Simple arena string builder (24 bytes)
#define USB_PTR   0
#define USB_LEN   8
#define USB_CAP   16
#define USB_SIZE  24

// Parsed GitHub release (32 bytes)
#define REL_VER_P   0
#define REL_VER_N   8
#define REL_ASSETS  16              // const JSONV * (JV_ARRAY)
#define REL_TAG_P   24              // raw tag_name STR? unused; keep 32B aligned
#define REL_SIZE    32

// Parsed semver (32 bytes)
#define SV_MAJ      0
#define SV_MIN      8
#define SV_PAT      16
#define SV_PRE      24              // 1 if prerelease suffix (-...), else 0
#define SV_SIZE     32

// Inflate context (64 bytes)
#define INF_SRC     0
#define INF_SRCLEN  8
#define INF_POS     16
#define INF_BITBUF  24
#define INF_BITCNT  32
#define INF_OUT     40
#define INF_OUTLEN  48
#define INF_OUTCAP  56
#define INF_SIZE    64

// Canonical Huffman table (672 bytes: uint16_t count[16] + uint16_t sym[320])
#define HUFF_COUNT  0
#define HUFF_SYM    32
#define HUFF_SIZE   672

#define S_IFMT      0170000
#define S_IFREG     0100000

RODATA
upg_curl:               .asciz "curl"
upg_flag_sS:            .asciz "-sS"
upg_flag_L:             .asciz "-L"
upg_flag_q:             .asciz "-q"
upg_flag_proto:         .asciz "--proto"
upg_flag_redir:         .asciz "--proto-redir"
upg_val_https:          .asciz "=https"
upg_flag_connect:       .asciz "--connect-timeout"
upg_flag_speed:         .asciz "--speed-limit"
upg_flag_stalls:        .asciz "--speed-time"
upg_val_1:              .asciz "1"
upg_val_30:             .asciz "30"
upg_flag_K:             .asciz "-K"
upg_val_K:              .asciz "-"
upg_flag_H:             .asciz "-H"
upg_flag_w:             .asciz "-w"
upg_val_w:              .asciz "\n%{http_code}"
upg_ua:                 .asciz "User-Agent: br-cli"
upg_accept_api:         .asciz "Accept: application/vnd.github+json"
upg_accept_bin:         .asciz "Accept: application/octet-stream"
upg_auth_line:          .ascii "header = "
    .byte 0x22
    .asciz "Authorization: token "

upg_env_github_token:   .asciz "GITHUB_TOKEN="
upg_env_gh_token:       .asciz "GH_TOKEN="

upg_url_latest:         .asciz "https://api.github.com/repos/Dicklesworthstone/flywheel_tools_assembler/releases/latest"
upg_url_list:           .asciz "https://api.github.com/repos/Dicklesworthstone/flywheel_tools_assembler/releases?per_page=100"
upg_url_tag_pfx:        .asciz "https://api.github.com/repos/Dicklesworthstone/flywheel_tools_assembler/releases/tags/"

TEXT_LIT upg_cur_ver,   UPG_CUR_VER
TEXT_LIT upg_target,    UPG_TARGET
TEXT_LIT upg_bin_name,  "br"
TEXT_LIT upg_na,        "N/A"
TEXT_LIT upg_ext_sha,   ".sha256"
TEXT_LIT upg_ext_mini,  ".minisig"
TEXT_LIT upg_ext_tgz,   ".tar.gz"
TEXT_LIT upg_ext_zip,   ".zip"
TEXT_LIT upg_k_tag,     "tag_name"
TEXT_LIT upg_k_created, "created_at"
TEXT_LIT upg_k_assets,  "assets"
TEXT_LIT upg_k_name,    "name"
TEXT_LIT upg_k_url,     "url"

// Error strings (exact br / self_update 1.3.0 texts)
upg_ec_io:              .asciz "IO_ERROR"
upg_k_operation:        .asciz "operation"
upg_k_reason:           .asciz "reason"
TEXT_LIT upg_v_op,      "\"upgrade\""
TEXT_LIT upg_msg_p,     "Upgrade failed: "
TEXT_LIT upg_tr_1,      "TransportError: error sending request for url ("
TEXT_LIT upg_tr_2,      ")"
TEXT_LIT upg_e_404_1,   "NotFoundError: no resource found at "
TEXT_LIT upg_e_404_2,   " (HTTP 404)"
TEXT_LIT upg_e_unauth1, "UnauthorizedError: request to "
TEXT_LIT upg_e_unauth2, " was not authorized (HTTP "
TEXT_LIT upg_e_rl1,     "RateLimitedError: request to "
TEXT_LIT upg_e_rl2,     " was rate limited (HTTP "
TEXT_LIT upg_e_rl3,     "); set an auth token to raise the limit, or check less often"
TEXT_LIT upg_e_http1,   "HttpStatusError: request to "
TEXT_LIT upg_e_http2,   " failed with status "
TEXT_LIT upg_e_invresp, "ReleaseError: invalid response: "
TEXT_LIT upg_e_miss1,   "ReleaseError: release/asset payload missing `"
TEXT_LIT upg_e_miss2,   "`"
TEXT_LIT upg_e_no_rel,  "No releases found"
TEXT_LIT upg_e_no_arch1,"No release archive found for target `"
TEXT_LIT upg_e_no_arch2,"`"
TEXT_LIT upg_e_no_sha1, "Missing SHA256 checksum asset `"
TEXT_LIT upg_e_no_sha2, ".sha256` for release archive `"
TEXT_LIT upg_e_no_sha3, "`"
TEXT_LIT upg_e_sha_utf8,"checksum asset is not UTF-8"
TEXT_LIT upg_e_sha_ent1,"checksum asset did not contain a SHA256 entry for `"
TEXT_LIT upg_e_sha_ent2,"`"
TEXT_LIT upg_e_sha_mis1,"SHA256 verification failed for "
TEXT_LIT upg_e_sha_mis2,": expected "
TEXT_LIT upg_e_sha_mis3,", got "
TEXT_LIT upg_e_bad_arc, "InternalError: failed to decode release archive"
TEXT_LIT upg_e_no_br,   "InternalError: Could not find the required path in the archive: \"br\""
TEXT_LIT upg_e_exe,     "failed to locate current executable: "
TEXT_LIT upg_e_repl,    "failed to replace executable: "

// Plain text output strings
TEXT_LIT upg_banner,    "Checking for updates...\nCurrent version: 0.7.6\n"
TEXT_LIT upg_p_cur,     "Current version: 0.7.6\nLatest version:  "
TEXT_LIT upg_p_avail,   "\n\n\342\206\221 Update available! Run `br upgrade` to install.\n"
TEXT_LIT upg_p_uptodate,"\n\n\342\234\223 Already up to date\n"
TEXT_LIT upg_p_utd_1nl, "\n\342\234\223 Already up to date\n"
TEXT_LIT upg_p_latest,  "Latest version:  "
TEXT_LIT upg_p_dl1,     "\nDownloading "
TEXT_LIT upg_p_dl2,     "...\n"
TEXT_LIT upg_p_done1,   "\n\342\234\223 Updated br from 0.7.6 to "
TEXT_LIT upg_p_dry1,    "Dry-run mode (no changes will be made)\n\nCurrent version: 0.7.6\nTarget version:  "
TEXT_LIT upg_p_dry2,    "\nWould download:  "
TEXT_LIT upg_p_dry3,    "\nWould install:   "
TEXT_LIT upg_p_yes,     "yes"
TEXT_LIT upg_p_no_utd,  "no (already up to date)"
TEXT_LIT upg_p_dry4,    "\n\nNo changes made.\n"
TEXT_LIT upg_nl,        "\n"

// Pretty JSON fragments (exact serde_json::to_string_pretty 2-space layout)
TEXT_LIT upg_jc_1,      "{\n  \"current_version\": \"0.7.6\",\n  \"latest_version\": "
TEXT_LIT upg_jc_2,      ",\n  \"update_available\": "
TEXT_LIT upg_jc_3,      ",\n  \"download_url\": "
TEXT_LIT upg_j_end,     "\n}\n"
TEXT_LIT upg_j_true,    "true"
TEXT_LIT upg_j_false,   "false"

TEXT_LIT upg_jd_1,      "{\n  \"dry_run\": true,\n  \"current_version\": \"0.7.6\",\n  \"target_version\": "
TEXT_LIT upg_jd_2,      ",\n  \"would_download\": "
TEXT_LIT upg_jd_3,      ",\n  \"would_update\": "

TEXT_LIT upg_ju_1,      "{\n  \"current_version\": \"0.7.6\",\n  \"new_version\": "
TEXT_LIT upg_ju_2_f,    ",\n  \"updated\": false,\n  \"message\": \"Already up to date\"\n}\n"
TEXT_LIT upg_ju_2_t,    ",\n  \"updated\": true,\n  \"message\": "
TEXT_LIT upg_ju_msg_p,  "Updated to "

// Rich TTY panel templates (matching render_*_rich in br_upgrade.rs)
TEXT_LIT upg_rt_check,  "Upgrade Check"
TEXT_LIT upg_rt_dry,    "Upgrade Dry Run"
TEXT_LIT upg_rt_status, "Upgrade Status"
TEXT_LIT upg_rt_done,   "Upgrade Complete"
TEXT_LIT upg_ri_chk,    "Checking for updates (current: 0.7.6)...\n"
TEXT_LIT upg_ri_dl1,    "Downloading "
TEXT_LIT upg_ri_dl2,    "...\n"

upg_rp_chk_avail:
    T_STYLE ST_DIM
    .ascii "Current version:  "
    T_STYLE ST_BOLD
    .ascii UPG_CUR_VER
    T_PLAIN
    .ascii "\n"
    T_STYLE ST_DIM
    .ascii "Latest version:   "
    T_STYLE ST_SUCCESS
    T_ARG 0
    .ascii " \342\234\223 NEW"
    T_PLAIN
    .ascii "\n\n"
    T_STYLE ST_SUCCESS
    .ascii "\342\206\221 Update available! "
    T_PLAIN
    .ascii "Run "
    T_STYLE ST_ACCENT
    .ascii "`br upgrade`"
    T_PLAIN
    .ascii " to install.\n"
    T_END

upg_rp_chk_same:
    T_STYLE ST_DIM
    .ascii "Current version:  "
    T_STYLE ST_BOLD
    .ascii UPG_CUR_VER
    T_PLAIN
    .ascii "\n"
    T_STYLE ST_DIM
    .ascii "Latest version:   "
    T_STYLE ST_BOLD
    T_ARG 0
    T_PLAIN
    .ascii "\n\n"
    T_STYLE ST_SUCCESS
    .ascii "\342\234\223 "
    T_PLAIN
    .ascii "Already up to date\n"
    T_END

upg_rp_dry_yes:
    T_STYLE ST_WARNING
    .ascii "\342\232\241 Dry-run mode "
    T_STYLE ST_DIM
    .ascii "(no changes will be made)\n\nCurrent version:  "
    T_STYLE ST_BOLD
    .ascii UPG_CUR_VER
    T_PLAIN
    .ascii "\n"
    T_STYLE ST_DIM
    .ascii "Target version:   "
    T_STYLE ST_BOLD
    T_ARG 0
    T_PLAIN
    .ascii "\n"
    T_STYLE ST_DIM
    .ascii "Would download:   "
    T_STYLE ST_ACCENT
    T_ARG 2
    T_PLAIN
    .ascii "\n"
    T_STYLE ST_DIM
    .ascii "Would install:    "
    T_STYLE ST_SUCCESS
    .ascii "yes"
    T_PLAIN
    .ascii "\n\n"
    T_STYLE ST_DIM
    .ascii "No changes made."
    T_PLAIN
    .ascii "\n"
    T_END

upg_rp_dry_no:
    T_STYLE ST_WARNING
    .ascii "\342\232\241 Dry-run mode "
    T_STYLE ST_DIM
    .ascii "(no changes will be made)\n\nCurrent version:  "
    T_STYLE ST_BOLD
    .ascii UPG_CUR_VER
    T_PLAIN
    .ascii "\n"
    T_STYLE ST_DIM
    .ascii "Target version:   "
    T_STYLE ST_BOLD
    T_ARG 0
    T_PLAIN
    .ascii "\n"
    T_STYLE ST_DIM
    .ascii "Would download:   "
    T_STYLE ST_ACCENT
    T_ARG 2
    T_PLAIN
    .ascii "\n"
    T_STYLE ST_DIM
    .ascii "Would install:    "
    T_STYLE ST_WARNING
    .ascii "no (already up to date)"
    T_PLAIN
    .ascii "\n\n"
    T_STYLE ST_DIM
    .ascii "No changes made."
    T_PLAIN
    .ascii "\n"
    T_END

upg_rp_done:
    T_STYLE ST_SUCCESS
    .ascii "\342\234\223 Upgraded "
    T_PLAIN
    .ascii "br from "
    T_STYLE ST_DIM
    .ascii UPG_CUR_VER
    T_PLAIN
    .ascii " to "
    T_STYLE ST_SUCCESS
    T_ARG 0
    T_PLAIN
    .ascii "\n"
    T_END

// RFC 1951 DEFLATE static tables
.p2align 1
upg_len_base:
    .hword 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31
    .hword 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
upg_dist_base:
    .hword 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193
    .hword 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577
upg_len_extra:
    .byte 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2
    .byte 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
upg_dist_extra:
    .byte 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6
    .byte 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
upg_cl_order:
    .byte 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15

TEXT

// =========================================================================
// Section 1: Small Utilities & Arena String Builder
// =========================================================================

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

// upg_sb_init(x0=USB*, x1=cap)
upg_sb_init:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    cmp x20, #64
    mov x9, #64
    csel x20, x9, x20, lo
    mov x0, x20
    bl SYM(arena_alloc)
    str x0, [x19, #USB_PTR]
    str xzr, [x19, #USB_LEN]
    str x20, [x19, #USB_CAP]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// upg_sb_put(x0=USB*, x1=ptr, x2=len)
upg_sb_put:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    cbz x2, 9f
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x9, [x19, #USB_LEN]
    ldr x10, [x19, #USB_CAP]
    add x11, x9, x21
    add x11, x11, #1                // room for NUL
    cmp x11, x10
    b.ls 2f
    lsl x10, x10, #1
    cmp x10, x11
    csel x10, x11, x10, lo
    mov x0, x10
    bl SYM(arena_alloc)
    ldr x1, [x19, #USB_PTR]
    ldr x2, [x19, #USB_LEN]
    str x0, [x19, #USB_PTR]
    ldr x9, [x19, #USB_LEN]
    add x11, x9, x21
    add x11, x11, #1
    ldr x10, [x19, #USB_CAP]
    lsl x10, x10, #1
    cmp x10, x11
    csel x10, x11, x10, lo
    str x10, [x19, #USB_CAP]
    bl upg_memcpy
2:  ldr x0, [x19, #USB_PTR]
    ldr x9, [x19, #USB_LEN]
    add x0, x0, x9
    mov x1, x20
    mov x2, x21
    bl upg_memcpy
    ldr x9, [x19, #USB_LEN]
    add x9, x9, x21
    str x9, [x19, #USB_LEN]
    ldr x0, [x19, #USB_PTR]
    strb wzr, [x0, x9]
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// upg_sb_u64(x0=USB*, x1=val)
upg_sb_u64:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x9, sp, #60
    mov x10, #0
    mov x11, #10
    cbnz x1, 1f
    mov w12, #'0'
    sub x9, x9, #1
    strb w12, [x9]
    mov x10, #1
    b 2f
1:  cbz x1, 2f
    udiv x12, x1, x11
    msub x13, x12, x11, x1
    add w13, w13, #'0'
    sub x9, x9, #1
    strb w13, [x9]
    add x10, x10, #1
    mov x1, x12
    b 1b
2:  mov x0, x19
    mov x1, x9
    mov x2, x10
    bl upg_sb_put
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// upg_cstr_dup(x0=p, x1=n) -> x0 NUL-terminated copy in arena
upg_cstr_dup:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov x21, x0
    mov x1, x19
    mov x2, x20
    bl upg_memcpy
    strb wzr, [x21, x20]
    mov x0, x21
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// upg_streq(x0=a_p, x1=a_n, x2=b_p, x3=b_n) -> 1 equal else 0
upg_streq:
    cmp x1, x3
    b.ne 0f
    cbz x1, 1f
2:  ldrb w9, [x0], #1
    ldrb w10, [x2], #1
    cmp w9, w10
    b.ne 0f
    subs x1, x1, #1
    b.ne 2b
1:  mov x0, #1
    ret
0:  mov x0, #0
    ret

// upg_streq_ci(x0=a_p, x1=a_n, x2=b_p, x3=b_n) -> 1 ASCII case-insensitive equal else 0
upg_streq_ci:
    cmp x1, x3
    b.ne 0f
    cbz x1, 1f
2:  ldrb w9, [x0], #1
    ldrb w10, [x2], #1
    sub w11, w9, #'A'
    cmp w11, #26
    b.hs 3f
    add w9, w9, #32
3:  sub w11, w10, #'A'
    cmp w11, #26
    b.hs 4f
    add w10, w10, #32
4:  cmp w9, w10
    b.ne 0f
    subs x1, x1, #1
    b.ne 2b
1:  mov x0, #1
    ret
0:  mov x0, #0
    ret

// upg_ends_ci(x0=s_p, x1=s_n, x2=suf_p, x3=suf_n) -> 1 if s ends with suf (ASCII CI)
upg_ends_ci:
    cmp x1, x3
    b.lo 0f
    sub x9, x1, x3
    add x0, x0, x9
    mov x1, x3
    b upg_streq_ci
0:  mov x0, #0
    ret

// upg_contains(x0=hay_p, x1=hay_n, x2=ndl_p, x3=ndl_n) -> 1 if ndl in hay else 0
upg_contains:
    cbz x3, 1f
    cmp x1, x3
    b.lo 0f
    sub x9, x1, x3                  // max start offset
    mov x10, #0
2:  mov x11, #0
3:  add x12, x10, x11
    ldrb w13, [x0, x12]
    ldrb w14, [x2, x11]
    cmp w13, w14
    b.ne 4f
    add x11, x11, #1
    cmp x11, x3
    b.lo 3b
1:  mov x0, #1
    ret
4:  add x10, x10, #1
    cmp x10, x9
    b.ls 2b
0:  mov x0, #0
    ret

// upg_is_archive_asset_name(x0=p, x1=n) -> 1 if .tar.gz or .zip (and not .sha256/.minisig)
upg_is_archive_asset_name:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, upg_ext_sha
    mov x3, #upg_ext_sha_len
    bl upg_ends_ci
    cbnz x0, 0f
    mov x0, x19
    mov x1, x20
    ADDR x2, upg_ext_mini
    mov x3, #upg_ext_mini_len
    bl upg_ends_ci
    cbnz x0, 0f
    mov x0, x19
    mov x1, x20
    ADDR x2, upg_ext_tgz
    mov x3, #upg_ext_tgz_len
    bl upg_ends_ci
    cbnz x0, 1f
    mov x0, x19
    mov x1, x20
    ADDR x2, upg_ext_zip
    mov x3, #upg_ext_zip_len
    bl upg_ends_ci
    b 9f
1:  mov x0, #1
    b 9f
0:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// upg_auth_token(x0=STR* out) -> 1 if non-empty trimmed GITHUB_TOKEN or GH_TOKEN found, else 0
upg_auth_token:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    stp xzr, xzr, [x19]
    ADDR x0, upg_env_github_token
    bl SYM(env_find)
    cbnz x0, 1f
    ADDR x0, upg_env_gh_token
    bl SYM(env_find)
    cbz x0, 0f
1:  // Trim leading ASCII whitespace
    mov x9, x0
11: ldrb w10, [x9]
    cbz w10, 0f
    cmp w10, #' '
    b.eq 12f
    cmp w10, #'\t'
    b.eq 12f
    cmp w10, #'\n'
    b.eq 12f
    cmp w10, #'\r'
    b.ne 13f
12: add x9, x9, #1
    b 11b
13: mov x0, x9
    bl upg_c_len
    mov x10, x0
14: cbz x10, 0f
    sub x11, x10, #1
    ldrb w12, [x9, x11]
    cmp w12, #' '
    b.eq 15f
    cmp w12, #'\t'
    b.eq 15f
    cmp w12, #'\n'
    b.eq 15f
    cmp w12, #'\r'
    b.ne 16f
15: mov x10, x11
    b 14b
16: stp x9, x10, [x19]
    mov x0, #1
    b 9f
0:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// =========================================================================
// Section 2: Error Helpers (IO_ERROR exit 8 with {"operation":"upgrade","reason":...})
// =========================================================================

// upg_emit_err(x0=reason_p, x1=reason_n) -> exit code (8)
upg_emit_err:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]   reason_json STR
    // [sp, #48..79]   ctx_vals STR[2]
    // [sp, #80..95]   ctx_keys char*[2]
    // [sp, #96..111]  ctx_obj STR
    // [sp, #112..143] msg_parts STR[2]
    mov x19, x0
    mov x20, x1
    add x2, sp, #32
    bl SYM(err_jtext)

    ADDR x9, upg_k_operation
    ADDR x10, upg_k_reason
    stp x9, x10, [sp, #80]
    ADDR x9, upg_v_op
    mov x10, #upg_v_op_len
    stp x9, x10, [sp, #48]
    ldp x9, x10, [sp, #32]
    stp x9, x10, [sp, #64]

    add x0, sp, #80
    add x1, sp, #48
    mov x2, #2
    add x3, sp, #96
    bl SYM(err_ctx_object)

    ADDR x9, upg_msg_p
    mov x10, #upg_msg_p_len
    stp x9, x10, [sp, #112]
    stp x19, x20, [sp, #128]

    ADDR x0, upg_ec_io
    add x1, sp, #112
    mov x2, #2
    mov x3, #0
    add x4, sp, #96
    bl SYM(error_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// upg_emit_transport_err(x0=url_p, x1=url_n) -> exit code (8)
upg_emit_transport_err:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, sp, #32
    add x1, x20, #64
    bl upg_sb_init
    add x0, sp, #32
    ADDR x1, upg_tr_1
    mov x2, #upg_tr_1_len
    bl upg_sb_put
    add x0, sp, #32
    mov x1, x19
    mov x2, x20
    bl upg_sb_put
    add x0, sp, #32
    ADDR x1, upg_tr_2
    mov x2, #upg_tr_2_len
    bl upg_sb_put
    ldp x0, x1, [sp, #32]
    bl upg_emit_err
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// upg_emit_http_err(x0=url_p, x1=url_n, x2=status_code) -> exit code (8)
upg_emit_http_err:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x0, sp, #48
    add x1, x20, #128
    bl upg_sb_init

    cmp x21, #404
    b.ne 1f
    add x0, sp, #48
    ADDR x1, upg_e_404_1
    mov x2, #upg_e_404_1_len
    bl upg_sb_put
    add x0, sp, #48
    mov x1, x19
    mov x2, x20
    bl upg_sb_put
    add x0, sp, #48
    ADDR x1, upg_e_404_2
    mov x2, #upg_e_404_2_len
    bl upg_sb_put
    b 8f

1:  cmp x21, #401
    b.eq 11f
    cmp x21, #403
    b.ne 2f
11: add x0, sp, #48
    ADDR x1, upg_e_unauth1
    mov x2, #upg_e_unauth1_len
    bl upg_sb_put
    add x0, sp, #48
    mov x1, x19
    mov x2, x20
    bl upg_sb_put
    add x0, sp, #48
    ADDR x1, upg_e_unauth2
    mov x2, #upg_e_unauth2_len
    bl upg_sb_put
    add x0, sp, #48
    mov x1, x21
    bl upg_sb_u64
    add x0, sp, #48
    ADDR x1, upg_tr_2
    mov x2, #upg_tr_2_len
    bl upg_sb_put
    b 8f

2:  cmp x21, #429
    b.ne 3f
    add x0, sp, #48
    ADDR x1, upg_e_rl1
    mov x2, #upg_e_rl1_len
    bl upg_sb_put
    add x0, sp, #48
    mov x1, x19
    mov x2, x20
    bl upg_sb_put
    add x0, sp, #48
    ADDR x1, upg_e_rl2
    mov x2, #upg_e_rl2_len
    bl upg_sb_put
    add x0, sp, #48
    mov x1, x21
    bl upg_sb_u64
    add x0, sp, #48
    ADDR x1, upg_e_rl3
    mov x2, #upg_e_rl3_len
    bl upg_sb_put
    b 8f

3:  add x0, sp, #48
    ADDR x1, upg_e_http1
    mov x2, #upg_e_http1_len
    bl upg_sb_put
    add x0, sp, #48
    mov x1, x19
    mov x2, x20
    bl upg_sb_put
    add x0, sp, #48
    ADDR x1, upg_e_http2
    mov x2, #upg_e_http2_len
    bl upg_sb_put
    add x0, sp, #48
    mov x1, x21
    bl upg_sb_u64

8:  ldp x0, x1, [sp, #48]
    bl upg_emit_err
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// upg_emit_missing_field(x0=fld_p, x1=fld_n) -> exit code (8)
upg_emit_missing_field:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, sp, #32
    mov x1, #128
    bl upg_sb_init
    add x0, sp, #32
    ADDR x1, upg_e_miss1
    mov x2, #upg_e_miss1_len
    bl upg_sb_put
    add x0, sp, #32
    mov x1, x19
    mov x2, x20
    bl upg_sb_put
    add x0, sp, #32
    ADDR x1, upg_e_miss2
    mov x2, #upg_e_miss2_len
    bl upg_sb_put
    ldp x0, x1, [sp, #32]
    bl upg_emit_err
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// =========================================================================
// Section 3: HTTP GET via curl (spawn.S::run_program)
// =========================================================================

// upg_token_line(x0 = const STR *token) -> x0 = STR *: header = "Authorization: token ..." with a line end, as curl's settings are written; or 0
// where it has a sign that no header may have, or is too long
upg_token_line:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr x9, [x19, #8]
    cmp x9, #(RUN_GIVE_MOST / 2 - 64)
    b.hi 8f
    mov x0, #(16 + RUN_GIVE_MOST)
    bl SYM(arena_alloc)
    mov x20, x0
    add x9, x20, #16                // where the text begins
    str x9, [x20]
    ADDR x10, upg_auth_line
1:  ldrb w11, [x10], #1
    cbz w11, 2f
    strb w11, [x9], #1
    b 1b
2:  ldp x10, x12, [x19]
    add x12, x12, x10               // its end
3:  cmp x10, x12
    b.hs 5f
    ldrb w11, [x10], #1
    cmp w11, #0x20
    b.lo 8f
    cmp w11, #0x7F
    b.eq 8f
    cmp w11, #0x22                  // a quote
    b.eq 4f
    cmp w11, #0x5C                  // a backslash
    b.ne 45f
4:  mov w13, #0x5C
    strb w13, [x9], #1
45: strb w11, [x9], #1
    b 3b
5:  mov w11, #0x22
    strb w11, [x9], #1
    mov w11, #0x0A
    strb w11, [x9], #1
    ldr x10, [x20]
    sub x9, x9, x10
    str x9, [x20, #8]
    mov x0, x20
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// upg_http_get(x0=url_cstr, x1=accept_cstr, x2=tok_STR_or_0, x3=out_body_STR*, x4=out_status_u64*)
// Returns: 0 completed (status + body filled), 1 transport failure, NOT_MINE (-1) if run_program refused.
upg_http_get:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // url_cstr
    mov x20, x1                     // accept_cstr
    mov x21, x2                     // tok_STR* or 0
    mov x22, x3                     // out_body
    mov x23, x4                     // out_status
    stp xzr, xzr, [x22]
    str xzr, [x23]

    // The token isn't among curl's words, which everybody on this machine can read: curl reads it from its standard input, as a line of settings
    mov x26, #0                     // STR * of that line
    cbz x21, 1f
    ldr x9, [x21, #8]               // empty, or only blanks: br sends none
    cbz x9, 1f
    mov x0, x21
    bl upg_token_line
    mov x26, x0
    cbz x26, 97f
1:  mov x0, #(UPG_CURL_WORDS * 8)
    bl SYM(arena_alloc)
    mov x24, x0
    ADDR x9, upg_curl_words         // the same in every call
    mov x25, #0
2:  ldr x10, [x9, x25, lsl #3]
    cbz x10, 3f
    str x10, [x24, x25, lsl #3]
    add x25, x25, #1
    b 2b
3:  str x20, [x24, x25, lsl #3]     // Accept header
    add x25, x25, #1
    cbz x26, 4f
    ADDR x9, upg_flag_K
    ADDR x10, upg_val_K
    add x11, x24, x25, lsl #3
    stp x9, x10, [x11]
    add x25, x25, #2
4:  add x11, x24, x25, lsl #3
    stp x19, xzr, [x11]             // URL and the end
    mov x25, x26

    mov x0, #RUN_SIZE
    bl SYM(arena_alloc)
    mov x26, x0
    ADDR x9, upg_curl
    str x9, [x26, #RUN_NAME]
    str x24, [x26, #RUN_ARGV]
    mov w9, #RUN_NOTHING
    cbz x25, 5f
    str x25, [x26, #RUN_GIVEN]
    mov w9, #RUN_GIVE
5:  str w9, [x26, #RUN_IN]
    mov w9, #RUN_READ
    str w9, [x26, #RUN_OUT]
    mov w9, #RUN_NOTHING
    str w9, [x26, #RUN_ERR]
    str xzr, [x26, #RUN_LIMIT]      // curl itself gives up where nothing comes for 30 seconds
    mov x0, x26
    bl SYM(run_program)
    tbnz x0, #63, 97f
    cbnz x0, 8f                     // spawn failure or timeout -> transport error
    ldr x9, [x26, #RUN_STATUS]
    cbnz x9, 8f                     // curl exit != 0 -> transport error

    // Parse trailing "\nDDD" HTTP status code from RUN_SAID
    ldp x9, x10, [x26, #RUN_SAID]
    cmp x10, #4
    b.lo 8f
    sub x11, x10, #4
    ldrb w12, [x9, x11]
    cmp w12, #'\n'
    b.ne 8f
    add x12, x11, #1
    ldrb w13, [x9, x12]
    sub w13, w13, #'0'
    cmp w13, #9
    b.hi 8f
    add x12, x11, #2
    ldrb w14, [x9, x12]
    sub w14, w14, #'0'
    cmp w14, #9
    b.hi 8f
    add x12, x11, #3
    ldrb w15, [x9, x12]
    sub w15, w15, #'0'
    cmp w15, #9
    b.hi 8f
    mov x12, #100
    mul x13, x13, x12
    mov x12, #10
    madd x13, x14, x12, x13
    add x13, x13, x15
    cbz x13, 8f                     // HTTP 000 = transport failure
    stp x9, x11, [x22]              // body without trailing "\nDDD"
    str x13, [x23]
    mov x0, #0
    b 99f

8:  mov x0, #1
    b 99f
97: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// =========================================================================
// Section 4: Version Parsing & Comparison (matches br_upgrade.rs & self_update::version)
// =========================================================================

// upg_parse_vparts(x0=p, x1=n, x2=u64 out[16]) -> x0 count
// Matches br_upgrade.rs::version_newer: trim_start_matches('v').split('.').filter_map(|s| s.parse::<u32>().ok())
upg_parse_vparts:
    mov x9, x0                      // p
    mov x10, x1                     // n
    mov x11, #0                     // count
    // trim_start_matches('v')
1:  cbz x10, 9f
    ldrb w12, [x9]
    cmp w12, #'v'
    b.ne 2f
    add x9, x9, #1
    sub x10, x10, #1
    b 1b
2:  cbz x10, 9f
    // Find segment up to '.' or end
    mov x12, x9
    mov x13, #0
21: cmp x13, x10
    b.hs 22f
    ldrb w14, [x12, x13]
    cmp w14, #'.'
    b.eq 22f
    add x13, x13, #1
    b 21b
22: // Parse segment [x12, x13) as u32 decimal (must be non-empty, all digits, <= 0xffffffff)
    cbz x13, 25f
    mov x14, #0                     // acc
    mov x15, #0                     // i
    mov x3, #10
23: ldrb w4, [x12, x15]
    sub w4, w4, #'0'
    cmp w4, #9
    b.hi 25f
    mul x14, x14, x3
    add x14, x14, x4
    lsr x5, x14, #32
    cbnz x5, 25f
    add x15, x15, #1
    cmp x15, x13
    b.lo 23b
    cmp x11, #16
    b.hs 25f
    str x14, [x2, x11, lsl #3]
    add x11, x11, #1
25: // Advance past segment + optional '.'
    add x9, x9, x13
    sub x10, x10, x13
    cbz x10, 9f
    add x9, x9, #1
    sub x10, x10, #1
    b 2b
9:  mov x0, x11
    ret

// upg_version_newer(x0=new_p, x1=new_n, x2=cur_p, x3=cur_n) -> 1 if new > cur else 0
upg_version_newer:
    stp x29, x30, [sp, #-304]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..175]  new_parts[16]
    // [sp, #176..303] cur_parts[16]
    mov x19, x2
    mov x20, x3
    add x2, sp, #48
    bl upg_parse_vparts
    mov x21, x0                     // n_new
    mov x0, x19
    mov x1, x20
    add x2, sp, #176
    bl upg_parse_vparts
    mov x22, x0                     // n_cur
    cmp x21, x22
    csel x9, x21, x22, lo           // min(n_new, n_cur)
    mov x10, #0
    add x11, sp, #48
    add x12, sp, #176
1:  cmp x10, x9
    b.hs 2f
    ldr x13, [x11, x10, lsl #3]
    ldr x14, [x12, x10, lsl #3]
    cmp x13, x14
    b.hi 8f
    b.lo 7f
    add x10, x10, #1
    b 1b
2:  cmp x21, x22
    cset x0, hi
    b 9f
8:  mov x0, #1
    b 9f
7:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #304
    ret

// upg_semver_parse(x0=p, x1=n, x2=SV*) -> 1 if valid major.minor.patch[-pre][+build], else 0
upg_semver_parse:
    mov x9, x0
    add x10, x0, x1                 // end
    mov x11, #0                     // component idx (0,1,2)
    mov x12, #10
1:  cmp x9, x10
    b.hs 0f
    ldrb w13, [x9]
    sub w14, w13, #'0'
    cmp w14, #9
    b.hi 0f
    mov x15, #0
    // Reject leading zero followed by another digit
    cmp w13, #'0'
    b.ne 12f
    add x9, x9, #1
    cmp x9, x10
    b.hs 13f
    ldrb w13, [x9]
    sub w14, w13, #'0'
    cmp w14, #9
    b.ls 0f
    b 13f
12: cmp x9, x10
    b.hs 13f
    ldrb w13, [x9]
    sub w14, w13, #'0'
    cmp w14, #9
    b.hi 13f
    mul x15, x15, x12
    add x15, x15, x14
    add x9, x9, #1
    b 12b
13: str x15, [x2, x11, lsl #3]
    add x11, x11, #1
    cmp x11, #3
    b.eq 2f
    cmp x9, x10
    b.hs 0f
    ldrb w13, [x9]
    cmp w13, #'.'
    b.ne 0f
    add x9, x9, #1
    b 1b
2:  str xzr, [x2, #SV_PRE]
    cmp x9, x10
    b.hs 3f
    ldrb w13, [x9]
    cmp w13, #'-'
    b.ne 21f
    mov x14, #1
    str x14, [x2, #SV_PRE]
    add x9, x9, #1
    cmp x9, x10
    b.hs 0f                         // empty prerelease invalid
    b 3f
21: cmp w13, #'+'
    b.ne 0f
    add x9, x9, #1
    cmp x9, x10
    b.hs 0f
3:  mov x0, #1
    ret
0:  mov x0, #0
    ret

// upg_bump_is_greater(x0=cur_SV*, x1=other_SV*) -> 1 if other > cur else 0
upg_bump_is_greater:
    ldr x9, [x1, #SV_MAJ]
    ldr x10, [x0, #SV_MAJ]
    cmp x9, x10
    b.hi 1f
    b.lo 0f
    ldr x9, [x1, #SV_MIN]
    ldr x10, [x0, #SV_MIN]
    cmp x9, x10
    b.hi 1f
    b.lo 0f
    ldr x9, [x1, #SV_PAT]
    ldr x10, [x0, #SV_PAT]
    cmp x9, x10
    b.hi 1f
    b.lo 0f
    // Equal maj.min.pat: release (pre==0) > prerelease (pre==1)
    ldr x9, [x0, #SV_PRE]
    ldr x10, [x1, #SV_PRE]
    cbz x9, 0f
    cbz x10, 1f
0:  mov x0, #0
    ret
1:  mov x0, #1
    ret

// upg_bump_is_compatible(x0=cur_SV*, x1=other_SV*) -> 1 if compatible upgrade else 0
// Matches self_update::version::bump_is_compatible (for current = 0.7.6: other.maj==0 && other.min==7 && other.pat>6 && pre==0)
upg_bump_is_compatible:
    ldr x9, [x1, #SV_PRE]
    cbnz x9, 0f
    ldr x9, [x0, #SV_MAJ]
    ldr x10, [x1, #SV_MAJ]
    cmp x9, x10
    b.ne 0f
    cbnz x9, 2f
    // major == 0: minor must match, patch > cur.patch
    ldr x11, [x0, #SV_MIN]
    ldr x12, [x1, #SV_MIN]
    cmp x11, x12
    b.ne 0f
    ldr x11, [x0, #SV_PAT]
    ldr x12, [x1, #SV_PAT]
    cmp x12, x11
    cset x0, hi
    ret
2:  ldr x11, [x0, #SV_MIN]
    ldr x12, [x1, #SV_MIN]
    cmp x12, x11
    b.hi 1f
    b.lo 0f
    ldr x11, [x0, #SV_PAT]
    ldr x12, [x1, #SV_PAT]
    cmp x12, x11
    cset x0, hi
    ret
1:  mov x0, #1
    ret
0:  mov x0, #0
    ret

// =========================================================================
// Section 5: GitHub Release JSON Parsing & Asset / Checksum Selection
// =========================================================================

// upg_parse_release(x0=JSONV* obj, x1=REL* out) -> 0 ok, 8 error already emitted
upg_parse_release:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.ne 81f

    // tag_name (required string)
    mov x0, x19
    ADDR x1, upg_k_tag
    mov x2, #upg_k_tag_len
    bl SYM(jsonv_get)
    cbz x0, 81f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 81f
    ldp x9, x10, [x0, #JV_A]
    // Strip single leading 'v' (matching self_update strip_tag_prefix default)
    cbz x10, 1f
    ldrb w11, [x9]
    cmp w11, #'v'
    b.ne 1f
    add x9, x9, #1
    sub x10, x10, #1
1:  stp x9, x10, [x20, #REL_VER_P]

    // created_at (required string)
    mov x0, x19
    ADDR x1, upg_k_created
    mov x2, #upg_k_created_len
    bl SYM(jsonv_get)
    cbz x0, 82f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 82f

    // assets (required array)
    mov x0, x19
    ADDR x1, upg_k_assets
    mov x2, #upg_k_assets_len
    bl SYM(jsonv_get)
    cbz x0, 83f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_ARRAY
    b.ne 83f
    str x0, [x20, #REL_ASSETS]
    mov x0, #0
    b 9f

81: ADDR x0, upg_k_tag
    mov x1, #upg_k_tag_len
    bl upg_emit_missing_field
    b 9f
82: ADDR x0, upg_k_created
    mov x1, #upg_k_created_len
    bl upg_emit_missing_field
    b 9f
83: ADDR x0, upg_k_assets
    mov x1, #upg_k_assets_len
    bl upg_emit_missing_field
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// upg_select_binary_asset(x0=JSONV* assets_arr, x1=STR* out_name, x2=STR* out_url) -> 1 found else 0
upg_select_binary_asset:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // assets JSONV*
    mov x20, x1                     // out_name
    mov x21, x2                     // out_url
    stp xzr, xzr, [x20]
    stp xzr, xzr, [x21]
    mov x22, #0                     // pass: 0 = require target match, 1 = fallback any archive

1:  ldr x23, [x19, #JV_A]           // elem ptr
    ldr x24, [x19, #JV_B]           // count
2:  cbz x24, 5f
    ldr x9, [x23, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.ne 4f
    mov x0, x23
    ADDR x1, upg_k_name
    mov x2, #upg_k_name_len
    bl SYM(jsonv_get)
    cbz x0, 4f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 4f
    mov x25, x0                     // name JV*
    mov x0, x23
    ADDR x1, upg_k_url
    mov x2, #upg_k_url_len
    bl SYM(jsonv_get)
    cbz x0, 4f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 4f
    mov x26, x0                     // url JV*

    ldp x0, x1, [x25, #JV_A]
    bl upg_is_archive_asset_name
    cbz x0, 4f
    cbnz x22, 3f                    // pass 1: any archive matches
    ldp x0, x1, [x25, #JV_A]
    ADDR x2, upg_target
    mov x3, #upg_target_len
    bl upg_contains
    cbz x0, 4f
3:  ldp x9, x10, [x25, #JV_A]
    stp x9, x10, [x20]
    ldp x9, x10, [x26, #JV_A]
    stp x9, x10, [x21]
    mov x0, #1
    b 9f
4:  add x23, x23, #JV_SIZE
    sub x24, x24, #1
    b 2b
5:  cbnz x22, 0f
    mov x22, #1
    b 1b
0:  mov x0, #0
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// upg_select_checksum_asset(x0=JSONV* assets_arr, x1=arch_p, x2=arch_n, x3=STR* out_url) -> 1 found else 0
upg_select_checksum_asset:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87] USB expected name "<arch>.sha256"
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    stp xzr, xzr, [x22]

    add x0, sp, #64
    add x1, x21, #16
    bl upg_sb_init
    add x0, sp, #64
    mov x1, x20
    mov x2, x21
    bl upg_sb_put
    add x0, sp, #64
    ADDR x1, upg_ext_sha
    mov x2, #upg_ext_sha_len
    bl upg_sb_put

    ldr x23, [x19, #JV_A]
    ldr x24, [x19, #JV_B]
1:  cbz x24, 0f
    ldr x9, [x23, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.ne 3f
    mov x0, x23
    ADDR x1, upg_k_name
    mov x2, #upg_k_name_len
    bl SYM(jsonv_get)
    cbz x0, 3f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 3f
    ldp x2, x3, [sp, #64]
    ldp x0, x1, [x0, #JV_A]
    bl upg_streq
    cbz x0, 3f
    mov x0, x23
    ADDR x1, upg_k_url
    mov x2, #upg_k_url_len
    bl SYM(jsonv_get)
    cbz x0, 3f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 3f
    ldp x9, x10, [x0, #JV_A]
    stp x9, x10, [x22]
    mov x0, #1
    b 9f
3:  add x23, x23, #JV_SIZE
    sub x24, x24, #1
    b 1b
0:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// upg_parse_sha256_checksum(x0=text_p, x1=text_n, x2=arch_p, x3=arch_n, x4=char out64[64]) -> 1 found else 0
// Matches br_upgrade.rs::parse_sha256_checksum (lines trimmed, split_whitespace: hash [filename]).
upg_parse_sha256_checksum:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0                     // cur
    add x20, x0, x1                 // end
    mov x21, x2                     // arch_p
    mov x22, x3                     // arch_n
    mov x23, x4                     // out64

1:  cmp x19, x20
    b.hs 0f
    // Find end of line [x19, x24)
    mov x24, x19
11: cmp x24, x20
    b.hs 12f
    ldrb w9, [x24]
    cmp w9, #'\n'
    b.eq 12f
    add x24, x24, #1
    b 11b
12: // Advance next-line ptr in x25
    mov x25, x24
    cmp x25, x20
    b.hs 13f
    add x25, x25, #1
13: // Skip leading whitespace on line
    mov x9, x19
14: cmp x9, x24
    b.hs 6f
    ldrb w10, [x9]
    cmp w10, #' '
    b.eq 15f
    cmp w10, #'\t'
    b.eq 15f
    cmp w10, #'\r'
    b.ne 16f
15: add x9, x9, #1
    b 14b
16: // Token 1 (hash): [x9, x10)
    mov x10, x9
17: cmp x10, x24
    b.hs 18f
    ldrb w11, [x10]
    cmp w11, #' '
    b.eq 18f
    cmp w11, #'\t'
    b.eq 18f
    cmp w11, #'\r'
    b.eq 18f
    add x10, x10, #1
    b 17b
18: sub x11, x10, x9                // hash_len
    cmp x11, #64
    b.ne 6f
    // Skip whitespace before optional token 2 (filename)
    mov x12, x10
19: cmp x12, x24
    b.hs 22f                        // no filename token -> matches any archive
    ldrb w13, [x12]
    cmp w13, #' '
    b.eq 20f
    cmp w13, #'\t'
    b.eq 20f
    cmp w13, #'\r'
    b.ne 21f
20: add x12, x12, #1
    b 19b
21: // Token 2 (filename): [x12, x13)
    mov x13, x12
211: cmp x13, x24
    b.hs 212f
    ldrb w14, [x13]
    cmp w14, #' '
    b.eq 212f
    cmp w14, #'\t'
    b.eq 212f
    cmp w14, #'\r'
    b.eq 212f
    add x13, x13, #1
    b 211b
212: // Compare filename with arch_name
    mov x0, x12
    sub x1, x13, x12
    mov x2, x21
    mov x3, x22
    // Save x9 across upg_streq
    mov x19, x9
    bl upg_streq
    mov x9, x19
    cbz x0, 6f
22: // Validate all 64 chars are hex digits and copy lowercased to out64
    mov x12, #0
23: ldrb w13, [x9, x12]
    sub w14, w13, #'0'
    cmp w14, #9
    b.ls 24f
    sub w14, w13, #'a'
    cmp w14, #5
    b.ls 24f
    sub w14, w13, #'A'
    cmp w14, #5
    b.hi 6f
    add w13, w13, #32
24: strb w13, [x23, x12]
    add x12, x12, #1
    cmp x12, #64
    b.lo 23b
    mov x0, #1
    b 9f
6:  mov x19, x25
    b 1b
0:  mov x0, #0
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// =========================================================================
// Section 6: Pure-ARM64 CRC32 + RFC 1951 DEFLATE + GZIP + TAR + ZIP
// =========================================================================

// upg_crc32(x0=p, x1=n) -> w0 IEEE 802.3 CRC32 (poly 0xEDB88320)
upg_crc32:
    sub sp, sp, #1056
    stp x29, x30, [sp]
    mov x29, sp
    // [sp, #32..1055] uint32_t table[256]
    add x9, sp, #32
    movz w10, #0x8320
    movk w10, #0xedb8, lsl #16
    mov w11, #0
1:  mov w12, w11
    mov w13, #8
11: tst w12, #1
    lsr w12, w12, #1
    eor w14, w12, w10
    csel w12, w14, w12, ne
    subs w13, w13, #1
    b.ne 11b
    str w12, [x9, x11, lsl #2]
    add w11, w11, #1
    cmp w11, #256
    b.lo 1b

    mvn w11, wzr                    // crc = 0xFFFFFFFF
    cbz x1, 3f
2:  ldrb w12, [x0], #1
    eor w12, w12, w11
    and w12, w12, #0xff
    ldr w13, [x9, x12, lsl #2]
    lsr w11, w11, #8
    eor w11, w13, w11
    subs x1, x1, #1
    b.ne 2b
3:  mvn w0, w11
    ldp x29, x30, [sp]
    add sp, sp, #1056
    ret

// inf_get_bits(x0=INF*, x1=n) -> x0 bits (0..65535) or -1 on EOF
inf_get_bits:
    cbz x1, 5f
    ldr x9, [x0, #INF_BITBUF]
    ldr x10, [x0, #INF_BITCNT]
    ldr x11, [x0, #INF_POS]
    ldr x12, [x0, #INF_SRCLEN]
    ldr x13, [x0, #INF_SRC]
1:  cmp x10, x1
    b.hs 2f
    cmp x11, x12
    b.hs 8f
    ldrb w14, [x13, x11]
    add x11, x11, #1
    lsl x14, x14, x10
    orr x9, x9, x14
    add x10, x10, #8
    b 1b
2:  mov x14, #1
    lsl x14, x14, x1
    sub x14, x14, #1
    and x15, x9, x14                // result
    lsr x9, x9, x1
    sub x10, x10, x1
    str x9, [x0, #INF_BITBUF]
    str x10, [x0, #INF_BITCNT]
    str x11, [x0, #INF_POS]
    mov x0, x15
    ret
5:  mov x0, #0
    ret
8:  mov x0, #-1
    ret

// inf_ensure_out(x0=INF*, x1=extra) -> 0 ok
inf_ensure_out:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ldr x9, [x19, #INF_OUTLEN]
    add x20, x9, x1                 // need
    ldr x21, [x19, #INF_OUTCAP]
    cmp x20, x21
    b.ls 9f
    lsl x21, x21, #1
    cmp x21, x20
    csel x21, x20, x21, lo
    mov x0, x21
    bl SYM(arena_alloc)
    ldr x1, [x19, #INF_OUT]
    ldr x2, [x19, #INF_OUTLEN]
    str x0, [x19, #INF_OUT]
    str x21, [x19, #INF_OUTCAP]
    bl upg_memcpy
9:  mov x0, #0
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// inf_emit_byte(x0=INF*, x1=byte)
inf_emit_byte:
    ldr x9, [x0, #INF_OUTLEN]
    ldr x10, [x0, #INF_OUTCAP]
    cmp x9, x10
    b.hs 1f
    ldr x11, [x0, #INF_OUT]
    strb w1, [x11, x9]
    add x9, x9, #1
    str x9, [x0, #INF_OUTLEN]
    ret
1:  stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x1, #1
    bl inf_ensure_out
    ldr x9, [x19, #INF_OUTLEN]
    ldr x11, [x19, #INF_OUT]
    strb w20, [x11, x9]
    add x9, x9, #1
    str x9, [x19, #INF_OUTLEN]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// inf_copy_dist(x0=INF*, x1=len, x2=dist) -> 0 ok, -1 bad dist
inf_copy_dist:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cbz x21, 8f
    ldr x9, [x19, #INF_OUTLEN]
    cmp x21, x9
    b.hi 8f
    mov x0, x19
    mov x1, x20
    bl inf_ensure_out
    ldr x9, [x19, #INF_OUT]
    ldr x10, [x19, #INF_OUTLEN]
    sub x11, x10, x21               // src idx
    mov x12, x20
1:  cbz x12, 2f
    ldrb w13, [x9, x11]
    strb w13, [x9, x10]
    add x11, x11, #1
    add x10, x10, #1
    sub x12, x12, #1
    b 1b
2:  str x10, [x19, #INF_OUTLEN]
    mov x0, #0
    b 9f
8:  mov x0, #-1
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// inf_huff_build(x0=HUFF*, x1=const uint8_t *lens, x2=nsym) -> 0 ok, -1 invalid
inf_huff_build:
    sub sp, sp, #64
    stp x29, x30, [sp]
    mov x29, sp
    // [sp, #16..47] uint16_t offs[16]
    // Zero count[0..15] (32 bytes)
    stp xzr, xzr, [x0, #0]
    stp xzr, xzr, [x0, #16]

    // Count code lengths
    mov x9, #0
1:  cmp x9, x2
    b.hs 2f
    ldrb w10, [x1, x9]
    cmp w10, #15
    b.hi 8f
    ldrh w11, [x0, x10, lsl #1]
    add w11, w11, #1
    strh w11, [x0, x10, lsl #1]
    add x9, x9, #1
    b 1b

2:  // Check not over-subscribed (left = 1; for len=1..15: left = left*2 - count[len])
    mov x9, #1                      // left
    mov x10, #1                     // len
21: lsl x9, x9, #1
    ldrh w11, [x0, x10, lsl #1]
    subs x9, x9, x11
    b.lt 8f
    add x10, x10, #1
    cmp x10, #16
    b.lo 21b

    // Compute offs[1..15]
    add x9, sp, #16
    strh wzr, [x9, #2]              // offs[1] = 0
    mov x10, #1
3:  ldrh w11, [x9, x10, lsl #1]
    ldrh w12, [x0, x10, lsl #1]
    add w11, w11, w12
    add x10, x10, #1
    strh w11, [x9, x10, lsl #1]
    cmp x10, #15
    b.lo 3b

    // Populate symbol table
    add x13, x0, #HUFF_SYM
    mov x10, #0                     // sym
4:  cmp x10, x2
    b.hs 5f
    ldrb w11, [x1, x10]
    cbz w11, 41f
    ldrh w12, [x9, x11, lsl #1]
    strh w10, [x13, x12, lsl #1]
    add w12, w12, #1
    strh w12, [x9, x11, lsl #1]
41: add x10, x10, #1
    b 4b

5:  mov x0, #0
    b 9f
8:  mov x0, #-1
9:  ldp x29, x30, [sp]
    add sp, sp, #64
    ret

// inf_huff_decode(x0=INF*, x1=HUFF*) -> x0 symbol (0..319) or -1
inf_huff_decode:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // INF*
    mov x20, x1                     // HUFF*
    mov x21, #0                     // code
    mov x22, #0                     // first
    mov x23, #0                     // index
    mov x24, #1                     // len (1..15)
1:  mov x0, x19
    mov x1, #1
    bl inf_get_bits
    tbnz x0, #63, 8f
    orr x21, x21, x0
    ldrh w9, [x20, x24, lsl #1]     // cnt = count[len]
    add x10, x22, x9                // first + cnt
    cmp x21, x10
    b.hs 2f
    sub x11, x21, x22
    add x11, x23, x11
    add x12, x20, #HUFF_SYM
    ldrh w0, [x12, x11, lsl #1]
    b 9f
2:  add x23, x23, x9
    add x22, x22, x9
    lsl x22, x22, #1
    lsl x21, x21, #1
    add x24, x24, #1
    cmp x24, #16
    b.lo 1b
8:  mov x0, #-1
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// upg_deflate_decompress(x0=src_p, x1=src_n, x2=STR* out_raw, x3=u64* out_consumed_or_0) -> 0 ok, -1 error
upg_deflate_decompress:
    sub sp, sp, #2496
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..159]     INF_CTX (64B)
    // [sp, #160..831]    lit_huff (672B)
    // [sp, #832..1503]   dist_huff (672B)
    // [sp, #1504..2175]  cl_huff (672B)
    // [sp, #2176..2495]  lens[320] (320B)
    mov x19, x2                     // out_raw
    mov x20, x3                     // out_consumed
    add x21, sp, #96                // INF*
    str x0, [x21, #INF_SRC]
    str x1, [x21, #INF_SRCLEN]
    str xzr, [x21, #INF_POS]
    str xzr, [x21, #INF_BITBUF]
    str xzr, [x21, #INF_BITCNT]
    str xzr, [x21, #INF_OUTLEN]

    // Initial output capacity = max(src_n * 4, 65536)
    lsl x22, x1, #2
    movz x9, #0x0000
    movk x9, #0x1, lsl #16          // 65536
    cmp x22, x9
    csel x22, x9, x22, lo
    mov x0, x22
    bl SYM(arena_alloc)
    str x0, [x21, #INF_OUT]
    str x22, [x21, #INF_OUTCAP]

1:  // Block loop
    mov x0, x21
    mov x1, #1
    bl inf_get_bits
    tbnz x0, #63, 8f
    mov x22, x0                     // bfinal
    mov x0, x21
    mov x1, #2
    bl inf_get_bits
    tbnz x0, #63, 8f
    cbz x0, 10f                     // BTYPE 0: stored
    cmp x0, #1
    b.eq 20f                        // BTYPE 1: fixed Huffman
    cmp x0, #2
    b.eq 30f                        // BTYPE 2: dynamic Huffman
    b 8f                            // BTYPE 3: invalid

10: // BTYPE 0: align to byte boundary (rewind any whole bytes still in bitbuf)
    ldr x9, [x21, #INF_BITCNT]
    lsr x10, x9, #3
    ldr x11, [x21, #INF_POS]
    sub x11, x11, x10
    str x11, [x21, #INF_POS]
    str xzr, [x21, #INF_BITBUF]
    str xzr, [x21, #INF_BITCNT]
    ldr x12, [x21, #INF_SRCLEN]
    add x13, x11, #4
    cmp x13, x12
    b.hi 8f
    ldr x14, [x21, #INF_SRC]
    ldrb w23, [x14, x11]
    add x15, x11, #1
    ldrb w9, [x14, x15]
    orr w23, w23, w9, lsl #8        // LEN
    add x15, x11, #2
    ldrb w24, [x14, x15]
    add x15, x11, #3
    ldrb w9, [x14, x15]
    orr w24, w24, w9, lsl #8        // NLEN
    eor w9, w23, #0xffff
    cmp w9, w24
    b.ne 8f
    add x11, x11, #4
    add x13, x11, x23
    cmp x13, x12
    b.hi 8f
    str x13, [x21, #INF_POS]
    mov x24, x11                    // src start offset
    mov x0, x21
    mov x1, x23
    bl inf_ensure_out
    ldr x0, [x21, #INF_OUT]
    ldr x9, [x21, #INF_OUTLEN]
    add x0, x0, x9
    ldr x1, [x21, #INF_SRC]
    add x1, x1, x24
    mov x2, x23
    bl upg_memcpy
    ldr x9, [x21, #INF_OUTLEN]
    add x9, x9, x23
    str x9, [x21, #INF_OUTLEN]
    b 50f

20: // BTYPE 1: build fixed Huffman tables in lens[320]
    add x23, sp, #2176
    mov x9, #0
21: mov w10, #8
    strb w10, [x23, x9]
    add x9, x9, #1
    cmp x9, #144
    b.lo 21b
22: mov w10, #9
    strb w10, [x23, x9]
    add x9, x9, #1
    cmp x9, #256
    b.lo 22b
23: mov w10, #7
    strb w10, [x23, x9]
    add x9, x9, #1
    cmp x9, #280
    b.lo 23b
24: mov w10, #8
    strb w10, [x23, x9]
    add x9, x9, #1
    cmp x9, #288
    b.lo 24b
    add x0, sp, #160
    mov x1, x23
    mov x2, #288
    bl inf_huff_build
    tbnz x0, #63, 8f
    mov x9, #0
    mov w10, #5
25: strb w10, [x23, x9]
    add x9, x9, #1
    cmp x9, #32
    b.lo 25b
    add x0, sp, #832
    mov x1, x23
    mov x2, #32
    bl inf_huff_build
    tbnz x0, #63, 8f
    b 40f

30: // BTYPE 2: dynamic Huffman tables
    mov x0, x21
    mov x1, #5
    bl inf_get_bits
    tbnz x0, #63, 8f
    add x23, x0, #257               // hlit (257..286)
    cmp x23, #286
    b.hi 8f
    mov x0, x21
    mov x1, #5
    bl inf_get_bits
    tbnz x0, #63, 8f
    add x24, x0, #1                 // hdist (1..32)
    cmp x24, #32
    b.hi 8f
    mov x0, x21
    mov x1, #4
    bl inf_get_bits
    tbnz x0, #63, 8f
    add x25, x0, #4                 // hclen (4..19)

    // Zero cl_lens[0..18] in lens[0..31]
    add x26, sp, #2176
    stp xzr, xzr, [x26, #0]
    stp xzr, xzr, [x26, #16]
    mov x27, #0
31: cmp x27, x25
    b.hs 32f
    mov x0, x21
    mov x1, #3
    bl inf_get_bits
    tbnz x0, #63, 8f
    ADDR x9, upg_cl_order
    ldrb w10, [x9, x27]
    strb w0, [x26, x10]
    add x27, x27, #1
    b 31b
32: add x0, sp, #1504
    mov x1, x26
    mov x2, #19
    bl inf_huff_build
    tbnz x0, #63, 8f

    // Decode hlit + hdist code lengths into lens[320]
    add x25, x23, x24               // total_lens
    mov x27, #0                     // idx
33: cmp x27, x25
    b.hs 38f
    mov x0, x21
    add x1, sp, #1504
    bl inf_huff_decode
    tbnz x0, #63, 8f
    cmp x0, #16
    b.hs 34f
    strb w0, [x26, x27]
    add x27, x27, #1
    b 33b
34: cmp x0, #16
    b.ne 35f
    cbz x27, 8f
    sub x9, x27, #1
    ldrb w28, [x26, x9]             // repeat value
    mov x0, x21
    mov x1, #2
    bl inf_get_bits
    tbnz x0, #63, 8f
    add x9, x0, #3                  // repeat count
    b 37f
35: cmp x0, #17
    b.ne 36f
    mov w28, #0
    mov x0, x21
    mov x1, #3
    bl inf_get_bits
    tbnz x0, #63, 8f
    add x9, x0, #3
    b 37f
36: cmp x0, #18
    b.ne 8f
    mov w28, #0
    mov x0, x21
    mov x1, #7
    bl inf_get_bits
    tbnz x0, #63, 8f
    add x9, x0, #11
37: add x10, x27, x9
    cmp x10, x25
    b.hi 8f
371: strb w28, [x26, x27]
    add x27, x27, #1
    subs x9, x9, #1
    b.ne 371b
    b 33b

38: add x0, sp, #160
    mov x1, x26
    mov x2, x23
    bl inf_huff_build
    tbnz x0, #63, 8f
    add x0, sp, #832
    add x1, x26, x23
    mov x2, x24
    bl inf_huff_build
    tbnz x0, #63, 8f

40: // Shared Huffman symbol decode loop
    mov x0, x21
    add x1, sp, #160
    bl inf_huff_decode
    tbnz x0, #63, 8f
    cmp x0, #256
    b.eq 50f
    b.hi 42f
    mov x1, x0
    mov x0, x21
    bl inf_emit_byte
    b 40b
42: cmp x0, #285
    b.hi 8f
    sub x23, x0, #257
    ADDR x9, upg_len_base
    ldrh w24, [x9, x23, lsl #1]     // base length
    ADDR x9, upg_len_extra
    ldrb w1, [x9, x23]
    mov x0, x21
    bl inf_get_bits
    tbnz x0, #63, 8f
    add x24, x24, x0                // length

    mov x0, x21
    add x1, sp, #832
    bl inf_huff_decode
    tbnz x0, #63, 8f
    cmp x0, #29
    b.hi 8f
    mov x25, x0
    ADDR x9, upg_dist_base
    ldrh w26, [x9, x25, lsl #1]     // base dist
    ADDR x9, upg_dist_extra
    ldrb w1, [x9, x25]
    mov x0, x21
    bl inf_get_bits
    tbnz x0, #63, 8f
    add x26, x26, x0                // dist

    mov x0, x21
    mov x1, x24
    mov x2, x26
    bl inf_copy_dist
    tbnz x0, #63, 8f
    b 40b

50: cbz x22, 1b                     // loop while BFINAL == 0
    // Done: rewind whole buffered bytes from INF_POS
    ldr x9, [x21, #INF_BITCNT]
    lsr x10, x9, #3
    ldr x11, [x21, #INF_POS]
    sub x11, x11, x10
    cbz x20, 51f
    str x11, [x20]
51: ldp x9, x10, [x21, #INF_OUT]
    stp x9, x10, [x19]
    mov x0, #0
    b 9f
8:  mov x0, #-1
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #2496
    ret

// upg_gunzip(x0=gz_p, x1=gz_n, x2=STR* out_raw) -> 0 ok, -1 error
upg_gunzip:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] consumed u64
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cmp x20, #18
    b.lo 8f
    ldrb w9, [x19, #0]
    cmp w9, #0x1f
    b.ne 8f
    ldrb w9, [x19, #1]
    cmp w9, #0x8b
    b.ne 8f
    ldrb w9, [x19, #2]
    cmp w9, #0x08
    b.ne 8f
    ldrb w22, [x19, #3]             // FLG
    mov x9, #10                     // offset

    // FEXTRA (0x04)
    tst w22, #0x04
    b.eq 1f
    add x10, x9, #2
    cmp x10, x20
    b.hi 8f
    ldrb w11, [x19, x9]
    add x12, x9, #1
    ldrb w13, [x19, x12]
    orr w11, w11, w13, lsl #8
    add x9, x9, #2
    add x9, x9, x11
    cmp x9, x20
    b.hi 8f

1:  // FNAME (0x08)
    tst w22, #0x08
    b.eq 2f
11: cmp x9, x20
    b.hs 8f
    ldrb w10, [x19, x9]
    add x9, x9, #1
    cbnz w10, 11b

2:  // FCOMMENT (0x10)
    tst w22, #0x10
    b.eq 3f
21: cmp x9, x20
    b.hs 8f
    ldrb w10, [x19, x9]
    add x9, x9, #1
    cbnz w10, 21b

3:  // FHCRC (0x02)
    tst w22, #0x02
    b.eq 4f
    add x9, x9, #2

4:  add x10, x9, #8
    cmp x10, x20
    b.hi 8f
    mov x22, x9                     // deflate start offset
    add x0, x19, x22
    sub x1, x20, x22
    sub x1, x1, #8
    mov x2, x21
    add x3, sp, #48
    bl upg_deflate_decompress
    tbnz x0, #63, 8f

    // Verify CRC32 and ISIZE in 8-byte trailer
    ldr x9, [sp, #48]
    add x22, x22, x9                // trailer offset
    add x10, x22, #8
    cmp x10, x20
    b.hi 8f
    // Load little-endian expected ISIZE (trailer + 4)
    add x11, x19, x22
    ldrb w12, [x11, #4]
    ldrb w13, [x11, #5]
    orr w12, w12, w13, lsl #8
    ldrb w13, [x11, #6]
    orr w12, w12, w13, lsl #16
    ldrb w13, [x11, #7]
    orr w12, w12, w13, lsl #24
    ldr x14, [x21, #8]
    cmp w14, w12
    b.ne 8f

    // Compute and verify CRC32
    ldp x0, x1, [x21]
    bl upg_crc32
    add x11, x19, x22
    ldrb w12, [x11, #0]
    ldrb w13, [x11, #1]
    orr w12, w12, w13, lsl #8
    ldrb w13, [x11, #2]
    orr w12, w12, w13, lsl #16
    ldrb w13, [x11, #3]
    orr w12, w12, w13, lsl #24
    cmp w0, w12
    b.ne 8f
    mov x0, #0
    b 9f
8:  mov x0, #-1
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// upg_path_is_br(x0=p, x1=n) -> 1 if normalized path (stripping leading "./") equals "br"
upg_path_is_br:
1:  cmp x1, #2
    b.lo 2f
    ldrb w9, [x0, #0]
    cmp w9, #'.'
    b.ne 2f
    ldrb w9, [x0, #1]
    cmp w9, #'/'
    b.ne 2f
    add x0, x0, #2
    sub x1, x1, #2
    b 1b
2:  cmp x1, #2
    b.ne 0f
    ldrb w9, [x0, #0]
    cmp w9, #'b'
    b.ne 0f
    ldrb w9, [x0, #1]
    cmp w9, #'r'
    b.ne 0f
    mov x0, #1
    ret
0:  mov x0, #0
    ret

// upg_tar_extract_br(x0=tar_p, x1=tar_n, x2=STR* out_bin) -> 0 found, -1 not found/corrupt
upg_tar_extract_br:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95] saved GNU LongLink STR
    mov x19, x0                     // tar_p
    mov x20, x1                     // tar_n
    mov x21, x2                     // out_bin
    mov x22, #0                     // offset
    stp xzr, xzr, [sp, #80]

1:  add x9, x22, #512
    cmp x9, x20
    b.hi 8f
    add x23, x19, x22               // hdr ptr
    // Check for all-zero 512-byte EOF block
    mov x9, #0
    mov x10, #0
11: ldr x11, [x23, x9]
    orr x10, x10, x11
    add x9, x9, #8
    cmp x9, #512
    b.lo 11b
    cbz x10, 8f

    // Parse octal size at hdr[124..135]
    mov x24, #0                     // file size
    ldrb w9, [x23, #124]
    tst w9, #0x80
    b.eq 20f
    // GNU base-256 big-endian size
    mov x9, #125
201: cmp x9, #136
    b.hs 22f
    ldrb w10, [x23, x9]
    lsl x24, x24, #8
    orr x24, x24, x10
    add x9, x9, #1
    b 201b
20: mov x9, #124
21: cmp x9, #136
    b.hs 22f
    ldrb w10, [x23, x9]
    cmp w10, #' '
    b.eq 211f
    cbz w10, 22f
    sub w10, w10, #'0'
    cmp w10, #7
    b.hi 8f
    lsl x24, x24, #3
    orr x24, x24, x10
211: add x9, x9, #1
    b 21b

22: // Bounds check data payload
    cmp x24, x20                    // else the sum below may wrap
    b.hi 8f
    add x25, x22, #512              // data offset
    add x9, x25, x24
    cmp x9, x20
    b.hi 8f
    // Next header offset = data_off + align512(size)
    add x9, x24, #511
    and x9, x9, #~511
    add x26, x25, x9

    ldrb w9, [x23, #156]            // typeflag
    cmp w9, #'L'                    // GNU LongLink
    b.ne 30f
    add x10, x19, x25
    mov x11, x24
23: cbz x11, 24f
    sub x12, x11, #1
    ldrb w13, [x10, x12]
    cbnz w13, 24f
    mov x11, x12
    b 23b
24: stp x10, x11, [sp, #80]
    mov x22, x26
    b 1b

30: // Check if regular file ('0' or '\0')
    cmp w9, #'0'
    b.eq 31f
    cbnz w9, 40f
31: // Determine entry path: saved LongLink, else ustar prefix + '/' + name, else name
    ldp x0, x1, [sp, #80]
    cbnz x0, 35f
    // Check ustar prefix hdr[345..499]: allow empty or "." (which means "./name")
    ldrb w10, [x23, #345]
    cbz w10, 315f
    cmp w10, #'.'
    b.ne 40f
    ldrb w10, [x23, #346]
    cbnz w10, 40f
315: // Plain name at hdr[0..99]
    mov x0, x23
    mov x1, #0
32: cmp x1, #100
    b.hs 35f
    ldrb w10, [x0, x1]
    cbz w10, 35f
    add x1, x1, #1
    b 32b
35: bl upg_path_is_br
    cbz x0, 40f
    add x9, x19, x25
    stp x9, x24, [x21]
    mov x0, #0
    b 9f

40: stp xzr, xzr, [sp, #80]         // consume LongLink if any
    mov x22, x26
    b 1b

8:  mov x0, #-1
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// upg_zip_extract_br(x0=zip_p, x1=zip_n, x2=STR* out_bin) -> 0 found, -1 not found/corrupt
upg_zip_extract_br:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // zip_p
    mov x20, x1                     // zip_n
    mov x21, x2                     // out_bin
    cmp x20, #22
    b.lo 8f

    // Scan backwards for EOCD signature PK\x05\x06 (0x06054b50)
    sub x22, x20, #22
    movz x9, #0x0015
    movk x9, #0x1, lsl #16          // 65557
    cmp x20, x9
    sub x10, x20, x9
    csel x23, x10, xzr, hi          // min_off
1:  add x9, x19, x22
    ldrb w10, [x9, #0]
    cmp w10, #'P'
    b.ne 11f
    ldrb w10, [x9, #1]
    cmp w10, #'K'
    b.ne 11f
    ldrb w10, [x9, #2]
    cmp w10, #5
    b.ne 11f
    ldrb w10, [x9, #3]
    cmp w10, #6
    b.eq 2f
11: cmp x22, x23
    b.eq 8f
    sub x22, x22, #1
    b 1b

2:  // EOCD at x19 + x22: entries at +10 (u16), cd_off at +16 (u32)
    add x9, x19, x22
    ldrb w24, [x9, #10]
    ldrb w10, [x9, #11]
    orr w24, w24, w10, lsl #8       // cd_entries
    ldrb w25, [x9, #16]
    ldrb w10, [x9, #17]
    orr w25, w25, w10, lsl #8
    ldrb w10, [x9, #18]
    orr w25, w25, w10, lsl #16
    ldrb w10, [x9, #19]
    orr w25, w25, w10, lsl #24      // cd_off

3:  cbz x24, 8f
    add x9, x25, #46
    cmp x9, x20
    b.hi 8f
    add x26, x19, x25               // CD entry ptr
    ldrb w10, [x26, #0]
    cmp w10, #'P'
    b.ne 8f
    ldrb w10, [x26, #1]
    cmp w10, #'K'
    b.ne 8f
    ldrb w10, [x26, #2]
    cmp w10, #1
    b.ne 8f
    ldrb w10, [x26, #3]
    cmp w10, #2
    b.ne 8f
    ldrb w27, [x26, #28]
    ldrb w10, [x26, #29]
    orr w27, w27, w10, lsl #8       // nlen
    ldrb w28, [x26, #30]
    ldrb w10, [x26, #31]
    orr w28, w28, w10, lsl #8       // xlen
    ldrb w11, [x26, #32]
    ldrb w10, [x26, #33]
    orr w11, w11, w10, lsl #8       // clen
    add x12, x25, #46
    add x12, x12, x27
    add x12, x12, x28
    add x12, x12, x11               // next_cd_off
    cmp x12, x20
    b.hi 8f

    add x0, x26, #46
    mov x1, x27
    bl upg_path_is_br
    cbnz x0, 4f
    mov x25, x12
    sub x24, x24, #1
    b 3b

4:  // Matched "br" entry in CD at x26! Read method(+10), crc(+16), comp(+20), uncomp(+24), lh_off(+42)
    ldrb w22, [x26, #10]
    ldrb w10, [x26, #11]
    orr w22, w22, w10, lsl #8       // method
    ldrb w23, [x26, #16]
    ldrb w10, [x26, #17]
    orr w23, w23, w10, lsl #8
    ldrb w10, [x26, #18]
    orr w23, w23, w10, lsl #16
    ldrb w10, [x26, #19]
    orr w23, w23, w10, lsl #24      // exp_crc
    ldrb w24, [x26, #20]
    ldrb w10, [x26, #21]
    orr w24, w24, w10, lsl #8
    ldrb w10, [x26, #22]
    orr w24, w24, w10, lsl #16
    ldrb w10, [x26, #23]
    orr w24, w24, w10, lsl #24      // comp_sz
    ldrb w25, [x26, #24]
    ldrb w10, [x26, #25]
    orr w25, w25, w10, lsl #8
    ldrb w10, [x26, #26]
    orr w25, w25, w10, lsl #16
    ldrb w10, [x26, #27]
    orr w25, w25, w10, lsl #24      // uncomp_sz
    ldrb w27, [x26, #42]
    ldrb w10, [x26, #43]
    orr w27, w27, w10, lsl #8
    ldrb w10, [x26, #44]
    orr w27, w27, w10, lsl #16
    ldrb w10, [x26, #45]
    orr w27, w27, w10, lsl #24      // lh_off

    add x9, x27, #30
    cmp x9, x20
    b.hi 8f
    add x28, x19, x27               // LH ptr
    ldrb w10, [x28, #0]
    cmp w10, #'P'
    b.ne 8f
    ldrb w10, [x28, #1]
    cmp w10, #'K'
    b.ne 8f
    ldrb w10, [x28, #2]
    cmp w10, #3
    b.ne 8f
    ldrb w10, [x28, #3]
    cmp w10, #4
    b.ne 8f
    ldrb w11, [x28, #26]
    ldrb w10, [x28, #27]
    orr w11, w11, w10, lsl #8       // lh_nlen
    ldrb w12, [x28, #28]
    ldrb w10, [x28, #29]
    orr w12, w12, w10, lsl #8       // lh_xlen
    add x27, x27, #30
    add x27, x27, x11
    add x27, x27, x12               // data_off
    add x9, x27, x24
    cmp x9, x20
    b.hi 8f

    cbnz w22, 5f
    // Stored (method 0)
    cmp x24, x25
    b.ne 8f
    add x9, x19, x27
    stp x9, x25, [x21]
    b 6f
5:  cmp w22, #8
    b.ne 8f
    add x0, x19, x27
    mov x1, x24
    mov x2, x21
    mov x3, #0
    bl upg_deflate_decompress
    tbnz x0, #63, 8f
    ldr x9, [x21, #8]
    cmp x9, x25
    b.ne 8f
6:  ldp x0, x1, [x21]
    bl upg_crc32
    cmp w0, w23
    b.ne 8f
    mov x0, #0
    b 9f
8:  mov x0, #-1
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// =========================================================================
// Section 7: Self-Executable Atomic Replacement
// =========================================================================

// upg_self_replace(x0=bin_p, x1=bin_n) -> 0 ok, 8 error emitted
upg_self_replace:
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]   err_str STR
    // [sp, #64..87]   USB err_msg
    // [sp, #112..]    STAT buf
    mov x19, x0                     // bin_p
    mov x20, x1                     // bin_n

    mov x0, #4096
    bl SYM(arena_alloc)
    mov x21, x0                     // raw_exe
    mov x1, #4096
    bl SYM(sys_self_exe)
    tbnz x0, #63, 81f

#ifdef OS_MAC
    mov x0, #4096
    bl SYM(arena_alloc)
    mov x22, x0
    mov x0, x21
    mov x1, x22
    bl SYM(sys_realpath)
    tbnz x0, #63, 1f
    mov x21, x22
1:
#endif
    // Preserve existing binary mode (fallback 0755)
    mov x22, #0755
    mov x0, x21
    add x1, sp, #112
    bl SYM(sys_stat)
    tbnz x0, #63, 2f
    add x9, sp, #112
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #0777
    mov x22, x10

2:  mov x0, x21
    mov x1, x19
    mov x2, x20
    mov x3, x22
    bl SYM(file_put_mode)
    tbnz x0, #63, 82f
    mov x0, #0
    b 9f

81: // Locate current_exe failed (-errno in x0)
    add x1, sp, #48
    bl SYM(error_os)
    add x0, sp, #64
    mov x1, #128
    bl upg_sb_init
    add x0, sp, #64
    ADDR x1, upg_e_exe
    mov x2, #upg_e_exe_len
    bl upg_sb_put
    ldp x1, x2, [sp, #48]
    cbz x1, 811f
    add x0, sp, #64
    bl upg_sb_put
811: ldp x0, x1, [sp, #64]
    bl upg_emit_err
    b 9f

82: // Replace executable failed (-errno in x0)
    add x1, sp, #48
    bl SYM(error_os)
    add x0, sp, #64
    mov x1, #128
    bl upg_sb_init
    add x0, sp, #64
    ADDR x1, upg_e_repl
    mov x2, #upg_e_repl_len
    bl upg_sb_put
    ldp x1, x2, [sp, #48]
    cbz x1, 821f
    add x0, sp, #64
    bl upg_sb_put
821: ldp x0, x1, [sp, #64]
    bl upg_emit_err

9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret

// =========================================================================
// Section 8: Output Renderers (JSON, Plain, Quiet, Rich TTY)
// =========================================================================

// upg_render_check(x0=ver_p, x1=ver_n, x2=avail, x3=dl_STR*, x4=flags(b0=json,b1=quiet,b2=rich))
upg_render_check:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79] fmt args
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4

    tst x23, #1                     // is_json
    b.eq 10f
    ADDR x0, upg_jc_1
    mov x1, #upg_jc_1_len
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, x20
    bl SYM(out_quoted)
    ADDR x0, upg_jc_2
    mov x1, #upg_jc_2_len
    bl SYM(out_bytes)
    cbz x21, 1f
    ADDR x0, upg_j_true
    mov x1, #upg_j_true_len
    b 2f
1:  ADDR x0, upg_j_false
    mov x1, #upg_j_false_len
2:  bl SYM(out_bytes)
    cbz x22, 3f
    ldp x9, x10, [x22]
    cbz x9, 3f
    ADDR x0, upg_jc_3
    mov x1, #upg_jc_3_len
    bl SYM(out_bytes)
    ldp x0, x1, [x22]
    bl SYM(out_quoted)
3:  ADDR x0, upg_j_end
    mov x1, #upg_j_end_len
    bl SYM(out_bytes)
    b 9f

10: tst x23, #2                     // is_quiet
    b.ne 9f
    tst x23, #4                     // is_rich
    b.eq 20f
    stp x19, x20, [sp, #64]
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x22, x0
    cbz x21, 11f
    ADDR x1, upg_rp_chk_avail
    b 12f
11: ADDR x1, upg_rp_chk_same
12: add x2, sp, #64
    bl SYM(txt_fmt)
    mov x0, #ST_BOLD
    ADDR x1, upg_rt_check
    mov x2, #upg_rt_check_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x22
    mov x2, #ST_NONE
    bl SYM(panel_out)
    b 9f

20: ADDR x0, upg_p_cur
    mov x1, #upg_p_cur_len
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
    cbz x21, 21f
    ADDR x0, upg_p_avail
    mov x1, #upg_p_avail_len
    b 22f
21: ADDR x0, upg_p_uptodate
    mov x1, #upg_p_uptodate_len
22: bl SYM(out_bytes)

9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// upg_render_dry_run(x0=inst_STR*, x1=dl_STR*, x2=would_upd, x3=flags(b0=json,b1=quiet,b2=rich))
upg_render_dry_run:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79] fmt args[4] (inst STR + dl STR)
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3

    tst x22, #1
    b.eq 10f
    ADDR x0, upg_jd_1
    mov x1, #upg_jd_1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19]
    bl SYM(out_quoted)
    ADDR x0, upg_jd_2
    mov x1, #upg_jd_2_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20]
    bl SYM(out_quoted)
    ADDR x0, upg_jd_3
    mov x1, #upg_jd_3_len
    bl SYM(out_bytes)
    cbz x21, 1f
    ADDR x0, upg_j_true
    mov x1, #upg_j_true_len
    b 2f
1:  ADDR x0, upg_j_false
    mov x1, #upg_j_false_len
2:  bl SYM(out_bytes)
    ADDR x0, upg_j_end
    mov x1, #upg_j_end_len
    bl SYM(out_bytes)
    b 9f

10: tst x22, #2
    b.ne 9f
    tst x22, #4
    b.eq 20f
    ldp x9, x10, [x19]
    stp x9, x10, [sp, #48]
    ldp x9, x10, [x20]
    stp x9, x10, [sp, #64]
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x19, x0
    cbz x21, 11f
    ADDR x1, upg_rp_dry_yes
    b 12f
11: ADDR x1, upg_rp_dry_no
12: add x2, sp, #48
    bl SYM(txt_fmt)
    mov x0, #ST_BOLD
    ADDR x1, upg_rt_dry
    mov x2, #upg_rt_dry_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x19
    mov x2, #ST_NONE
    bl SYM(panel_out)
    b 9f

20: ADDR x0, upg_p_dry1
    mov x1, #upg_p_dry1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19]
    bl SYM(out_bytes)
    ADDR x0, upg_p_dry2
    mov x1, #upg_p_dry2_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20]
    bl SYM(out_bytes)
    ADDR x0, upg_p_dry3
    mov x1, #upg_p_dry3_len
    bl SYM(out_bytes)
    cbz x21, 21f
    ADDR x0, upg_p_yes
    mov x1, #upg_p_yes_len
    b 22f
21: ADDR x0, upg_p_no_utd
    mov x1, #upg_p_no_utd_len
22: bl SYM(out_bytes)
    ADDR x0, upg_p_dry4
    mov x1, #upg_p_dry4_len
    bl SYM(out_bytes)

9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// upg_render_not_updated(x0=ver_p, x1=ver_n, x2=flags(b0=json,b1=quiet,b2=rich))
upg_render_not_updated:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63] fmt arg
    mov x19, x0
    mov x20, x1
    mov x21, x2

    tst x21, #1
    b.eq 10f
    ADDR x0, upg_ju_1
    mov x1, #upg_ju_1_len
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, x20
    bl SYM(out_quoted)
    ADDR x0, upg_ju_2_f
    mov x1, #upg_ju_2_f_len
    bl SYM(out_bytes)
    b 9f

10: tst x21, #2
    b.ne 9f
    tst x21, #4
    b.eq 20f
    stp x19, x20, [sp, #48]
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x19, x0
    ADDR x1, upg_rp_chk_same
    add x2, sp, #48
    bl SYM(txt_fmt)
    mov x0, #ST_BOLD
    ADDR x1, upg_rt_status
    mov x2, #upg_rt_status_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x19
    mov x2, #ST_NONE
    bl SYM(panel_out)
    b 9f

20: ADDR x0, upg_p_utd_1nl
    mov x1, #upg_p_utd_1nl_len
    bl SYM(out_bytes)

9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// upg_render_updated(x0=ver_p, x1=ver_n, x2=flags(b0=json,b1=quiet,b2=rich))
upg_render_updated:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..71] USB msg
    // [sp, #80..95] fmt arg
    mov x19, x0
    mov x20, x1
    mov x21, x2

    tst x21, #1
    b.eq 10f
    add x0, sp, #48
    add x1, x20, #32
    bl upg_sb_init
    add x0, sp, #48
    ADDR x1, upg_ju_msg_p
    mov x2, #upg_ju_msg_p_len
    bl upg_sb_put
    add x0, sp, #48
    mov x1, x19
    mov x2, x20
    bl upg_sb_put

    ADDR x0, upg_ju_1
    mov x1, #upg_ju_1_len
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, x20
    bl SYM(out_quoted)
    ADDR x0, upg_ju_2_t
    mov x1, #upg_ju_2_t_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #48]
    bl SYM(out_quoted)
    ADDR x0, upg_j_end
    mov x1, #upg_j_end_len
    bl SYM(out_bytes)
    b 9f

10: tst x21, #2
    b.ne 9f
    tst x21, #4
    b.eq 20f
    stp x19, x20, [sp, #80]
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x19, x0
    ADDR x1, upg_rp_done
    add x2, sp, #80
    bl SYM(txt_fmt)
    mov x0, #ST_BOLD
    ADDR x1, upg_rt_done
    mov x2, #upg_rt_done_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x19
    mov x2, #ST_NONE
    bl SYM(panel_out)
    b 9f

20: ADDR x0, upg_p_done1
    mov x1, #upg_p_done1_len
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
    ADDR x0, upg_nl
    mov x1, #upg_nl_len
    bl SYM(out_bytes)

9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// =========================================================================
// Section 9: Main Entry Point `cmd_upgrade`
// =========================================================================

// int64_t cmd_upgrade(void) -> exit status or NOT_MINE
FN(cmd_upgrade)
    sub sp, sp, #624
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  LINE (32B)
    // [sp, #128..143] url STR (NUL-terminated)
    // [sp, #144..159] tok STR (GITHUB_TOKEN / GH_TOKEN)
    // [sp, #160..175] body STR
    // [sp, #176..183] http_status u64
    // [sp, #184..207] JSONV parsed (24B)
    // [sp, #208..239] JSONV_ERR (32B)
    // [sp, #240..271] REL (32B)
    // [sp, #272..287] arch_name STR (16B)
    // [sp, #288..303] arch_url STR (16B)
    // [sp, #304..319] sha_url STR (16B)
    // [sp, #320..335] dl_body STR (archive bytes)
    // [sp, #336..351] sha_body STR (.sha256 bytes)
    // [sp, #352..367] inst_ver STR (dry-run install_version)
    // [sp, #368..383] raw_tar STR (decompressed tar)
    // [sp, #384..399] br_bin STR (extracted br binary)
    // [sp, #400..431] cur_sv SV (32B)
    // [sp, #432..463] tmp_sv SV (32B)
    // [sp, #464..487] USB scratch (24B)
    // [sp, #488..519] sha256 digest (32B)
    // [sp, #520..583] actual_hex (64B)
    // [sp, #584..647] -> wait: 584+64 = 648 > 624! Keep stack 672!

    mov x0, #CMD_UPGRADE
    add x1, sp, #96
    bl SYM(line_command)
    cbnz x0, 97f

    ldr w9, [sp, #(96 + L_NWORDS)]
    cbnz w9, 97f

    // Parse flags:
    // x19 = mode/out flags:
    //   bit 0: is_json
    //   bit 1: is_quiet
    //   bit 2: is_rich
    //   bit 3: is_check
    //   bit 4: is_dry
    //   bit 5: is_force
    // x20 = --version C-string or 0
    mov x19, #0
    bl SYM(error_is_json)
    cbz x0, 1f
    orr x19, x19, #1
1:  add x0, sp, #96
    mov w1, #OPT_QUIET
    bl SYM(line_flag)
    cbz x0, 2f
    orr x19, x19, #2
2:  add x0, sp, #96
    mov w1, #OPT_CHECK
    bl SYM(line_flag)
    cbz x0, 3f
    orr x19, x19, #8
3:  add x0, sp, #96
    mov w1, #OPT_DRY_RUN
    bl SYM(line_flag)
    cbz x0, 4f
    orr x19, x19, #16
4:  add x0, sp, #96
    mov w1, #OPT_FORCE
    bl SYM(line_flag)
    cbz x0, 5f
    orr x19, x19, #32
5:  add x0, sp, #96
    mov w1, #OPT_VERSION
    bl SYM(line_value)
    mov x20, x0

    // Check rich mode only if !json && !quiet
    tst x19, #3
    b.ne 6f
    bl SYM(rich_mode)
    tbnz x0, #63, 97f
    cbz x0, 6f
    orr x19, x19, #4

6:  // Resolve optional GITHUB_TOKEN / GH_TOKEN
    add x0, sp, #144
    bl upg_auth_token

    // Dispatch: dry_run > check > execute_upgrade (matches br_upgrade.rs order)
    tst x19, #16
    b.ne 100f
    tst x19, #8
    b.ne 200f
    b 300f

// -------------------------------------------------------------------------
// Mode 1: --dry-run (fetch /releases/latest)
// -------------------------------------------------------------------------
100:
    ADDR x0, upg_url_latest
    bl upg_c_len
    ADDR x9, upg_url_latest
    stp x9, x0, [sp, #128]
    mov x0, x9
    ADDR x1, upg_accept_api
    add x2, sp, #144
    add x3, sp, #160
    add x4, sp, #176
    bl upg_http_get
    tbnz x0, #63, 97f
    cbnz x0, 800f                   // transport error
    ldr x2, [sp, #176]
    cmp x2, #200
    b.lo 801f
    cmp x2, #300
    b.hs 801f

    ldp x0, x1, [sp, #160]
    add x2, sp, #184
    add x3, sp, #208
    bl SYM(jsonv_parse)
    cbnz x0, 802f

    add x0, sp, #184
    add x1, sp, #240
    bl upg_parse_release
    cbnz x0, 99f

    // install_version = --version if given, else latest.version
    cbz x20, 101f
    mov x0, x20
    bl upg_c_len
    stp x20, x0, [sp, #352]
    b 102f
101: ldp x9, x10, [sp, #(240 + REL_VER_P)]
    stp x9, x10, [sp, #352]

102: // would_update = is_force || version_newer(install_version, "0.7.6")
    tst x19, #32
    b.ne 103f
    ldp x0, x1, [sp, #352]
    ADDR x2, upg_cur_ver
    mov x3, #upg_cur_ver_len
    bl upg_version_newer
    mov x21, x0
    b 104f
103: mov x21, #1

104: // download_url = target asset url or "N/A"
    ldr x0, [sp, #(240 + REL_ASSETS)]
    add x1, sp, #272
    add x2, sp, #288
    bl upg_select_binary_asset
    cbnz x0, 105f
    ADDR x9, upg_na
    mov x10, #upg_na_len
    stp x9, x10, [sp, #288]
105: add x0, sp, #352
    add x1, sp, #288
    mov x2, x21
    and x3, x19, #7
    bl upg_render_dry_run
    mov x0, #0
    b 99f

// -------------------------------------------------------------------------
// Mode 2: --check (fetch /releases/latest)
// -------------------------------------------------------------------------
200:
    ADDR x0, upg_url_latest
    bl upg_c_len
    ADDR x9, upg_url_latest
    stp x9, x0, [sp, #128]
    mov x0, x9
    ADDR x1, upg_accept_api
    add x2, sp, #144
    add x3, sp, #160
    add x4, sp, #176
    bl upg_http_get
    tbnz x0, #63, 97f
    cbnz x0, 800f
    ldr x2, [sp, #176]
    cmp x2, #200
    b.lo 801f
    cmp x2, #300
    b.hs 801f

    ldp x0, x1, [sp, #160]
    add x2, sp, #184
    add x3, sp, #208
    bl SYM(jsonv_parse)
    cbnz x0, 802f

    add x0, sp, #184
    add x1, sp, #240
    bl upg_parse_release
    cbnz x0, 99f

    ldp x0, x1, [sp, #(240 + REL_VER_P)]
    ADDR x2, upg_cur_ver
    mov x3, #upg_cur_ver_len
    bl upg_version_newer
    mov x21, x0                     // update_available

    ldr x0, [sp, #(240 + REL_ASSETS)]
    add x1, sp, #272
    add x2, sp, #288
    bl upg_select_binary_asset
    // If not found, [sp, #288] has ptr=0 -> omitted in JSON!

    ldp x0, x1, [sp, #(240 + REL_VER_P)]
    mov x2, x21
    add x3, sp, #288
    and x4, x19, #7
    bl upg_render_check
    mov x0, #0
    b 99f

// -------------------------------------------------------------------------
// Mode 3: Actual Upgrade (default / --force / --version <VER>)
// -------------------------------------------------------------------------
300:
    // Print initial banner when !json && !quiet
    tst x19, #3
    b.ne 302f
    tst x19, #4
    b.ne 301f
    ADDR x0, upg_banner
    mov x1, #upg_banner_len
    bl SYM(out_bytes)
    b 302f
301: ADDR x0, upg_ri_chk
    mov x1, #upg_ri_chk_len
    bl SYM(out_bytes)

302: // Build request URL: /releases/tags/<release_tag> if --version, else /releases?per_page=100
    cbz x20, 310f
    // release_tag_for(ver): if starts with 'v', keep; else prepend 'v'
    add x0, sp, #464
    mov x1, #192
    bl upg_sb_init
    ADDR x0, upg_url_tag_pfx
    bl upg_c_len
    mov x2, x0
    add x0, sp, #464
    ADDR x1, upg_url_tag_pfx
    bl upg_sb_put
    ldrb w9, [x20]
    cmp w9, #'v'
    b.eq 303f
    mov w9, #'v'
    strb w9, [sp, #584]
    add x0, sp, #464
    add x1, sp, #584
    mov x2, #1
    bl upg_sb_put
303: mov x0, x20
    bl upg_c_len
    mov x2, x0
    add x0, sp, #464
    mov x1, x20
    bl upg_sb_put
    ldp x9, x10, [sp, #464]
    stp x9, x10, [sp, #128]

    mov x0, x9
    ADDR x1, upg_accept_api
    add x2, sp, #144
    add x3, sp, #160
    add x4, sp, #176
    bl upg_http_get
    tbnz x0, #63, 97f
    cbnz x0, 800f
    ldr x2, [sp, #176]
    cmp x2, #200
    b.lo 801f
    cmp x2, #300
    b.hs 801f

    ldp x0, x1, [sp, #160]
    add x2, sp, #184
    add x3, sp, #208
    bl SYM(jsonv_parse)
    cbnz x0, 802f

    add x0, sp, #184
    add x1, sp, #240
    bl upg_parse_release
    cbnz x0, 99f
    b 330f

310: // No --version: fetch /releases?per_page=100 (JSON array of releases)
    ADDR x0, upg_url_list
    bl upg_c_len
    ADDR x9, upg_url_list
    stp x9, x0, [sp, #128]
    mov x0, x9
    ADDR x1, upg_accept_api
    add x2, sp, #144
    add x3, sp, #160
    add x4, sp, #176
    bl upg_http_get
    tbnz x0, #63, 97f
    cbnz x0, 800f
    ldr x2, [sp, #176]
    cmp x2, #200
    b.lo 801f
    cmp x2, #300
    b.hs 801f

    ldp x0, x1, [sp, #160]
    add x2, sp, #184
    add x3, sp, #208
    bl SYM(jsonv_parse)
    cbnz x0, 802f
    ldr x9, [sp, #(184 + JV_KIND)]
    cmp x9, #JV_ARRAY
    b.ne 802f

    // Parse current semver 0.7.6 into [sp, #400]
    ADDR x0, upg_cur_ver
    mov x1, #upg_cur_ver_len
    add x2, sp, #400
    bl upg_semver_parse

    // Walk array: find first compatible newer release, else first newer release
    ldr x21, [sp, #(184 + JV_A)]    // elem ptr
    ldr x22, [sp, #(184 + JV_B)]    // remaining count
    mov x23, #0                     // first_newer JSONV*
    mov x24, #0                     // first_compat JSONV*
311: cbz x22, 315f
    add x0, sp, #240
    mov x0, x21
    add x1, sp, #240
    bl upg_parse_release
    cbnz x0, 99f
    ldp x0, x1, [sp, #(240 + REL_VER_P)]
    add x2, sp, #432
    bl upg_semver_parse
    cbz x0, 314f                    // skip non-semver tag (e.g. "nightly")
    add x0, sp, #400
    add x1, sp, #432
    bl upg_bump_is_greater
    cbz x0, 314f                    // skip <= current_version
    cbnz x23, 312f
    mov x23, x21                    // record first newer
312: cbnz x24, 314f
    add x0, sp, #400
    add x1, sp, #432
    bl upg_bump_is_compatible
    cbz x0, 314f
    mov x24, x21                    // record first compatible newer
314: add x21, x21, #JV_SIZE
    sub x22, x22, #1
    b 311b

315: cmp x24, #0
    csel x21, x24, x23, ne          // selected release JSONV* or 0
    cbnz x21, 316f
    // No newer release (including empty [] when no releases exist yet!) -> Already up to date (exit 0)
    ADDR x0, upg_cur_ver
    mov x1, #upg_cur_ver_len
    and x2, x19, #7
    bl upg_render_not_updated
    mov x0, #0
    b 99f

316: mov x0, x21
    add x1, sp, #240
    bl upg_parse_release
    cbnz x0, 99f

330: // We have selected release in [sp, #240] (REL)
    // Print "Latest version:  <ver>\n" when plain text (!json && !quiet && !rich)
    tst x19, #7
    b.ne 331f
    ADDR x0, upg_p_latest
    mov x1, #upg_p_latest_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #(240 + REL_VER_P)]
    bl SYM(out_bytes)
    ADDR x0, upg_nl
    mov x1, #upg_nl_len
    bl SYM(out_bytes)

331: // update_available = is_force || version_newer(latest_version, "0.7.6")
    tst x19, #32
    b.ne 333f
    ldp x0, x1, [sp, #(240 + REL_VER_P)]
    ADDR x2, upg_cur_ver
    mov x3, #upg_cur_ver_len
    bl upg_version_newer
    cbnz x0, 333f
    ldp x0, x1, [sp, #(240 + REL_VER_P)]
    and x2, x19, #7
    bl upg_render_not_updated
    mov x0, #0
    b 99f

333: // Print "Downloading <ver>..."
    tst x19, #3
    b.ne 335f
    tst x19, #4
    b.ne 334f
    ADDR x0, upg_p_dl1
    mov x1, #upg_p_dl1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #(240 + REL_VER_P)]
    bl SYM(out_bytes)
    ADDR x0, upg_p_dl2
    mov x1, #upg_p_dl2_len
    bl SYM(out_bytes)
    b 335f
334: ADDR x0, upg_ri_dl1
    mov x1, #upg_ri_dl1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #(240 + REL_VER_P)]
    bl SYM(out_bytes)
    ADDR x0, upg_ri_dl2
    mov x1, #upg_ri_dl2_len
    bl SYM(out_bytes)

335: // Select target archive asset
    ldr x0, [sp, #(240 + REL_ASSETS)]
    add x1, sp, #272
    add x2, sp, #288
    bl upg_select_binary_asset
    cbnz x0, 336f
    // Missing archive asset for target
    add x0, sp, #464
    mov x1, #128
    bl upg_sb_init
    add x0, sp, #464
    ADDR x1, upg_e_no_arch1
    mov x2, #upg_e_no_arch1_len
    bl upg_sb_put
    add x0, sp, #464
    ADDR x1, upg_target
    mov x2, #upg_target_len
    bl upg_sb_put
    add x0, sp, #464
    ADDR x1, upg_e_no_arch2
    mov x2, #upg_e_no_arch2_len
    bl upg_sb_put
    ldp x0, x1, [sp, #464]
    bl upg_emit_err
    b 99f

336: // Select exact <archive>.sha256 checksum asset
    ldr x0, [sp, #(240 + REL_ASSETS)]
    ldp x1, x2, [sp, #272]
    add x3, sp, #304
    bl upg_select_checksum_asset
    cbnz x0, 337f
    add x0, sp, #464
    mov x1, #256
    bl upg_sb_init
    add x0, sp, #464
    ADDR x1, upg_e_no_sha1
    mov x2, #upg_e_no_sha1_len
    bl upg_sb_put
    add x0, sp, #464
    ldp x1, x2, [sp, #272]
    bl upg_sb_put
    add x0, sp, #464
    ADDR x1, upg_e_no_sha2
    mov x2, #upg_e_no_sha2_len
    bl upg_sb_put
    add x0, sp, #464
    ldp x1, x2, [sp, #272]
    bl upg_sb_put
    add x0, sp, #464
    ADDR x1, upg_e_no_sha3
    mov x2, #upg_e_no_sha3_len
    bl upg_sb_put
    ldp x0, x1, [sp, #464]
    bl upg_emit_err
    b 99f

337: // Download archive asset
    ldp x0, x1, [sp, #288]
    bl upg_cstr_dup
    ldr x10, [sp, #296]
    stp x0, x10, [sp, #128]         // update current URL for error reporting
    ADDR x1, upg_accept_bin
    add x2, sp, #144
    add x3, sp, #320
    add x4, sp, #176
    bl upg_http_get
    tbnz x0, #63, 97f
    cbnz x0, 800f
    ldr x2, [sp, #176]
    cmp x2, #200
    b.lo 801f
    cmp x2, #300
    b.hs 801f

    // Download checksum asset
    ldp x0, x1, [sp, #304]
    bl upg_cstr_dup
    ldr x10, [sp, #312]
    stp x0, x10, [sp, #128]
    ADDR x1, upg_accept_bin
    add x2, sp, #144
    add x3, sp, #336
    add x4, sp, #176
    bl upg_http_get
    tbnz x0, #63, 97f
    cbnz x0, 800f
    ldr x2, [sp, #176]
    cmp x2, #200
    b.lo 801f
    cmp x2, #300
    b.hs 801f

    // Verify checksum text is UTF-8
    ldp x0, x1, [sp, #336]
    cbz x1, 338f
    bl SYM(k_utf8)
    cbnz x0, 338f
    ADDR x0, upg_e_sha_utf8
    mov x1, #upg_e_sha_utf8_len
    bl upg_emit_err
    b 99f

338: // Parse expected SHA-256 into arena (64 bytes in x25)
    mov x0, #64
    bl SYM(arena_alloc)
    mov x25, x0                     // expected_hex[64]
    ldp x0, x1, [sp, #336]
    ldp x2, x3, [sp, #272]
    mov x4, x25
    bl upg_parse_sha256_checksum
    cbnz x0, 339f
    add x0, sp, #464
    mov x1, #192
    bl upg_sb_init
    add x0, sp, #464
    ADDR x1, upg_e_sha_ent1
    mov x2, #upg_e_sha_ent1_len
    bl upg_sb_put
    add x0, sp, #464
    ldp x1, x2, [sp, #272]
    bl upg_sb_put
    add x0, sp, #464
    ADDR x1, upg_e_sha_ent2
    mov x2, #upg_e_sha_ent2_len
    bl upg_sb_put
    ldp x0, x1, [sp, #464]
    bl upg_emit_err
    b 99f

339: // Compute actual SHA-256 of downloaded archive & verify match BEFORE extracting!
    ldp x0, x1, [sp, #320]
    add x2, sp, #488                // digest[32]
    bl SYM(sha256)
    add x0, sp, #488
    add x1, sp, #520                // actual_hex[64]
    bl SYM(hex32)

    add x0, sp, #520
    mov x1, #64
    mov x2, x25
    mov x3, #64
    bl upg_streq_ci
    cbnz x0, 340f
    // SHA-256 mismatch -> refuse!
    add x0, sp, #464
    mov x1, #320
    bl upg_sb_init
    add x0, sp, #464
    ADDR x1, upg_e_sha_mis1
    mov x2, #upg_e_sha_mis1_len
    bl upg_sb_put
    add x0, sp, #464
    ldp x1, x2, [sp, #272]
    bl upg_sb_put
    add x0, sp, #464
    ADDR x1, upg_e_sha_mis2
    mov x2, #upg_e_sha_mis2_len
    bl upg_sb_put
    add x0, sp, #464
    mov x1, x25
    mov x2, #64
    bl upg_sb_put
    add x0, sp, #464
    ADDR x1, upg_e_sha_mis3
    mov x2, #upg_e_sha_mis3_len
    bl upg_sb_put
    add x0, sp, #464
    add x1, sp, #520
    mov x2, #64
    bl upg_sb_put
    ldp x0, x1, [sp, #464]
    bl upg_emit_err
    b 99f

340: // Extract `br` binary in memory (.tar.gz or .zip)
    ldp x0, x1, [sp, #272]
    ADDR x2, upg_ext_zip
    mov x3, #upg_ext_zip_len
    bl upg_ends_ci
    cbnz x0, 342f

    // .tar.gz: gunzip -> tar extract "br"
    ldp x0, x1, [sp, #320]
    add x2, sp, #368
    bl upg_gunzip
    tbnz x0, #63, 348f
    ldp x0, x1, [sp, #368]
    add x2, sp, #384
    bl upg_tar_extract_br
    tbnz x0, #63, 349f
    b 345f

342: // .zip: zip extract "br"
    ldp x0, x1, [sp, #320]
    add x2, sp, #384
    bl upg_zip_extract_br
    tbnz x0, #63, 349f

345: // Atomically replace own executable
    ldp x0, x1, [sp, #384]
    bl upg_self_replace
    cbnz x0, 99f

    ldp x0, x1, [sp, #(240 + REL_VER_P)]
    and x2, x19, #7
    bl upg_render_updated
    mov x0, #0
    b 99f

348: ADDR x0, upg_e_bad_arc
    mov x1, #upg_e_bad_arc_len
    bl upg_emit_err
    b 99f

349: ADDR x0, upg_e_no_br
    mov x1, #upg_e_no_br_len
    bl upg_emit_err
    b 99f

// -------------------------------------------------------------------------
// Shared error exits
// -------------------------------------------------------------------------
800: // Transport error
    ldp x0, x1, [sp, #128]
    bl upg_emit_transport_err
    b 99f

801: // Non-2xx HTTP status (x2 = status code)
    ldp x0, x1, [sp, #128]
    ldr x2, [sp, #176]
    bl upg_emit_http_err
    b 99f

802: // JSON parse error -> "ReleaseError: invalid response: <err>"
    add x0, sp, #464
    mov x1, #192
    bl upg_sb_init
    add x0, sp, #464
    ADDR x1, upg_e_invresp
    mov x2, #upg_e_invresp_len
    bl upg_sb_put
    ldp x1, x2, [sp, #208]
    cbz x1, 803f
    add x0, sp, #464
    bl upg_sb_put
803: ldp x0, x1, [sp, #464]
    bl upg_emit_err
    b 99f

97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #624
    ret
END(cmd_upgrade)

RELRO
.p2align 3
upg_curl_words:                     // without the user's own ~/.curlrc, which br doesn't read, either
    .quad upg_curl, upg_flag_q, upg_flag_sS, upg_flag_L, upg_flag_proto, upg_val_https, upg_flag_redir, upg_val_https
    .quad upg_flag_connect, upg_val_30, upg_flag_speed, upg_val_1, upg_flag_stalls, upg_val_30
    .quad upg_flag_w, upg_val_w, upg_flag_H, upg_ua, upg_flag_H, 0

NOTE_STACK
