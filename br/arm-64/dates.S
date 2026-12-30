// dates.S (arm64): flexible CLI date parsing (--due, --defer, --until, --since, --expires),
// TZif v1/v2/v3 + POSIX TZ timezone loading and evaluation (TZ, /etc/localtime),
// chrono RFC 3339 out-of-range formatting, and SQLite datetime('now') rounding (S7.3/DISC-030).
// Matches beads_rattle/src/{dates,later,changing,oenv}.rt and shell/src/{zone,changing,write}.rt.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"

// Return codes for date_parse_flexible (matching br/include/api.h)
#define DATE_OK            0
#define DATE_ERR_FORMAT    1
#define DATE_ERR_UNIT      2
#define DATE_ERR_RANGE     3
#define DATE_ERR_DST       4
#define DATE_ERR_YEAR      5
#define DATE_ERR_NO_ZONE   6

// PosixRule layout (24 bytes)
#define PR_KIND  0    // u32: 0=M(m.w.d), 1=J(1..365), 2=n(0..365)
#define PR_M     4    // u32: month 1..12
#define PR_W     8    // u32: week 1..5
#define PR_D     12   // u32: dow 0..6 or day 0..365
#define PR_TIME  16   // i64: signed rule transition seconds (default 7200)
#define PR_SIZE  24

// TZ layout (128 bytes == TZ_SIZE)
#define TZ_TRANS      0    // ptr to transition array ({ i64 at_utc; i64 utoff; }, 16 bytes each)
#define TZ_NTRANS     8    // u64
#define TZ_INIT_OFF   16   // i64 (east positive, seconds)
#define TZ_HAS_POSIX  24   // u64 (0 or 1)
#define TZ_STD_OFF    32   // i64
#define TZ_DST_OFF    40   // i64
#define TZ_HAS_DST    48   // u64 (0 or 1)
#define TZ_START      56   // PosixRule (24 bytes)
#define TZ_END        80   // PosixRule (24 bytes)
#define TZ_SIZE       128

RODATA
d_month_days:      .byte 0, 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31
d_env_tz:          .asciz "TZ="
d_path_localtime:  .asciz "/etc/localtime"
d_pfx_zoneinfo:    .asciz "/usr/share/zoneinfo/"
d_tzif_magic:      .ascii "TZif"
d_kw_today:        .ascii "today"
d_kw_yesterday:    .ascii "yesterday"
d_kw_tomorrow:     .ascii "tomorrow"
d_kw_next_week:    .ascii "next-week"
d_kw_nextweek:     .ascii "nextweek"
TEXT_LIT d_err_format,      "invalid time format (try: +1h, -7d, tomorrow, next-week, or 2025-01-15)"
TEXT_LIT d_err_unit,        "invalid unit (use m, h, d, w)"
TEXT_LIT d_err_range,       "relative duration is out of supported range"
TEXT_LIT d_err_dst,         "invalid local time around DST transition"
TEXT_LIT d_err_unparse_pfx, "unparseable datetime: "
d_suf_plus00:      .ascii "+00:00"

.p2align 3
d_c_400000:        .quad 400000
d_c_86400:         .quad 86400
d_c_146097:        .quad 146097
d_c_146097000:     .quad 146097000         // 400,000 years in days
d_c_bias_days:     .quad 146816468         // 146097000 + 719468 (days from -400000-03-01 to 1970-01-01)
d_c_sec_bias_d:    .quad 100000000000      // 10^11 days
d_c_sec_bias:      .quad 8640000000000000  // 86400 * 10^11
d_c_min_4y:        .quad -62167219200      // 0000-01-01T00:00:00Z
d_c_max_4y:        .quad 253402300799      // 9999-12-31T23:59:59Z
d_c_chrono_min:    .quad -8334632851200    // -262143-01-01T00:00:00Z
d_c_chrono_max:    .quad 8210298412799     // +262142-12-31T23:59:59Z
d_c_td_max:        .quad 9223372036854     // chrono::TimeDelta max seconds (i64::MAX / 1000)
d_c_1e9:           .quad 1000000000
d_c_1e8:           .quad 100000000
d_c_1e6:           .quad 1000000
d_c_86400000:      .quad 86400000
d_c_i64_max:       .quad 9223372036854775807
d_c_2440588:       .quad 2440588
d_c_4881175_sh30:  .quad 5241121747763200  // 4881175 << 30 (f64 sig of 2440587.5 at exp -31)
d_c_1_sh52:        .quad 4503599627370496  // 1 << 52
d_c_1_sh53:        .quad 9007199254740992  // 1 << 53

TEXT

// ============================================================================
// SECTION 1: Small pure helpers (memzero, strlen, trim, calendar math)
// ============================================================================

// d_memzero(x0=dst, x1=n)
d_memzero:
    cbz x1, 2f
1:  strb wzr, [x0], #1
    subs x1, x1, #1
    b.ne 1b
2:  ret

// d_cstr_len(x0=cstr) -> x0=len
d_cstr_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// d_trim_ws(x0=p, x1=n, x2=STR *out): trims leading and trailing Unicode White_Space (via skip_white / white).
d_trim_ws:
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

// d_eq_lower(x0=p, x1=n, x2=lower_lit, x3=lit_len) -> x0=1 if ASCII case-insensitive equal, else 0.
d_eq_lower:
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

// d_is_leap(x0=signed year >= -399999) -> w0=1 if leap, 0 else. Clobbers x1-x4.
d_is_leap:
    ADDR x1, d_c_400000
    ldr x1, [x1]
    add x1, x0, x1                  // non-negative, same mod 400
    tst x1, #3
    b.ne 9f
    mov x2, #100
    udiv x3, x1, x2
    msub x4, x3, x2, x1
    cbnz x4, 8f
    tst x3, #3
    b.ne 9f
8:  mov w0, #1
    ret
9:  mov w0, #0
    ret

// d_days_in(x0=signed year >= -399999, w1=month 1..12) -> w0=days (28..31). Clobbers x1-x4, x15.
d_days_in:
    cmp w1, #2
    b.eq 1f
    ADDR x2, d_month_days
    ldrb w0, [x2, x1]
    ret
1:  mov x15, x30
    bl d_is_leap
    add w0, w0, #28
    ret x15

// d_civil_to_unix_days(x0=signed year >= -399999, w1=month 1..12, w2=day 1..31) -> x0=signed unix days since 1970-01-01.
// Uses Hinnant's algorithm with +400000 year bias so all division is unsigned udiv. Clobbers x1-x7.
d_civil_to_unix_days:
    ADDR x3, d_c_400000
    ldr x3, [x3]
    add x0, x0, x3                  // y = year + 400000
    cmp w1, #3
    b.hs 1f
    sub x0, x0, #1                  // if m <= 2: y -= 1
    add x1, x1, #9                  // m' = m + 9 (10 or 11)
    b 2f
1:  sub x1, x1, #3                  // m' = m - 3 (0..9)
2:  mov x3, #400
    udiv x4, x0, x3                 // era
    msub x5, x4, x3, x0             // yoe (0..399)
    mov x3, #153
    mul x1, x1, x3
    add x1, x1, #2
    mov x3, #5
    udiv x1, x1, x3
    add x1, x1, x2
    sub x1, x1, #1                  // doy (0..365)
    mov x3, #365
    mul x6, x5, x3
    add x6, x6, x5, lsr #2          // + yoe/4
    mov x3, #100
    udiv x7, x5, x3
    sub x6, x6, x7                  // - yoe/100
    add x6, x6, x1                  // doe
    ADDR x3, d_c_146097
    ldr x3, [x3]
    madd x0, x4, x3, x6             // era * 146097 + doe
    ADDR x3, d_c_bias_days
    ldr x3, [x3]
    sub x0, x0, x3                  // signed unix days
    ret

// d_unix_to_days_rem(x0=signed unix_sec in [-8.6e15, +8.6e15]) -> x0=floor_div(sec, 86400), x1=rem (0..86399).
// Clobbers x2-x5.
d_unix_to_days_rem:
    ADDR x2, d_c_sec_bias
    ldr x3, [x2]
    add x0, x0, x3
    ADDR x2, d_c_86400
    ldr x4, [x2]
    udiv x5, x0, x4
    msub x1, x5, x4, x0
    ADDR x2, d_c_sec_bias_d
    ldr x3, [x2]
    sub x0, x5, x3
    ret

// d_unix_days_to_civil(x0=signed unix_days >= -146816468) -> x0=signed year, w1=month (1..12), w2=day (1..31).
// Clobbers x3-x11.
d_unix_days_to_civil:
    ADDR x3, d_c_bias_days
    ldr x3, [x3]
    add x0, x0, x3                  // z >= 0
    ADDR x3, d_c_146097
    ldr x4, [x3]
    udiv x5, x0, x4                 // era
    msub x6, x5, x4, x0             // doe (0..146096)
    mov x3, #1460
    udiv x7, x6, x3
    mov x3, #36524
    udiv x8, x6, x3
    sub x3, x4, #1                  // 146096
    cmp x6, x3
    cset x9, eq
    sub x10, x6, x7
    add x10, x10, x8
    sub x10, x10, x9
    mov x3, #365
    udiv x10, x10, x3               // yoe (0..399)
    mov x3, #400
    madd x11, x5, x3, x10           // y_shifted = era*400 + yoe
    mov x3, #365
    mul x7, x10, x3
    add x7, x7, x10, lsr #2
    mov x3, #100
    udiv x8, x10, x3
    sub x7, x7, x8
    sub x7, x6, x7                  // doy (0..365)
    mov x3, #5
    mul x8, x7, x3
    add x8, x8, #2
    mov x3, #153
    udiv x8, x8, x3                 // mp (0..11)
    mul x9, x8, x3
    add x9, x9, #2
    mov x3, #5
    udiv x9, x9, x3
    sub x2, x7, x9
    add x2, x2, #1                  // day (1..31)
    ADDR x3, d_c_400000
    ldr x3, [x3]
    sub x0, x11, x3
    cmp x8, #10
    b.lo 1f
    sub x1, x8, #9                  // month 1..2
    add x0, x0, #1
    ret
1:  add x1, x8, #3                  // month 3..12
    ret

// ============================================================================
// SECTION 2: POSIX TZ parser & TZif v1/v2/v3 parser + tz_load / tz_offset_at / tz_local_to_utc
// ============================================================================

// d_skip_abbr(x0=p, x1=n, x2=i) -> x0=new_i or -1. Clobbers x3-x6.
d_skip_abbr:
    cmp x2, x1
    b.hs 9f
    ldrb w3, [x0, x2]
    cmp w3, #'<'
    b.eq 5f
    // Unquoted: 3+ ASCII letters
    mov x4, #0                      // count
1:  cmp x2, x1
    b.hs 2f
    ldrb w3, [x0, x2]
    orr w5, w3, #0x20
    sub w5, w5, #'a'
    cmp w5, #25
    b.hi 2f
    add x2, x2, #1
    add x4, x4, #1
    b 1b
2:  cmp x4, #3
    b.lo 9f
    mov x0, x2
    ret
5:  // Quoted <...>: 3+ chars in [A-Za-z0-9+-], ended by '>'
    add x2, x2, #1
    mov x4, #0
6:  cmp x2, x1
    b.hs 9f
    ldrb w3, [x0, x2]
    cmp w3, #'>'
    b.eq 7f
    sub w5, w3, #'0'
    cmp w5, #9
    b.ls 61f
    orr w5, w3, #0x20
    sub w5, w5, #'a'
    cmp w5, #25
    b.ls 61f
    cmp w3, #'+'
    b.eq 61f
    cmp w3, #'-'
    b.ne 9f
61: add x2, x2, #1
    add x4, x4, #1
    b 6b
7:  cmp x4, #3
    b.lo 9f
    add x0, x2, #1
    ret
9:  mov x0, #-1
    ret

// d_parse_small_num(x0=p, x1=n, x2=i, x3=max_d, x4=cap) -> x0=new_i (or -1), x1=val.
// Clobbers x5-x8.
d_parse_small_num:
    cmp x2, x1
    b.hs 9f
    mov x5, #0                      // digits
    mov x6, #0                      // acc
    mov x7, #10
1:  cmp x2, x1
    b.hs 2f
    cmp x5, x3
    b.hs 2f
    ldrb w8, [x0, x2]
    sub w8, w8, #'0'
    cmp w8, #9
    b.hi 2f
    madd x6, x6, x7, x8
    add x2, x2, #1
    add x5, x5, #1
    b 1b
2:  cbz x5, 9f
    cmp x6, x4
    b.hi 9f
    mov x0, x2
    mov x1, x6
    ret
9:  mov x0, #-1
    ret

// d_parse_hms(x0=p, x1=n, x2=i, x3=max_hd, x4=cap_h) -> x0=new_i (or -1), x1=is_neg(0/1), x2=secs.
d_parse_hms:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // i
    mov x22, #0                     // is_neg
    cmp x21, x20
    b.hs 9f
    ldrb w9, [x19, x21]
    cmp w9, #'-'
    b.eq 1f
    cmp w9, #'+'
    b.ne 2f
    add x21, x21, #1
    b 2f
1:  mov x22, #1
    add x21, x21, #1
2:  mov x0, x19
    mov x1, x20
    mov x2, x21
    // x3 = max_hd, x4 = cap_h already set
    bl d_parse_small_num
    tbnz x0, #63, 9f
    mov x21, x0
    mov x9, #3600
    mul x23, x1, x9                 // secs = h * 3600
    // Optional :MM
    cmp x21, x20
    b.hs 8f
    ldrb w9, [x19, x21]
    cmp w9, #':'
    b.ne 8f
    add x2, x21, #1
    mov x0, x19
    mov x1, x20
    mov x3, #2
    mov x4, #59
    bl d_parse_small_num
    tbnz x0, #63, 9f
    mov x21, x0
    mov x9, #60
    madd x23, x1, x9, x23           // secs += m * 60
    // Optional :SS
    cmp x21, x20
    b.hs 8f
    ldrb w9, [x19, x21]
    cmp w9, #':'
    b.ne 8f
    add x2, x21, #1
    mov x0, x19
    mov x1, x20
    mov x3, #2
    mov x4, #59
    bl d_parse_small_num
    tbnz x0, #63, 9f
    mov x21, x0
    add x23, x23, x1                // secs += s
8:  mov x0, x21
    mov x1, x22
    mov x2, x23
    b 10f
9:  mov x0, #-1
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// d_parse_posix_rule(x0=p, x1=n, x2=i, x3=PosixRule *out) -> x0=new_i or -1.
d_parse_posix_rule:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // i
    mov x22, x3                     // out
    str xzr, [x22, #0]
    str xzr, [x22, #8]
    mov x9, #7200                   // default 02:00:00
    str x9, [x22, #PR_TIME]
    cmp x21, x20
    b.hs 9f
    ldrb w9, [x19, x21]
    cmp w9, #'M'
    b.eq 1f
    cmp w9, #'m'
    b.eq 1f
    cmp w9, #'J'
    b.eq 2f
    // Julian 0..365 (kind = 2)
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, #3
    mov x4, #365
    bl d_parse_small_num
    tbnz x0, #63, 9f
    mov x21, x0
    mov w9, #2
    str w9, [x22, #PR_KIND]
    str w1, [x22, #PR_D]
    b 5f
2:  // J1..J365 (kind = 1)
    mov x0, x19
    mov x1, x20
    add x2, x21, #1
    mov x3, #3
    mov x4, #365
    bl d_parse_small_num
    tbnz x0, #63, 9f
    cbz x1, 9f                      // J0 invalid
    mov x21, x0
    mov w9, #1
    str w9, [x22, #PR_KIND]
    str w1, [x22, #PR_D]
    b 5f
1:  // Mm.w.d (kind = 0)
    mov x0, x19
    mov x1, x20
    add x2, x21, #1
    mov x3, #2
    mov x4, #12
    bl d_parse_small_num
    tbnz x0, #63, 9f
    cbz x1, 9f
    mov x21, x0
    str w1, [x22, #PR_M]
    cmp x21, x20
    b.hs 9f
    ldrb w9, [x19, x21]
    cmp w9, #'.'
    b.ne 9f
    mov x0, x19
    mov x1, x20
    add x2, x21, #1
    mov x3, #1
    mov x4, #5
    bl d_parse_small_num
    tbnz x0, #63, 9f
    cbz x1, 9f
    mov x21, x0
    str w1, [x22, #PR_W]
    cmp x21, x20
    b.hs 9f
    ldrb w9, [x19, x21]
    cmp w9, #'.'
    b.ne 9f
    mov x0, x19
    mov x1, x20
    add x2, x21, #1
    mov x3, #1
    mov x4, #6
    bl d_parse_small_num
    tbnz x0, #63, 9f
    mov x21, x0
    str w1, [x22, #PR_D]
    str wzr, [x22, #PR_KIND]
5:  // Optional /time
    cmp x21, x20
    b.hs 8f
    ldrb w9, [x19, x21]
    cmp w9, #'/'
    b.ne 8f
    mov x0, x19
    mov x1, x20
    add x2, x21, #1
    mov x3, #3
    mov x4, #167
    bl d_parse_hms
    tbnz x0, #63, 9f
    mov x21, x0
    // Cap |time| <= 604799 (167:59:59)
    movz x9, #0x3a7f
    movk x9, #0x9, lsl #16          // 604799
    cmp x2, x9
    b.hi 9f
    cbz x1, 51f
    neg x2, x2
51: str x2, [x22, #PR_TIME]
8:  mov x0, x21
    b 10f
9:  mov x0, #-1
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// d_parse_posix_into(x0=p, x1=n, x2=TZ *out): parses POSIX TZ string into out's POSIX fields
// WITHOUT zeroing TZ_TRANS/TZ_NTRANS/TZ_INIT_OFF. Returns 0 on success, NOT_MINE on error.
d_parse_posix_into:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out
    // Empty string -> UTC
    cbnz x20, 1f
    mov x9, #1
    str x9, [x21, #TZ_HAS_POSIX]
    str xzr, [x21, #TZ_STD_OFF]
    str xzr, [x21, #TZ_DST_OFF]
    str xzr, [x21, #TZ_HAS_DST]
    mov x0, #0
    b 99f
1:  mov x2, #0
    bl d_skip_abbr
    tbnz x0, #63, 95f
    mov x2, x0
    mov x0, x19
    mov x1, x20
    mov x3, #2
    mov x4, #24
    bl d_parse_hms
    tbnz x0, #63, 95f
    mov x22, x0                     // cursor after std offset
    // Reject |std_off| >= 86400 (chrono::FixedOffset max is 86399)
    ADDR x9, d_c_86400
    ldr x9, [x9]
    cmp x2, x9
    b.hs 95f
    // POSIX sign inverted: is_neg=1 -> +secs, is_neg=0 -> -secs
    cbnz x1, 11f
    neg x2, x2
11: mov x23, x2                     // std_off
    str x23, [x21, #TZ_STD_OFF]
    cmp x22, x20
    b.ne 2f
    // Fixed offset, no DST
    str x23, [x21, #TZ_DST_OFF]
    str xzr, [x21, #TZ_HAS_DST]
    mov x9, #1
    str x9, [x21, #TZ_HAS_POSIX]
    mov x0, #0
    b 99f
2:  // DST abbreviation
    mov x0, x19
    mov x1, x20
    mov x2, x22
    bl d_skip_abbr
    tbnz x0, #63, 95f
    mov x22, x0
    cmp x22, x20
    b.eq 21f
    ldrb w9, [x19, x22]
    cmp w9, #','
    b.ne 22f
21: // Default dst_off = std_off + 3600
    add x24, x23, #3600
    // Verify |dst_off| < 86400
    cmp x24, #0
    cneg x10, x24, lt
    ADDR x9, d_c_86400
    ldr x9, [x9]
    cmp x10, x9
    b.hs 95f
    b 3f
22: mov x0, x19
    mov x1, x20
    mov x2, x22
    mov x3, #2
    mov x4, #24
    bl d_parse_hms
    tbnz x0, #63, 95f
    mov x22, x0
    ADDR x9, d_c_86400
    ldr x9, [x9]
    cmp x2, x9
    b.hs 95f
    cbnz x1, 23f
    neg x2, x2
23: mov x24, x2                     // dst_off
3:  str x24, [x21, #TZ_DST_OFF]
    mov x9, #1
    str x9, [x21, #TZ_HAS_DST]
    cmp x22, x20
    b.ne 4f
    // Default US DST rules: M3.2.0/02:00:00, M11.1.0/02:00:00
    add x9, x21, #TZ_START
    str wzr, [x9, #PR_KIND]
    mov w10, #3
    str w10, [x9, #PR_M]
    mov w10, #2
    str w10, [x9, #PR_W]
    str wzr, [x9, #PR_D]
    mov x10, #7200
    str x10, [x9, #PR_TIME]
    add x9, x21, #TZ_END
    str wzr, [x9, #PR_KIND]
    mov w10, #11
    str w10, [x9, #PR_M]
    mov w10, #1
    str w10, [x9, #PR_W]
    str wzr, [x9, #PR_D]
    mov x10, #7200
    str x10, [x9, #PR_TIME]
    mov x9, #1
    str x9, [x21, #TZ_HAS_POSIX]
    mov x0, #0
    b 99f
4:  // Explicit ,start,end rules
    ldrb w9, [x19, x22]
    cmp w9, #','
    b.ne 95f
    mov x0, x19
    mov x1, x20
    add x2, x22, #1
    add x3, x21, #TZ_START
    bl d_parse_posix_rule
    tbnz x0, #63, 95f
    mov x22, x0
    cmp x22, x20
    b.hs 95f
    ldrb w9, [x19, x22]
    cmp w9, #','
    b.ne 95f
    mov x0, x19
    mov x1, x20
    add x2, x22, #1
    add x3, x21, #TZ_END
    bl d_parse_posix_rule
    tbnz x0, #63, 95f
    cmp x0, x20
    b.ne 95f
    mov x9, #1
    str x9, [x21, #TZ_HAS_POSIX]
    mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t tz_parse_posix(const uint8_t *p, uint64_t n, TZ *out)
FN(tz_parse_posix)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x21
    mov x1, #TZ_SIZE
    bl d_memzero
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl d_parse_posix_into
    cbnz x0, 1f
    ldr x9, [x21, #TZ_STD_OFF]
    str x9, [x21, #TZ_INIT_OFF]
1:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(tz_parse_posix)

// d_be32(x0=base, x1=off) -> w0=u32 (unsigned, zero-extended to x0)
d_be32:
    ldr w0, [x0, x1]
    rev w0, w0
    ret

// d_parse_tzif_block(x0=p, x1=n, x2=start, x3=is64, x4=TZ *out) -> 0 or NOT_MINE
d_parse_tzif_block:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96] = end_blk, [sp, #104] = is64
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // start
    str x3, [sp, #104]              // is64
    mov x22, x4                     // out
    add x9, x21, #44
    cmp x20, x9
    b.lo 95f
    // Load header counts: isut(+20), isstd(+24), leap(+28), timecnt(+32), typecnt(+36), charcnt(+40)
    add x9, x19, x21
    ldr w23, [x9, #32]
    rev w23, w23                    // x23 = timecnt
    ldr w24, [x9, #36]
    rev w24, w24                    // x24 = typecnt
    ldr w10, [x9, #40]
    rev w10, w10                    // x10 = charcnt
    ldr w11, [x9, #28]
    rev w11, w11                    // x11 = leapcnt
    ldr w12, [x9, #24]
    rev w12, w12                    // x12 = isstdcnt
    ldr w13, [x9, #20]
    rev w13, w13                    // x13 = isutcnt
    // Sanity bounds (matching oenv.rt)
    mov x14, #10000
    cmp x23, x14
    b.hi 95f
    cbz x24, 95f
    mov x14, #1000
    cmp x24, x14
    b.hi 95f
    cmp x11, x14
    b.hi 95f
    cmp x12, x14
    b.hi 95f
    cmp x13, x14
    b.hi 95f
    mov x14, #65536
    cmp x10, x14
    b.hi 95f
    // Compute offsets: times_off, idx_off, types_off, end_blk
    ldr x15, [sp, #104]             // is64
    add x25, x21, #44               // x25 = times_off
    mov x14, #4
    mov x9, #8
    cmp x15, #0
    csel x14, x9, x14, ne           // t_sz = is64 ? 8 : 4
    madd x26, x23, x14, x25         // x26 = idx_off
    add x27, x26, x23               // x27 = types_off
    mov x14, #6
    madd x9, x24, x14, x27          // + typecnt * 6
    add x9, x9, x10                 // + charcnt
    mov x14, #8
    mov x10, #12
    cmp x15, #0
    csel x14, x10, x14, ne          // l_sz = is64 ? 12 : 8
    madd x9, x11, x14, x9           // + leapcnt * l_sz
    add x9, x9, x12                 // + isstdcnt
    add x9, x9, x13                 // x9 = end_blk
    cmp x20, x9
    b.lo 95f
    str x9, [sp, #96]

    // Validate all ttinfo offsets (|utoff| <= 99999) and pick init_off (first isdst==0, else ttinfo[0])
    mov x10, #0                     // k
    mov x11, #0                     // found_std
    mov x12, #0                     // init_off
    movz x14, #0x869f
    movk x14, #1, lsl #16           // 99999
1:  cmp x10, x24
    b.hs 2f
    mov x13, #6
    madd x13, x10, x13, x27         // types_off + k*6
    ldr w15, [x19, x13]
    rev w15, w15
    sxtw x15, w15                   // signed utoff
    cmp x15, #0
    cneg x9, x15, lt
    cmp x9, x14
    b.hi 95f
    cbnz x10, 11f
    mov x12, x15                    // default ttinfo[0]
11: cbnz x11, 12f
    add x13, x13, #4
    ldrb w9, [x19, x13]             // isdst
    cbnz w9, 12f
    mov x12, x15
    mov x11, #1
12: add x10, x10, #1
    b 1b
2:  str x12, [x22, #TZ_INIT_OFF]
    str x23, [x22, #TZ_NTRANS]
    cbz x23, 5f
    // Allocate transitions array: timecnt * 16 bytes
    lsl x0, x23, #4
    bl SYM(arena_alloc)
    str x0, [x22, #TZ_TRANS]
    mov x28, x0                     // dst
    ldr x15, [sp, #104]             // is64
    mov x10, #0                     // k
3:  cmp x10, x23
    b.hs 5f
    add x9, x26, x10
    ldrb w11, [x19, x9]             // type index
    cmp x11, x24
    b.hs 95f
    mov x12, #6
    madd x12, x11, x12, x27
    ldr w13, [x19, x12]
    rev w13, w13
    sxtw x13, w13                   // utoff
    cbz x15, 31f
    add x9, x25, x10, lsl #3
    ldr x14, [x19, x9]
    rev x14, x14                    // signed i64 at_utc
    b 32f
31: add x9, x25, x10, lsl #2
    ldr w14, [x19, x9]
    rev w14, w14
    sxtw x14, w14                   // signed i32 -> i64 at_utc
32: stp x14, x13, [x28], #16
    add x10, x10, #1
    b 3b

5:  // Optional v2/v3 POSIX TZ footer: \n<posix>\n starting at end_blk
    ldr x15, [sp, #104]
    cbz x15, 8f
    ldr x9, [sp, #96]               // end_blk
    add x10, x9, #1
    cmp x10, x20
    b.hs 8f
    ldrb w11, [x19, x9]
    cmp w11, #10
    b.ne 8f
    mov x11, x10
6:  cmp x11, x20
    b.hs 8f
    ldrb w12, [x19, x11]
    cmp w12, #10
    b.eq 7f
    add x11, x11, #1
    b 6b
7:  cmp x11, x10
    b.ls 8f
    add x0, x19, x10
    sub x1, x11, x10
    mov x2, x22
    bl d_parse_posix_into
    // If footer didn't parse, leave TZ_HAS_POSIX = 0 (matches oenv.rt)
8:  mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// int64_t tz_parse_tzif(const uint8_t *p, uint64_t n, TZ *out)
FN(tz_parse_tzif)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out
    mov x0, x21
    mov x1, #TZ_SIZE
    bl d_memzero
    cmp x20, #44
    b.lo 95f
    ldr w9, [x19]
    ADDR x10, d_tzif_magic
    ldr w10, [x10]
    cmp w9, w10
    b.ne 95f
    ldrb w9, [x19, #4]              // version
    cbz w9, 2f
    cmp w9, #'2'
    b.eq 1f
    cmp w9, #'3'
    b.ne 95f
1:  // v2/v3: compute v2_start over v1 block
    ldr w10, [x19, #32]
    rev w10, w10                    // timecnt
    ldr w11, [x19, #36]
    rev w11, w11                    // typecnt
    ldr w12, [x19, #40]
    rev w12, w12                    // charcnt
    ldr w13, [x19, #28]
    rev w13, w13                    // leapcnt
    ldr w14, [x19, #24]
    rev w14, w14                    // isstdcnt
    ldr w15, [x19, #20]
    rev w15, w15                    // isutcnt
    mov x9, #10000
    cmp x10, x9
    b.hi 95f
    cbz x11, 95f
    mov x9, #1000
    cmp x11, x9
    b.hi 95f
    cmp x13, x9
    b.hi 95f
    cmp x14, x9
    b.hi 95f
    cmp x15, x9
    b.hi 95f
    mov x9, #65536
    cmp x12, x9
    b.hi 95f
    // v2_start = 44 + timecnt*5 + typecnt*6 + charcnt + leapcnt*8 + isstdcnt + isutcnt
    mov x9, #44
    add x9, x9, x10
    add x9, x9, x10, lsl #2         // + timecnt*5
    mov x10, #6
    madd x9, x11, x10, x9           // + typecnt*6
    add x9, x9, x12                 // + charcnt
    add x9, x9, x13, lsl #3         // + leapcnt*8
    add x9, x9, x14                 // + isstdcnt
    add x9, x9, x15                 // + isutcnt
    add x10, x9, #44
    cmp x20, x10
    b.lo 95f
    ldr w11, [x19, x9]
    ADDR x12, d_tzif_magic
    ldr w12, [x12]
    cmp w11, w12
    b.ne 95f
    mov x0, x19
    mov x1, x20
    mov x2, x9
    mov x3, #1                      // is64 = 1
    mov x4, x21
    bl d_parse_tzif_block
    b 99f
2:  // v1
    mov x0, x19
    mov x1, x20
    mov x2, #0
    mov x3, #0                      // is64 = 0
    mov x4, x21
    bl d_parse_tzif_block
    b 99f
95: mov x0, #NOT_MINE
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(tz_parse_tzif)

// d_load_zone_file(x0=name_cstr, x1=TZ *out) -> 0 or NOT_MINE.
d_load_zone_file:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63]: STR file
    mov x19, x0                     // name
    mov x20, x1                     // out
    ldrb w9, [x19]
    cbz w9, 95f
    cmp w9, #'/'
    b.eq 2f
    // Build "/usr/share/zoneinfo/" + name in arena
    mov x0, x19
    bl d_cstr_len
    mov x21, x0
    add x0, x21, #24
    bl SYM(arena_alloc)
    mov x9, x0
    ADDR x10, d_pfx_zoneinfo
1:  ldrb w11, [x10], #1
    cbz w11, 15f
    strb w11, [x9], #1
    b 1b
15: mov x10, x19
16: ldrb w11, [x10], #1
    strb w11, [x9], #1
    cbnz w11, 16b
    mov x19, x0
2:  mov x0, x19
    add x1, sp, #48
    bl SYM(file_map)
    tbnz x0, #63, 95f
    ldp x0, x1, [sp, #48]
    mov x2, x20
    bl SYM(tz_parse_tzif)
    b 99f
95: mov x0, #NOT_MINE
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t tz_load(TZ *out): loads local zone from TZ (zoneinfo or POSIX) else /etc/localtime. 0 or NOT_MINE.
FN(tz_load)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
#ifdef OS_WIN
    mov x19, x0
    mov x1, #TZ_SIZE
    bl d_memzero
    mov x9, #1
    str x9, [x19, #TZ_HAS_POSIX]    // d_posix_offset_at fills in the rules of the year that it is asked about
    mov x0, #0
    b 99f
#endif
    // [sp, #32..47]: STR local_file
    mov x19, x0                     // out
    ADDR x0, d_env_tz
    bl SYM(env_find)
    cbz x0, 5f                      // TZ unset -> /etc/localtime
    mov x20, x0
    ldrb w9, [x20]
    cbnz w9, 1f
    // Empty TZ="" -> UTC
    mov x0, x19
    mov x1, #TZ_SIZE
    bl d_memzero
    mov x9, #1
    str x9, [x19, #TZ_HAS_POSIX]
    mov x0, #0
    b 99f
1:  cmp w9, #':'
    b.ne 2f
    // TZ=:name -> zoneinfo file only, else /etc/localtime
    add x0, x20, #1
    mov x1, x19
    bl d_load_zone_file
    cbz x0, 99f
    b 5f
2:  // TZ=name -> try zoneinfo file, else POSIX rule, else /etc/localtime
    mov x0, x20
    mov x1, x19
    bl d_load_zone_file
    cbz x0, 99f
    mov x0, x20
    bl d_cstr_len
    mov x1, x0
    mov x0, x20
    mov x2, x19
    bl SYM(tz_parse_posix)
    cbz x0, 99f
5:  // Fallback: /etc/localtime
    ADDR x0, d_path_localtime
    add x1, sp, #32
    bl SYM(file_map)
    tbnz x0, #63, 95f
    ldp x0, x1, [sp, #32]
    mov x2, x19
    bl SYM(tz_parse_tzif)
    b 99f
95: mov x0, #NOT_MINE
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(tz_load)

// d_rule_utc_at(x0=signed year, x1=const PosixRule *r, x2=int64_t off) -> x0=signed UTC sec.
d_rule_utc_at:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // year
    mov x20, x1                     // r
    mov x21, x2                     // off
    ldr w9, [x20, #PR_KIND]
    cbnz w9, 2f
    // M(m.w.d)
    ldr w22, [x20, #PR_M]
    mov x0, x19
    mov w1, w22
    mov w2, #1
    bl d_civil_to_unix_days
    mov x23, x0                     // z_first (signed unix days)
    // wd_first = (z_first + BIAS_DAYS + 3) % 7
    ADDR x9, d_c_bias_days
    ldr x9, [x9]
    add x9, x23, x9
    add x9, x9, #3
    mov x10, #7
    udiv x11, x9, x10
    msub x11, x11, x10, x9          // wd_first (0..6)
    ldr w12, [x20, #PR_D]
    add x12, x12, #7
    sub x12, x12, x11
    udiv x11, x12, x10
    msub x12, x11, x10, x12         // delta (0..6)
    ldr w13, [x20, #PR_W]
    sub x13, x13, #1
    madd x12, x13, x10, x12
    add x22, x12, #1                // raw_dom = 1 + delta + (w-1)*7
    mov x0, x19
    ldr w1, [x20, #PR_M]
    bl d_days_in
    cmp x22, x0
    b.ls 1f
    sub x22, x22, #7
1:  add x0, x23, x22
    sub x0, x0, #1                  // rule_day (unix days)
    b 5f
2:  // J(1..365) or n(0..365)
    mov x0, x19
    mov w1, #1
    mov w2, #1
    bl d_civil_to_unix_days
    mov x23, x0                     // z0 = Jan 1 unix days
    ldr w9, [x20, #PR_KIND]
    ldr w22, [x20, #PR_D]
    cmp w9, #2
    b.eq 3f
    // kind == 1 (Jn): leap && d >= 60 -> z0 + d, else z0 + d - 1
    cmp w22, #60
    b.lo 21f
    mov x0, x19
    bl d_is_leap
    cbnz w0, 3f
21: sub x22, x22, #1
3:  add x0, x23, x22
5:  // rule_utc = rule_day * 86400 + r->time - off
    ADDR x9, d_c_86400
    ldr x9, [x9]
    mul x0, x0, x9
    ldr x10, [x20, #PR_TIME]
    add x0, x0, x10
    sub x0, x0, x21
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

#ifdef OS_WIN
// d_win_rule(x0 = SYSTEMTIME of a TIME_ZONE_INFORMATION, x1 = PosixRule *to): month, which of its weekdays, and the time of day (leaf)
d_win_rule:
    str wzr, [x1, #PR_KIND]
    ldrh w3, [x0, #2]
    str w3, [x1, #PR_M]
    ldrh w3, [x0, #4]
    str w3, [x1, #PR_D]
    ldrh w3, [x0, #6]
    str w3, [x1, #PR_W]
    ldrh w3, [x0, #8]
    mov x4, #60
    ldrh w5, [x0, #10]
    madd x3, x3, x4, x5
    ldrh w5, [x0, #12]
    madd x3, x3, x4, x5
    str x3, [x1, #PR_TIME]
    ret

// d_win_zone(x0 = TZ *, x1 = a UTC second): the system's rules for that year go into it. What isn't a pair of rules is kept in d_win_odd: no answer then
d_win_zone:
    stp x29, x30, [sp, #-224]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #48]: TIME_ZONE_INFORMATION, 172 bytes: Bias 0, StandardDate 68, StandardBias 84, DaylightDate 152, DaylightBias 168
    mov x19, x0
    ADDR x9, d_c_chrono_min
    ldr x9, [x9]
    cmp x1, x9
    b.lt 9f
    ADDR x9, d_c_chrono_max
    ldr x9, [x9]
    cmp x1, x9
    b.gt 9f
    mov x0, x1
    bl d_unix_to_days_rem
    bl d_unix_days_to_civil
    mov x9, #1601
    cmp x0, x9
    csel x0, x9, x0, lt
    mov x9, #30827
    cmp x0, x9
    csel x0, x9, x0, gt
    add x1, sp, #48
    bl SYM(sys_zone_of_year)
    cbnz x0, 8f
    mov x11, #-60                   // minutes to the west
    ldrsw x9, [sp, #48]
    ldrsw x10, [sp, #(48 + 84)]
    add x10, x10, x9
    mul x10, x10, x11
    str x10, [x19, #TZ_STD_OFF]
    ldrsw x10, [sp, #(48 + 168)]
    add x10, x10, x9
    mul x10, x10, x11
    str x10, [x19, #TZ_DST_OFF]
    str xzr, [x19, #TZ_HAS_DST]
    ldrh w9, [sp, #(48 + 68)]
    ldrh w10, [sp, #(48 + 152)]
    orr w9, w9, w10
    cbnz w9, 8f                     // a date of one year
    ldrh w9, [sp, #(48 + 68 + 2)]
    ldrh w10, [sp, #(48 + 152 + 2)]
    orr w11, w9, w10
    cbz w11, 9f                     // the same time the whole year
    cbz w9, 8f
    cbz w10, 8f
    add x0, sp, #(48 + 152)
    add x1, x19, #TZ_START
    bl d_win_rule
    add x0, sp, #(48 + 68)
    add x1, x19, #TZ_END
    bl d_win_rule
    mov x9, #1
    str x9, [x19, #TZ_HAS_DST]
    b 9f
8:  ADDR x9, SYM(d_win_odd)
    mov x10, #1
    str x10, [x9]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #224
    ret
BSS_SYM(d_win_odd, 8, 3)
TEXT
#endif

// d_posix_offset_at(x0=const TZ *tz, x1=int64_t utc_sec) -> x0=int64_t utoff
d_posix_offset_at:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // tz
    mov x20, x1                     // utc_sec
#ifdef OS_WIN
    bl d_win_zone
#endif
    ldr x9, [x19, #TZ_HAS_DST]
    cbz x9, 9f
    // Check chrono-ish range so arithmetic never overflows
    ADDR x9, d_c_chrono_min
    ldr x9, [x9]
    cmp x20, x9
    b.lt 9f
    ADDR x9, d_c_chrono_max
    ldr x9, [x9]
    cmp x20, x9
    b.gt 9f
    ldr x21, [x19, #TZ_STD_OFF]
    add x0, x20, x21                // local_std
    bl d_unix_to_days_rem
    bl d_unix_days_to_civil         // x0 = year
    mov x22, x0
    add x1, x19, #TZ_START
    mov x2, x21
    bl d_rule_utc_at
    mov x23, x0                     // start_u
    mov x0, x22
    add x1, x19, #TZ_END
    ldr x2, [x19, #TZ_DST_OFF]
    bl d_rule_utc_at
    mov x24, x0                     // end_u
    cmp x23, x24
    b.gt 2f
    // Northern hemisphere (start_u <= end_u): in_dst iff start_u <= utc < end_u
    cmp x20, x23
    b.lt 9f
    cmp x20, x24
    b.ge 9f
    ldr x0, [x19, #TZ_DST_OFF]
    b 10f
2:  // Southern hemisphere / negative DST (start_u > end_u): in_dst iff utc >= start_u || utc < end_u
    cmp x20, x23
    b.ge 3f
    cmp x20, x24
    b.ge 9f
3:  ldr x0, [x19, #TZ_DST_OFF]
    b 10f
9:  ldr x0, [x19, #TZ_STD_OFF]
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t tz_offset_at(const TZ *tz, int64_t utc_sec)
FN(tz_offset_at)
    ldr x2, [x0, #TZ_NTRANS]
    cbz x2, 5f
    ldr x3, [x0, #TZ_TRANS]
    sub x4, x2, #1
    lsl x5, x4, #4
    ldr x6, [x3, x5]                // last_at
    cmp x1, x6
    b.ge 5f
    // utc_sec < last_at: check before first transition
    ldr x6, [x3]                    // trans[0].at
    cmp x1, x6
    b.lt 4f
    // Binary search greatest i in [0, ntrans-2] with trans[i].at <= utc_sec
    mov x6, #0                      // lo
    mov x7, x4                      // hi (exclusive upper bound: trans[hi].at > utc_sec)
1:  add x8, x6, #1
    cmp x8, x7
    b.hs 3f
    add x8, x6, x7
    lsr x8, x8, #1                  // mid
    lsl x9, x8, #4
    ldr x10, [x3, x9]
    cmp x10, x1
    b.gt 2f
    mov x6, x8
    b 1b
2:  mov x7, x8
    b 1b
3:  lsl x9, x6, #4
    add x9, x9, #8
    ldr x0, [x3, x9]
    ret
4:  ldr x0, [x0, #TZ_INIT_OFF]
    ret
5:  // utc_sec >= last_at (or ntrans == 0)
    ldr x4, [x0, #TZ_HAS_POSIX]
    cbnz x4, d_posix_offset_at      // tail call
    cbz x2, 4b
    sub x4, x2, #1
    lsl x5, x4, #4
    add x5, x5, #8
    ldr x0, [x3, x5]
    ret
END(tz_offset_at)

// d_find_latest_utc(x0=const TZ *tz, x1=int64_t local_sec, x2=int64_t *utc_out) -> x0=1 if found, 0 else.
d_find_latest_utc:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // tz
    mov x20, x1                     // local_sec
    mov x21, x2                     // utc_out
    mov x22, #0                     // found = 0
    mov x23, #0                     // best_utc
    // Probe 5 deltas: -86400, -43200, 0, +43200, +86400
    mov x24, #-2                    // k = -2..+2
    mov x25, #43200
1:  cmp x24, #2
    b.gt 8f
    madd x1, x24, x25, x20          // probe = local_sec + k * 43200
    mov x0, x19
    bl SYM(tz_offset_at)
    mov x26, x0                     // cand_off
    sub x1, x20, x26                // cand_utc = local_sec - cand_off
    mov x0, x19
    bl SYM(tz_offset_at)
    cmp x0, x26
    b.ne 2f
    sub x9, x20, x26                // valid cand_utc
    cbz x22, 15f
    cmp x9, x23
    b.le 2f
15: mov x23, x9
    mov x22, #1
2:  add x24, x24, #1
    b 1b
8:  cbz x22, 9f
    str x23, [x21]
9:  mov x0, x22
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// int64_t tz_local_to_utc(const TZ *tz, int64_t local_sec, int64_t *utc_out)
// br's local->UTC rule: ambiguous -> latest; nonexistent gap -> +1h -> latest; else -1.
FN(tz_local_to_utc)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl d_find_latest_utc
    cbnz x0, 8f
    mov x0, x19
    add x1, x20, #3600
    mov x2, x21
    bl d_find_latest_utc
    cbnz x0, 8f
    mov x0, #-1
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(tz_local_to_utc)

// ============================================================================
// SECTION 3: Strict RFC 3339, plain YYYY-MM-DD, keywords, relative durations
// ============================================================================

// d_pair_at(x0=p, x1=off) -> w0=0..99, or -1 if either byte isn't ASCII digit. Clobbers w2, w3.
d_pair_at:
    ldrb w2, [x0, x1]
    sub w2, w2, #'0'
    cmp w2, #9
    b.hi 9f
    add x1, x1, #1
    ldrb w3, [x0, x1]
    sub w3, w3, #'0'
    cmp w3, #9
    b.hi 9f
    mov w0, #10
    madd w0, w2, w0, w3
    ret
9:  mov w0, #-1
    ret

// int64_t date_parse_rfc3339(const uint8_t *p, uint64_t n, DATE *out)
// Strict CLI RFC 3339 (dates.rt::date_rfc3339 + stripping trailing ":00" on [+-]HH:MM:00 offset).
// Returns 0 on success, NOT_MINE on invalid input.
FN(date_parse_rfc3339)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out
    cmp x20, #20
    b.lo 95f
    // Check punctuation at 4, 7, 10, 13, 16
    ldrb w9, [x19, #4]
    cmp w9, #'-'
    b.ne 95f
    ldrb w9, [x19, #7]
    cmp w9, #'-'
    b.ne 95f
    ldrb w9, [x19, #10]
    cmp w9, #'T'
    b.eq 1f
    cmp w9, #'t'
    b.eq 1f
    cmp w9, #' '
    b.ne 95f
1:  ldrb w9, [x19, #13]
    cmp w9, #':'
    b.ne 95f
    ldrb w9, [x19, #16]
    cmp w9, #':'
    b.ne 95f
    // Parse YYYY, MM, DD, hh, mm, ss
    mov x0, x19
    mov x1, #0
    bl d_pair_at
    tbnz w0, #31, 95f
    mov w22, w0
    mov x0, x19
    mov x1, #2
    bl d_pair_at
    tbnz w0, #31, 95f
    mov w9, #100
    madd w22, w22, w9, w0           // w22 = year (0..9999)
    mov x0, x19
    mov x1, #5
    bl d_pair_at
    tbnz w0, #31, 95f
    cmp w0, #1
    b.lo 95f
    cmp w0, #12
    b.hi 95f
    mov w23, w0                     // w23 = month
    mov x0, x19
    mov x1, #8
    bl d_pair_at
    tbnz w0, #31, 95f
    cmp w0, #1
    b.lo 95f
    mov w24, w0                     // w24 = day
    mov x0, x22
    mov w1, w23
    bl d_days_in
    cmp w24, w0
    b.hi 95f
    // Pack y/m/d into stack? Better: compute unix_days right now and free w22/w23/w24!
    mov x0, x22
    mov w1, w23
    mov w2, w24
    bl d_civil_to_unix_days
    mov x22, x0                     // x22 = unix_days (exact!)

    // Time: hh, mm, ss
    mov x0, x19
    mov x1, #11
    bl d_pair_at
    tbnz w0, #31, 95f
    cmp w0, #23
    b.hi 95f
    mov w23, w0                     // hh
    mov x0, x19
    mov x1, #14
    bl d_pair_at
    tbnz w0, #31, 95f
    cmp w0, #59
    b.hi 95f
    mov w9, #60
    madd w23, w23, w9, w0           // w23 = local_min (0..1439)
    mov x0, x19
    mov x1, #17
    bl d_pair_at
    tbnz w0, #31, 95f
    cmp w0, #60
    b.hi 95f
    mov w24, w0                     // w24 = sec (0..60)

    // Optional fractional seconds at offset 19: '.' followed by 1+ digits
    mov x9, #19                     // cursor
    mov x10, #0                     // frac_ns
    sub x11, x20, x9
    cmp x11, #2
    b.lo 3f
    ldrb w12, [x19, x9]
    cmp w12, #'.'
    b.ne 3f
    add x13, x9, #1
    ldrb w12, [x19, x13]
    sub w12, w12, #'0'
    cmp w12, #9
    b.hi 95f                        // '.' without following digit is invalid
    mov x9, x13
    ADDR x13, d_c_1e8
    ldr x13, [x13]                  // unit = 100_000_000
    mov x14, #10
2:  cmp x9, x20
    b.hs 3f
    ldrb w12, [x19, x9]
    sub w12, w12, #'0'
    cmp w12, #9
    b.hi 3f
    madd x10, x12, x13, x10
    udiv x13, x13, x14
    add x9, x9, #1
    b 2b

3:  // Zone at x19 + x9, length rem = x20 - x9
    sub x11, x20, x9
    cmp x11, #1
    b.ne 4f
    ldrb w12, [x19, x9]
    orr w12, w12, #0x20
    cmp w12, #'z'
    b.ne 95f
    mov x12, #0                     // offset_min = 0
    b 6f
4:  // [+-]HH:MM (len 6) or [+-]HH:MM:00 (len 9)
    cmp x11, #6
    b.eq 41f
    cmp x11, #9
    b.ne 95f
    add x13, x9, #6
    ldrb w12, [x19, x13]
    cmp w12, #':'
    b.ne 95f
    add x13, x9, #7
    ldrb w12, [x19, x13]
    cmp w12, #'0'
    b.ne 95f
    add x13, x9, #8
    ldrb w12, [x19, x13]
    cmp w12, #'0'
    b.ne 95f
41: ldrb w15, [x19, x9]             // sign
    cmp w15, #'+'
    b.eq 42f
    cmp w15, #'-'
    b.ne 95f
42: add x13, x9, #3
    ldrb w12, [x19, x13]
    cmp w12, #':'
    b.ne 95f
    // Save frac_ns (x10), sign (w15), cursor (x9) across d_pair_at (clobbers x0,x1,w2,w3)
    mov x0, x19
    add x1, x9, #1
    bl d_pair_at
    tbnz w0, #31, 95f
    cmp w0, #23
    b.hi 95f
    mov w14, w0                     // oh
    mov x0, x19
    add x1, x9, #4
    bl d_pair_at
    tbnz w0, #31, 95f
    cmp w0, #59
    b.hi 95f
    mov w12, #60
    madd w12, w14, w12, w0          // off_min (0..1439)
    cmp w15, #'+'
    b.ne 6f
    neg x12, x12                    // '+' subtracts from UTC
6:  // Compute total UTC sec = unix_days*86400 + (local_min + off_min_signed)*60 + sec_at
    ADDR x9, d_c_86400
    ldr x9, [x9]
    mul x0, x22, x9
    add x1, x23, x12                // signed utc_min
    mov x9, #60
    madd x0, x1, x9, x0
    cmp w24, #60
    b.ne 61f
    add x0, x0, #59
    ADDR x9, d_c_1e9
    ldr x9, [x9]
    add x10, x10, x9
    b 62f
61: add x0, x0, x24
62: // Enforce 0000-01-01T00:00:00Z .. 9999-12-31T23:59:59Z
    ADDR x9, d_c_min_4y
    ldr x9, [x9]
    cmp x0, x9
    b.lt 95f
    ADDR x9, d_c_max_4y
    ldr x9, [x9]
    cmp x0, x9
    b.gt 95f
    str x0, [x21, #0]
    str w10, [x21, #8]
    str wzr, [x21, #12]
    mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(date_parse_rfc3339)

// d_parse_calendar_ymd(x0=p, x1=n) -> x0=1 if valid, 0 else; on valid: x1=unix_days (of that Y-M-D).
// Exact match to dates.rt::calendar_ymd: optional '+'/'-', 1..4 unsigned digits or any '+' digits <= 9999
// or '-' digits == 0, '-', 1..2 month digits (1..12), '-', 1..2 day digits (1..days_in), end of string.
d_parse_calendar_ymd:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    cbz x1, 9f
    mov x9, #0                      // cursor
    ldrb w10, [x0]                  // first byte (sign)
    cmp w10, #'+'
    b.eq 1f
    cmp w10, #'-'
    b.ne 2f
1:  mov x9, #1
2:  mov x11, #0                     // year val (clamped at 10000)
    mov x12, #0                     // digit count
    mov x13, #10
    mov x14, #9999
3:  cmp x9, x1
    b.hs 4f
    ldrb w15, [x0, x9]
    sub w15, w15, #'0'
    cmp w15, #9
    b.hi 4f
    add x9, x9, #1
    add x12, x12, #1
    cmp x11, x14
    b.hi 3b
    madd x11, x11, x13, x15
    cmp x11, x14
    b.ls 3b
    mov x11, #10000
    b 3b
4:  cbz x12, 9f
    cmp w10, #'+'
    b.eq 41f
    cmp w10, #'-'
    b.eq 42f
    cmp x12, #4
    b.hi 9f
    cmp x11, x14
    b.hi 9f
    b 45f
41: cmp x11, x14
    b.hi 9f
    b 45f
42: cbnz x11, 9f
45: mov x19, x11                    // year (0..9999)
    cmp x9, x1
    b.hs 9f
    ldrb w15, [x0, x9]
    cmp w15, #'-'
    b.ne 9f
    add x9, x9, #1
    // Month: 1..2 digits, 1..12
    mov x20, #0                     // month
    mov x12, #0
5:  cmp x9, x1
    b.hs 51f
    ldrb w15, [x0, x9]
    sub w15, w15, #'0'
    cmp w15, #9
    b.hi 51f
    add x9, x9, #1
    add x12, x12, #1
    cmp x12, #2
    b.hi 9f
    madd x20, x20, x13, x15
    b 5b
51: cbz x12, 9f
    cmp x20, #1
    b.lo 9f
    cmp x20, #12
    b.hi 9f
    cmp x9, x1
    b.hs 9f
    ldrb w15, [x0, x9]
    cmp w15, #'-'
    b.ne 9f
    add x9, x9, #1
    // Day: 1..2 digits, 1..days_in
    mov x21, #0                     // day
    mov x12, #0
6:  cmp x9, x1
    b.hs 61f
    ldrb w15, [x0, x9]
    sub w15, w15, #'0'
    cmp w15, #9
    b.hi 61f
    add x9, x9, #1
    add x12, x12, #1
    cmp x12, #2
    b.hi 9f
    madd x21, x21, x13, x15
    b 6b
61: cbz x12, 9f
    cmp x9, x1                      // must consume whole string
    b.ne 9f
    cmp x21, #1
    b.lo 9f
    mov x0, x19
    mov w1, w20
    bl d_days_in
    cmp x21, x0
    b.hi 9f
    mov x0, x19
    mov w1, w20
    mov w2, w21
    bl d_civil_to_unix_days
    mov x1, x0
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// d_match_keyword(x0=p, x1=n) -> x0: 0=none, 1=today, 2=yesterday, 3=tomorrow, 4=next-week/nextweek.
d_match_keyword:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, d_kw_today
    mov x3, #5
    bl d_eq_lower
    cbnz x0, 1f
    mov x0, x19
    mov x1, x20
    ADDR x2, d_kw_yesterday
    mov x3, #9
    bl d_eq_lower
    cbnz x0, 2f
    mov x0, x19
    mov x1, x20
    ADDR x2, d_kw_tomorrow
    mov x3, #8
    bl d_eq_lower
    cbnz x0, 3f
    mov x0, x19
    mov x1, x20
    ADDR x2, d_kw_next_week
    mov x3, #9
    bl d_eq_lower
    cbnz x0, 4f
    mov x0, x19
    mov x1, x20
    ADDR x2, d_kw_nextweek
    mov x3, #8
    bl d_eq_lower
    cbnz x0, 4f
    mov x0, #0
    b 9f
1:  mov x0, #1
    b 9f
2:  mov x0, #2
    b 9f
3:  mov x0, #3
    b 9f
4:  mov x0, #4
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// int64_t date_is_local(const uint8_t *p, uint64_t n)
// Returns 1 if trimmed input is plain YYYY-MM-DD or a day keyword (today/yesterday/tomorrow/next-week/nextweek), else 0.
FN(date_is_local)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: STR trimmed
    add x2, sp, #32
    bl d_trim_ws
    ldp x19, x20, [sp, #32]
    cbz x20, 9f
    mov x0, x19
    mov x1, x20
    bl d_parse_calendar_ymd
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    bl d_match_keyword
    cbnz x0, 8f
9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(date_is_local)

// d_parse_relative(x0=p, x1=n, x2=const DATE *now, x3=DATE *out) -> DATE_OK, DATE_ERR_FORMAT, DATE_ERR_UNIT, DATE_ERR_RANGE, DATE_ERR_YEAR.
// Exact match to changing.rt::check_flexible_date + relative_date!
d_parse_relative:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // now
    mov x22, x3                     // out
    cmp x20, #2
    b.lo .Lpr_fmt
    ldrb w23, [x19]                 // sign ('+' or '-')
    cmp w23, #'+'
    b.eq 1f
    cmp w23, #'-'
    b.ne .Lpr_fmt
1:  // Find length of last UTF-8 codepoint (walk back over continuation bytes 10xxxxxx, max 3)
    sub x9, x20, #1                 // unit_start
    mov x10, #0
11: cmp x9, #1
    b.ls 12f
    ldrb w11, [x19, x9]
    and w12, w11, #0xC0
    cmp w12, #0x80
    b.ne 12f
    sub x9, x9, #1
    add x10, x10, #1
    cmp x10, #3
    b.lo 11b
12: // amount digits are p[1 .. x9)
    cmp x9, #1
    b.ls .Lpr_fmt                   // no digits before unit
    // Validate p[1..x9) are all ASCII digits, and parse unsigned magnitude with i64 overflow check
    mov x10, #1                     // idx
    mov x11, #0                     // mag (u64)
    mov x12, #0                     // overflowed = 0
    // Limit: INT64_MAX for '+', INT64_MAX+1 (0x8000000000000000) for '-'
    ADDR x13, d_c_i64_max
    ldr x13, [x13]
    cmp w23, #'-'
    cinc x13, x13, eq               // max_mag
    mov x14, #10
    udiv x15, x13, x14              // max_mag / 10
    msub x24, x15, x14, x13         // max_mag % 10
2:  cmp x10, x9
    b.hs 3f
    ldrb w0, [x19, x10]
    sub w0, w0, #'0'
    cmp w0, #9
    b.hi .Lpr_fmt                   // non-digit in amount -> generic format error (e.g. "++1h", "-x")
    cbnz x12, 22f
    cmp x11, x15
    b.hi 21f
    b.lo 20f
    cmp x0, x24
    b.hi 21f
20: madd x11, x11, x14, x0
    b 22f
21: mov x12, #1
22: add x10, x10, #1
    b 2b

3:  // Valid [+-][0-9]+ syntax! If i64 overflowed -> DATE_ERR_RANGE (checked BEFORE unit, matching changing.rt!)
    cbnz x12, .Lpr_range
    // Check unit: must be 1 byte and one of 'm', 'h', 'd', 'w'
    sub x10, x20, x9
    cmp x10, #1
    b.ne .Lpr_unit
    ldrb w0, [x19, x9]
    cmp w0, #'m'
    b.eq 31f
    cmp w0, #'h'
    b.eq 32f
    cmp w0, #'d'
    b.eq 33f
    cmp w0, #'w'
    b.eq 34f
    b .Lpr_unit
31: mov x10, #60
    b 4f
32: mov x10, #3600
    b 4f
33: ADDR x10, d_c_86400
    ldr x10, [x10]
    b 4f
34: movz x10, #0x3a80
    movk x10, #0x9, lsl #16         // 604800
4:  // Check |delta| = mag * unit <= TIMEDELTA_MAX_SEC (9_223_372_036_854) without overflow
    ADDR x12, d_c_td_max
    ldr x12, [x12]
    udiv x13, x12, x10              // max_mag_for_unit
    cmp x11, x13
    b.hi .Lpr_range
    mul x11, x11, x10               // delta (0 .. 9_223_372_036_854)
    ldr x14, [x21, #0]              // now->sec
    ldr w15, [x21, #8]              // now->ns
    cmp w23, #'-'
    b.eq 41f
    add x14, x14, x11               // target_unix = now->sec + delta (cannot overflow i64 since delta < 1e13)
    b 42f
41: sub x14, x14, x11               // target_unix = now->sec - delta
42: // Check chrono DateTime<Utc> bounds [-8_334_632_851_200, +8_210_298_412_799]
    ADDR x12, d_c_chrono_min
    ldr x12, [x12]
    cmp x14, x12
    b.lt .Lpr_range
    ADDR x12, d_c_chrono_max
    ldr x12, [x12]
    cmp x14, x12
    b.gt .Lpr_range
    // Always store *out (so callers needing chrono range or date_format_chrono have the exact DATE!)
    str x14, [x22, #0]
    str w15, [x22, #8]
    str wzr, [x22, #12]
    // Check 4-digit year range [0000-01-01, 9999-12-31]
    ADDR x12, d_c_min_4y
    ldr x12, [x12]
    cmp x14, x12
    b.lt .Lpr_year
    ADDR x12, d_c_max_4y
    ldr x12, [x12]
    cmp x14, x12
    b.gt .Lpr_year
    mov x0, #DATE_OK
    b .Lpr_ret
.Lpr_fmt:
    mov x0, #DATE_ERR_FORMAT
    b .Lpr_ret
.Lpr_unit:
    mov x0, #DATE_ERR_UNIT
    b .Lpr_ret
.Lpr_range:
    mov x0, #DATE_ERR_RANGE
    b .Lpr_ret
.Lpr_year:
    mov x0, #DATE_ERR_YEAR
.Lpr_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// int64_t date_parse_flexible(const uint8_t *p, uint64_t n, const DATE *now, const TZ *tz, DATE *out)
// ============================================================================
FN(date_parse_flexible)
    sub sp, sp, #(112 + TZ_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]:  STR trimmed
    // [sp, #80..95]:  local DATE (if now == NULL)
    // [sp, #96..103]: utc_sec scratch
    // [sp, #112..]:   local TZ (if tz == NULL and needed)
    mov x21, x2                     // now
    mov x22, x3                     // tz
    mov x23, x4                     // out
    cbnz x21, 1f
    // Load g_ctx clock
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_NOW_SEC]
    ldr w11, [x9, #CTX_NOW_NSEC]
    str x10, [sp, #80]
    str w11, [sp, #88]
    str wzr, [sp, #92]
    add x21, sp, #80
1:  add x2, sp, #64
    bl d_trim_ws
    ldp x19, x20, [sp, #64]         // trimmed p, n
    cbz x20, .Ldpf_fmt

    // 1. Strict RFC 3339 (timezone-independent)
    mov x0, x19
    mov x1, x20
    mov x2, x23
    bl SYM(date_parse_rfc3339)
    cbz x0, .Ldpf_ok

    // 2. Plain calendar date YYYY-MM-DD (at 09:00:00 local)
    mov x0, x19
    mov x1, x20
    bl d_parse_calendar_ymd
    cbz x0, 2f
    mov x24, x1                     // unix_days
    // Load tz if caller passed NULL
    cbnz x22, 11f
    add x22, sp, #112
    mov x0, x22
    bl SYM(tz_load)
    cbnz x0, .Ldpf_nozone
11: ADDR x9, d_c_86400
    ldr x9, [x9]
    mul x1, x24, x9
    movz x9, #32400                 // 09:00:00
    add x1, x1, x9                  // local_sec
    b .Ldpf_resolve_local

2:  // 3. Relative duration [+-]<digits><unit> (timezone-independent)
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x23
    bl d_parse_relative
    cmp x0, #DATE_ERR_FORMAT
    b.ne .Ldpf_ret                  // DATE_OK, DATE_ERR_UNIT, DATE_ERR_RANGE, or DATE_ERR_YEAR

    // 4. Day keywords (today/yesterday/tomorrow/next-week/nextweek) in local time
    mov x0, x19
    mov x1, x20
    bl d_match_keyword
    cbz x0, .Ldpf_fmt
    mov x24, x0                     // kw: 1=today, 2=yesterday, 3=tomorrow, 4=next-week
    cbnz x22, 31f
    add x22, sp, #112
    mov x0, x22
    bl SYM(tz_load)
    cbnz x0, .Ldpf_nozone
31: // Local day of now->sec
    mov x0, x22
    ldr x1, [x21, #0]
    bl SYM(tz_offset_at)
    ldr x1, [x21, #0]
    add x0, x1, x0                  // local_now_sec
    bl d_unix_to_days_rem           // x0 = local_day (unix days)
    ADDR x9, d_c_86400
    ldr x9, [x9]
    cmp x24, #1
    b.eq 32f
    cmp x24, #2
    b.eq 33f
    cmp x24, #3
    b.eq 34f
    // next-week: +7 days at 09:00:00
    add x0, x0, #7
    mul x1, x0, x9
    movz x9, #32400
    add x1, x1, x9
    b .Ldpf_resolve_local
32: // today: +0 days at 17:00:00 (61200)
    mul x1, x0, x9
    movz x9, #61200
    add x1, x1, x9
    b .Ldpf_resolve_local
33: // yesterday: -1 day at 09:00:00
    sub x0, x0, #1
    mul x1, x0, x9
    movz x9, #32400
    add x1, x1, x9
    b .Ldpf_resolve_local
34: // tomorrow: +1 day at 09:00:00
    add x0, x0, #1
    mul x1, x0, x9
    movz x9, #32400
    add x1, x1, x9

.Ldpf_resolve_local:
    mov x0, x22
    // x1 = local_sec
    add x2, sp, #96
    bl SYM(tz_local_to_utc)
#ifdef OS_WIN
    ADDR x9, SYM(d_win_odd)
    ldr x9, [x9]
    cbnz x9, .Ldpf_nozone
#endif
    cbnz x0, .Ldpf_dst
    ldr x14, [sp, #96]
    // Store result
    str x14, [x23, #0]
    str wzr, [x23, #8]
    str wzr, [x23, #12]
    // Range check: 0000..9999
    ADDR x9, d_c_min_4y
    ldr x9, [x9]
    cmp x14, x9
    b.lt .Ldpf_year
    ADDR x9, d_c_max_4y
    ldr x9, [x9]
    cmp x14, x9
    b.gt .Ldpf_year
.Ldpf_ok:
    mov x0, #DATE_OK
    b .Ldpf_ret
.Ldpf_fmt:
    mov x0, #DATE_ERR_FORMAT
    b .Ldpf_ret
.Ldpf_dst:
    mov x0, #DATE_ERR_DST
    b .Ldpf_ret
.Ldpf_year:
    mov x0, #DATE_ERR_YEAR
    b .Ldpf_ret
.Ldpf_nozone:
    mov x0, #DATE_ERR_NO_ZONE
.Ldpf_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + TZ_SIZE)
    ret
END(date_parse_flexible)

// ============================================================================
// SECTION 4: Chrono UTC formatting (including out-of-range years) & error emitter
// ============================================================================

// d_put2(x0=val 0..99, x8=dst) -> advances x8 by 2. Clobbers w1, w2, w3.
d_put2:
    mov w1, #10
    udiv w2, w0, w1
    msub w3, w2, w1, w0
    add w2, w2, #'0'
    add w3, w3, #'0'
    strb w2, [x8], #1
    strb w3, [x8], #1
    ret

// d_put3(x0=val 0..999, x8=dst) -> advances x8 by 3. Clobbers w0-w3.
d_put3:
    mov w1, #100
    udiv w2, w0, w1
    msub w0, w2, w1, w0
    add w2, w2, #'0'
    strb w2, [x8], #1
    b d_put2

// d_put_dec_min4(x0=u64 val, x8=dst) -> writes decimal padded to at least 4 digits, advances x8.
d_put_dec_min4:
    mov x9, x8                      // start
    mov x10, #10
    mov x11, #0                     // digits
1:  udiv x12, x0, x10
    msub x13, x12, x10, x0
    add w13, w13, #'0'
    strb w13, [x8], #1
    add x11, x11, #1
    mov x0, x12
    cbnz x0, 1b
2:  cmp x11, #4
    b.hs 3f
    mov w13, #'0'
    strb w13, [x8], #1
    add x11, x11, #1
    b 2b
3:  // Reverse [x9 .. x8-1]
    sub x12, x8, #1
4:  cmp x9, x12
    b.hs 5f
    ldrb w13, [x9]
    ldrb w14, [x12]
    strb w14, [x9], #1
    strb w13, [x12], #-1
    b 4b
5:  ret

// void date_format_chrono(const DATE *date, STR *out)
// Formats any chrono UTC DATE (years -262143..+262142) with "+00:00" suffix into arena (NUL-terminated).
// Years < 0 get leading '-'; years > 9999 get leading '+'; padded to at least 4 digits.
FN(date_format_chrono)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1                     // STR *out
    ldr x20, [x0, #0]               // unix_sec
    ldr w21, [x0, #8]               // ns
    mov x0, #48
    bl SYM(arena_alloc)
    mov x22, x0                     // buf start
    mov x0, x20
    bl d_unix_to_days_rem           // x0=unix_days, x1=rem (0..86399)
    mov x23, x1                     // save rem
    bl d_unix_days_to_civil         // x0=year, w1=month, w2=day
    mov x20, x0                     // year
    mov w24, w1                     // month
    mov w15, w2                     // day (save across d_put_dec_min4 -> put in stack or preserve! Wait: x15 is safe in d_put_dec_min4!)
    mov x8, x22                     // write cursor
    cmp x20, #0
    b.ge 1f
    mov w9, #'-'
    strb w9, [x8], #1
    neg x0, x20
    b 2f
1:  mov x9, #9999
    cmp x20, x9
    b.le 15f
    mov w9, #'+'
    strb w9, [x8], #1
15: mov x0, x20
2:  bl d_put_dec_min4
    mov w9, #'-'
    strb w9, [x8], #1
    mov w0, w24
    bl d_put2
    mov w9, #'-'
    strb w9, [x8], #1
    mov w0, w15
    bl d_put2
    mov w9, #'T'
    strb w9, [x8], #1
    // Time from x23 (0..86399)
    mov x9, #3600
    udiv x0, x23, x9
    msub x23, x0, x9, x23
    bl d_put2
    mov w9, #':'
    strb w9, [x8], #1
    mov x9, #60
    udiv x0, x23, x9
    msub x23, x0, x9, x23           // sec (0..59)
    bl d_put2
    mov w9, #':'
    strb w9, [x8], #1
    // Leap second check (ns >= 1e9)
    ADDR x9, d_c_1e9
    ldr x9, [x9]
    cmp x21, x9
    b.lo 3f
    sub w21, w21, w9
    add x23, x23, #1
3:  mov w0, w23
    bl d_put2
    // Fractional seconds: 0, 3, 6, or 9 digits
    cbz w21, 4f
    mov w9, #'.'
    strb w9, [x8], #1
    ADDR x9, d_c_1e6
    ldr w9, [x9]
    udiv w0, w21, w9
    msub w21, w0, w9, w21
    bl d_put3
    cbz w21, 4f
    mov w9, #1000
    udiv w0, w21, w9
    msub w21, w0, w9, w21
    bl d_put3
    cbz w21, 4f
    mov w0, w21
    bl d_put3
4:  // "+00:00" + NUL
    ADDR x9, d_suf_plus00
    mov x10, #6
41: ldrb w11, [x9], #1
    strb w11, [x8], #1
    subs x10, x10, #1
    b.ne 41b
    strb wzr, [x8]
    sub x9, x8, x22
    stp x22, x9, [x19]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(date_format_chrono)

// int64_t date_emit_error(int64_t err, const char *field, const DATE *out_date)
// Emits br's exact VALIDATION_FAILED or CONFIG_ERROR for DATE_ERR_*, returning br exit status (or NOT_MINE).
FN(date_emit_error)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: STR formatted
    mov x19, x1                     // field
    mov x20, x2                     // out_date
    cmp x0, #DATE_ERR_FORMAT
    b.eq 1f
    cmp x0, #DATE_ERR_UNIT
    b.eq 2f
    cmp x0, #DATE_ERR_RANGE
    b.eq 3f
    cmp x0, #DATE_ERR_DST
    b.eq 4f
    cmp x0, #DATE_ERR_YEAR
    b.eq 5f
    mov x0, #NOT_MINE
    b 9f
1:  mov x0, x19
    ADDR x1, d_err_format
    mov x2, #d_err_format_len
    bl SYM(error_validation)
    b 9f
2:  mov x0, x19
    ADDR x1, d_err_unit
    mov x2, #d_err_unit_len
    bl SYM(error_validation)
    b 9f
3:  mov x0, x19
    ADDR x1, d_err_range
    mov x2, #d_err_range_len
    bl SYM(error_validation)
    b 9f
4:  mov x0, x19
    ADDR x1, d_err_dst
    mov x2, #d_err_dst_len
    bl SYM(error_validation)
    b 9f
5:  // CONFIG_ERROR: "unparseable datetime: " + date_format_chrono(out_date)
    cbz x20, 8f
    mov x0, x20
    add x1, sp, #32
    bl SYM(date_format_chrono)
    ldp x19, x20, [sp, #32]         // fmt.p, fmt.n
    mov x9, #d_err_unparse_pfx_len
    add x0, x20, x9
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x9, x0
    ADDR x10, d_err_unparse_pfx
    mov x11, #d_err_unparse_pfx_len
51: ldrb w12, [x10], #1
    strb w12, [x9], #1
    subs x11, x11, #1
    b.ne 51b
    mov x11, x20
52: cbz x11, 53f
    ldrb w12, [x19], #1
    strb w12, [x9], #1
    sub x11, x11, #1
    b 52b
53: mov x9, #d_err_unparse_pfx_len
    add x1, x20, x9
    bl SYM(error_config)
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(date_emit_error)

// ============================================================================
// SECTION 5: S7.3 / DISC-030 — SQLite datetime('now') IEEE-754 f64 rounding
// Pure integer u128 emulation matching beads_rattle/shell/src/write.rt::database_second.
// Representation of positive IEEE-754 normal f64: (x0 = sig53 [2^52..2^53-1], x1 = signed i64 exp).
// ============================================================================

// d_f64_from_u128(x0=lo, x1=hi, x2=exp_in) -> (x0=sig53, x1=exp_out). Clobbers x3-x13.
d_f64_from_u128:
    orr x3, x0, x1
    cbnz x3, 1f
    mov x0, #0
    mov x1, #0
    ret
1:  // bits = 128 - leading_zeros(hi:lo)
    cbz x1, 2f
    clz x4, x1
    mov x5, #128
    sub x5, x5, x4                  // bits in 65..128
    b 3f
2:  clz x4, x0
    mov x5, #64
    sub x5, x5, x4                  // bits in 1..64
3:  cmp x5, #53
    b.hi 4f
    // bits <= 53: sig = lo << (53 - bits), exp = exp_in - (53 - bits)
    mov x6, #53
    sub x6, x6, x5
    lsl x0, x0, x6
    sub x1, x2, x6
    ret
4:  // bits > 53: sh = bits - 53 (in 1..75), round to nearest even
    sub x6, x5, #53                 // sh (1..75)
    // Shift (hi:lo) right by sh -> q (x7), round_bit (x8), sticky (x9)
    cmp x6, #64
    b.hs 45f
    // 1 <= sh <= 63
    mov x10, #64
    sub x10, x10, x6                // 64 - sh
    lsr x7, x0, x6
    lsl x11, x1, x10
    orr x7, x7, x11                 // q = (hi:lo) >> sh
    sub x11, x6, #1                 // sh - 1
    lsr x8, x0, x11
    and x8, x8, #1                  // round_bit
    mov x9, #0                      // sticky
    cbz x11, 5f
    add x12, x10, #1                // 65 - sh (in 2..64)
    cmp x12, #64
    b.eq 5f
    lsl x12, x0, x12
    cmp x12, #0
    cset x9, ne
    b 5f
45: // 64 <= sh <= 75
    sub x10, x6, #64                // sh - 64 (0..11)
    lsr x7, x1, x10                 // q = hi >> (sh - 64)
    cbz x10, 46f
    sub x11, x10, #1                // (sh - 64) - 1
    lsr x8, x1, x11
    and x8, x8, #1                  // round_bit
    mov x12, #64
    sub x12, x12, x11
    cmp x12, #64
    b.eq 455f
    lsl x12, x1, x12
    orr x9, x12, x0
    cmp x9, #0
    cset x9, ne
    b 5f
455:
    cmp x0, #0
    cset x9, ne
    b 5f
46: // sh == 64: round_bit = lo[63], sticky = (lo[62:0] != 0)
    lsr x8, x0, #63
    lsl x9, x0, #1
    cmp x9, #0
    cset x9, ne
5:  // Round to nearest even: up = round_bit && (sticky || (q & 1))
    cbz x8, 6f
    and x10, x7, #1
    orr x10, x10, x9
    cbz x10, 6f
    add x7, x7, #1
6:  add x1, x2, x6                  // exp = exp_in + sh
    ADDR x10, d_c_1_sh53
    ldr x10, [x10]
    cmp x7, x10
    b.ne 7f
    lsr x7, x7, #1
    add x1, x1, #1
7:  mov x0, x7
    ret

// d_f64_add(x0=a_sig, x1=a_exp, x2=b_sig, x3=b_exp) -> (x0=sig, x1=exp).
d_f64_add:
    cbnz x0, 1f
    mov x0, x2
    mov x1, x3
    ret
1:  cbnz x2, 2f
    ret
2:  // Ensure a_exp >= b_exp
    cmp x1, x3
    b.ge 3f
    mov x9, x0
    mov x0, x2
    mov x2, x9
    mov x9, x1
    mov x1, x3
    mov x3, x9
3:  sub x9, x1, x3                  // diff >= 0
    cmp x9, #54
    b.hs 9f                         // b too small to affect a
    // Compute 128-bit sum = (a_sig << diff) + b_sig
    cbz x9, 31f
    lsl x10, x0, x9                 // lo part of a << diff
    mov x11, #64
    sub x11, x11, x9
    lsr x11, x0, x11                // hi part of a << diff
    b 32f
31: mov x10, x0
    mov x11, #0
32: adds x0, x10, x2
    cinc x1, x11, hs
    mov x2, x3                      // exp_in = lo_exp
    b d_f64_from_u128               // tail call
9:  ret

// d_f64_div_u64(x0=a_sig, x1=a_exp, x2=d) -> (x0=sig, x1=exp).
// Exact round-to-nearest-even 53-bit quotient via 54-bit shift-and-subtract loop.
d_f64_div_u64:
    cbz x0, 9f
    cbz x2, 9f
    // Align numerator/divisor so first quotient bit is at bit 52 (or 53):
    // Let bn = 64 - clz(a_sig) (== 53), bd = 64 - clz(d) (in 1..64).
    // We want integer quotient q in [2^52 .. 2^53-1], so compute exact 53-bit restoring division of (a_sig << sh) / d.
    clz x4, x0
    mov x5, #64
    sub x5, x5, x4                  // bn
    clz x4, x2
    mov x6, #64
    sub x6, x6, x4                  // bd
    // sh = 52 + bd - bn
    add x7, x6, #52
    sub x7, x7, x5                  // sh (may be negative? No: bd >= 1, bn == 53 -> sh >= 0!)
    // Compute 128-bit (hi:lo) = a_sig << sh, then test if (hi:lo) / d < 2^52 -> if so, sh += 1.
    // Even simpler: normalize (rem_hi:rem_lo) = a_sig << (bd - bn + 64?) -> NO! Do classic binary long division:
    // Start with rem = a_sig (64-bit, < 2^53), shift left to align MSB with d, then extract 53 quotient bits!
    // First find initial exponent shift e0 such that (a_sig << s) >= d and (a_sig << (s-1)) < d (or shifted right if a_sig >= 2*d).
    // Actually: scale a_sig and d cleanly!
    // Bit-length of a_sig is 53; bit-length of d is bd (in 1..64, specifically 86400 -> 17, 1e9 -> 30!).
    // Since d < 2^63 here (max 10^9), we can shift rem = a_sig into [d .. 2*d-1]:
    mov x8, x0                      // rem (starts at a_sig, 53 bits)
    mov x9, x1                      // exp
    // While rem >= 2*d: shift d? No, if rem >= d, divide out? Wait: rem can be shifted RIGHT? No, losing low bits!
    // Use 128-bit (x10=rem_hi, x11=rem_lo) with binary long division for 53 bits!
    // Place a_sig at bit position (64 + sh): wait, sh = 52 + bd - bn (for d=1e9: 52+30-53 = 29; for d=86400: 52+17-53 = 16).
    // For any d with bd <= 63, sh = bd - 1 (since bn == 53 -> 52 + bd - 53 = bd - 1 in 0..62!).
    // Compute 128-bit num = a_sig << sh:
    cbz x7, 1f
    lsl x11, x0, x7                 // num_lo
    mov x12, #64
    sub x12, x12, x7
    lsr x10, x0, x12                // num_hi
    b 2f
1:  mov x11, x0
    mov x10, #0
2:  sub x9, x1, x7                  // exp = a_exp - sh
    // Check if num < (d << 52): compare (num >> 52) < d
    lsr x12, x11, #52
    lsl x13, x10, #12
    orr x12, x12, x13               // num >> 52
    cmp x12, x2
    b.hs 3f
    // num < d * 2^52 -> shift by (sh + 1) and decrement exp!
    add x7, x7, #1
    sub x9, x1, x7
    lsl x11, x0, x7
    mov x12, #64
    sub x12, x12, x7
    lsr x10, x0, x12
3:  // Now d * 2^52 <= (x10:x11) < d * 2^53!
    // Extract exact 53-bit quotient q (x4) and remainder r (x5) via 53-step shift-subtract!
    // Initialize rem = (x10:x11) >> 53, and shift remaining 53 bits of (x10:x11) in from bit 52 down to bit 0.
    // Specifically: bit k (from 52 down to 0) of (x10:x11) is in x11 (since 52 < 64)!
    lsr x5, x11, #53
    lsl x12, x10, #11
    orr x5, x5, x12                 // rem = num >> 53 (< d)
    mov x4, #0                      // q = 0
    mov x6, #53                     // loop counter (bit 52 down to 0)
    lsl x11, x11, #11               // align bit 52 of num to bit 63 of x11!
4:  // Shift (rem, x11) left by 1
    lsr x12, x11, #63
    lsl x11, x11, #1
    lsl x5, x5, #1
    orr x5, x5, x12
    lsl x4, x4, #1
    cmp x5, x2
    b.lo 5f
    sub x5, x5, x2
    orr x4, x4, #1
5:  subs x6, x6, #1
    b.ne 4b
    // Round to nearest even: compare 2*rem vs d
    lsl x12, x5, #1
    cmp x12, x2
    b.lo 7f
    b.hi 6f
    tst x4, #1
    b.eq 7f
6:  add x4, x4, #1
    ADDR x12, d_c_1_sh53
    ldr x12, [x12]
    cmp x4, x12
    b.ne 7f
    lsr x4, x4, #1
    add x9, x9, #1
7:  mov x0, x4
    mov x1, x9
    ret
9:  mov x0, #0
    mov x1, #0
    ret

// int64_t date_database_second(const DATE *now, int64_t *sec_out)
// S7.3 / DISC-030: SQLite datetime('now') rounded UTC second (1970..9999); 0 or NOT_MINE.
FN(date_database_second)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1                     // sec_out
    cbnz x0, 1f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_NOW_SEC]
    ldr w21, [x9, #CTX_NOW_NSEC]
    b 2f
1:  ldr x20, [x0, #0]
    ldr w21, [x0, #8]
2:  tbnz x20, #63, 95f              // sec < 0 -> NOT_MINE
    ADDR x9, d_c_max_4y
    ldr x9, [x9]
    cmp x20, x9
    b.hi 95f
    // Fast path: ns < 999_000_000 -> sec unchanged
    movz x9, #0xb5c0
    movk x9, #0x3b8b, lsl #16       // 999000000
    cmp x21, x9
    b.hs 3f
    str x20, [x19]
    mov x0, #0
    b 99f
3:  // Emulate SQLite Julian-day f64 arithmetic:
    // secs_f = f64_from_u128(sec, 0, 0)
    mov x0, x20
    mov x1, #0
    mov x2, #0
    bl d_f64_from_u128
    mov x22, x0                     // secs_f.sig
    mov x23, x1                     // secs_f.exp
    // nanos_f = f64_div_u64(f64_from_u128(ns, 0, 0), 1e9)
    mov x0, x21
    mov x1, #0
    mov x2, #0
    bl d_f64_from_u128
    ADDR x2, d_c_1e9
    ldr x2, [x2]
    bl d_f64_div_u64
    // s = f64_add(secs_f, nanos_f)
    mov x2, x22
    mov x3, x23
    bl d_f64_add
    // days = f64_div_u64(s, 86400)
    ADDR x2, d_c_86400
    ldr x2, [x2]
    bl d_f64_div_u64
    // jd = f64_add(days, 2440587.5)
    ADDR x2, d_c_4881175_sh30
    ldr x2, [x2]
    mov x3, #-31
    bl d_f64_add
    // jd_m = f64_add(jd, 0.5)
    ADDR x2, d_c_1_sh52
    ldr x2, [x2]
    mov x3, #-53
    bl d_f64_add
    // Check -63 < jd_m.exp < 0
    cmp x1, #0
    b.ge 95f
    cmp x1, #-63
    b.le 95f
    neg x9, x1                      // k = -jd_m.exp (1..62)
    lsr x22, x0, x9                 // day_jd = jd_m.sig >> k
    mov x10, #1
    lsl x10, x10, x9
    sub x10, x10, #1
    and x11, x0, x10                // frac_sig
    // of_day = f64_from_u128(frac_sig * 86400000, jd_m.exp)
    ADDR x12, d_c_86400000
    ldr x12, [x12]
    mul x0, x11, x12                // lo
    umulh x1, x11, x12              // hi
    neg x2, x9                      // jd_m.exp
    bl d_f64_from_u128
    // Convert of_day to rounded integer thousandths (write.rt:215-227)
    cbz x0, 5f
    cmp x1, #0
    b.lt 4f
    cmp x1, #64
    b.ge 95f
    lsl x0, x0, x1
    b 5f
4:  cmp x1, #-64
    b.le 45f
    neg x9, x1                      // mk (1..63)
    lsr x10, x0, x9
    sub x11, x9, #1
    lsr x11, x0, x11
    and x11, x11, #1
    add x0, x10, x11
    b 5f
45: mov x0, #0
5:  // day = max(0, day_jd - 2440588); second = min(thousandths / 1000, 86399)
    ADDR x9, d_c_2440588
    ldr x9, [x9]
    subs x10, x22, x9
    csel x10, x10, xzr, hs
    mov x9, #1000
    udiv x11, x0, x9                // second
    ADDR x9, d_c_86400
    ldr x9, [x9]
    sub x12, x9, #1                 // 86399
    cmp x11, x12
    csel x11, x11, x12, lo
    madd x10, x10, x9, x11
    str x10, [x19]
    mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(date_database_second)

NOTE_STACK
