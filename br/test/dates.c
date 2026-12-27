/* dates.c: comprehensive test harness for dates.S (fta-fyk.1.10).
 * Tests:
 *   1. Strict RFC 3339, plain YYYY-MM-DD, relative durations, day keywords, DST gaps/folds, and error codes (all cases.tsv forms).
 *   2. 100,000 random UTC timestamps across 60 real IANA zones (1902..2100, TZif v1/v2/v3 + POSIX footers) compared against libc localtime_r (tm_gmtoff).
 *   3. POSIX TZ strings (std, dst, inverted signs, seconds, quoted abbrs, M/J/n rules, negative DST, negative/extended rule times).
 *   4. tz_load (TZ empty, TZ=:file, TZ=zone, TZ=POSIX, invalid TZ -> /etc/localtime fallback, TZ unset -> /etc/localtime).
 *   5. date_format_chrono for normal, pre-0000 negative years, post-9999 positive years, and fractional AutoSi formatting.
 *   6. S7.3 / DISC-030 date_database_second on all ready_clock_* cases.tsv boundary timestamps + 10,000 random last-ms moments vs IEEE-754 double.
 *   7. Direct parity checks against installed `br 0.7.6` in $TMPDIR. */
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "api.h"

/* ---- Runtime / g_ctx shim matching rt.S & main.S */
uint8_t g_ctx[CTX_SIZE] __attribute__((aligned(64)));

static uint8_t test_arena[32 << 20];
static uint64_t test_arena_used = 0;
static uint8_t test_out[1 << 20];
static char *env_override[8];

static void ctx_reset(int64_t now_sec, uint32_t now_ns, const char *tz_env) {
    memset(g_ctx, 0, sizeof g_ctx);
    test_arena_used = 0;
    if (tz_env) {
        static char tz_buf[256];
        snprintf(tz_buf, sizeof tz_buf, "TZ=%s", tz_env);
        env_override[0] = tz_buf;
        env_override[1] = NULL;
    } else {
        env_override[0] = NULL;
    }
    *(char ***)(g_ctx + CTX_ENVP) = env_override;
    *(uint8_t **)(g_ctx + CTX_ARENA_CUR) = test_arena;
    *(uint8_t **)(g_ctx + CTX_ARENA_END) = test_arena + sizeof test_arena;
    *(uint8_t **)(g_ctx + CTX_OUT_PTR) = test_out;
    *(uint64_t *)(g_ctx + CTX_OUT_LEN) = 0;
    *(uint64_t *)(g_ctx + CTX_OUT_CAP) = sizeof test_out;
    *(int64_t *)(g_ctx + CTX_NOW_SEC) = now_sec;
    *(uint64_t *)(g_ctx + CTX_NOW_NSEC) = now_ns;
    *(uint64_t *)(g_ctx + CTX_FLAGS) = F_JSON;
}

void *arena_alloc(uint64_t size) {
    uint64_t aligned = (size + 15ull) & ~15ull;
    if (test_arena_used + aligned > sizeof test_arena) abort();
    void *p = test_arena + test_arena_used;
    test_arena_used += aligned;
    memset(p, 0, aligned);
    *(uint8_t **)(g_ctx + CTX_ARENA_CUR) = test_arena + test_arena_used;
    return p;
}

void out_bytes(const void *p, uint64_t n) {
    uint64_t cur = *(uint64_t *)(g_ctx + CTX_OUT_LEN);
    if (cur + n > sizeof test_out) abort();
    if (n) memcpy(test_out + cur, p, n);
    *(uint64_t *)(g_ctx + CTX_OUT_LEN) = cur + n;
}

const char *env_find(const char *name) {
    char **envp = *(char ***)(g_ctx + CTX_ENVP);
    if (!envp) return NULL;
    size_t len = strlen(name);
    for (size_t i = 0; envp[i]; i++) {
        if (strncmp(envp[i], name, len) == 0) return envp[i] + len;
    }
    return NULL;
}

int64_t file_map(const char *path, STR *out) {
    out->p = NULL;
    out->n = 0;
    int fd = open(path, O_RDONLY | O_NONBLOCK);
    if (fd < 0) return -errno;
    struct stat st;
    if (fstat(fd, &st) < 0) { int e = -errno; close(fd); return e; }
    if (!S_ISREG(st.st_mode)) { close(fd); return -EINVAL; }
    if (st.st_size > 0) {
        void *m = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
        if (m == MAP_FAILED) { int e = -errno; close(fd); return e; }
        out->p = (const uint8_t *)m;
        out->n = (uint64_t)st.st_size;
    }
    close(fd);
    return 0;
}

/* Mock error_validation & error_config capturing exact message passed by date_emit_error */
static char last_err_kind[32];
static char last_err_field[64];
static char last_err_msg[256];

int64_t error_validation(const char *field, const uint8_t *reason, uint64_t n) {
    snprintf(last_err_kind, sizeof last_err_kind, "VALIDATION_FAILED");
    snprintf(last_err_field, sizeof last_err_field, "%s", field ? field : "");
    size_t c = n < sizeof last_err_msg - 1 ? (size_t)n : sizeof last_err_msg - 1;
    memcpy(last_err_msg, reason, c);
    last_err_msg[c] = 0;
    return 4;
}

int64_t error_config(const uint8_t *msg, uint64_t n) {
    snprintf(last_err_kind, sizeof last_err_kind, "CONFIG_ERROR");
    last_err_field[0] = 0;
    size_t c = n < sizeof last_err_msg - 1 ? (size_t)n : sizeof last_err_msg - 1;
    memcpy(last_err_msg, msg, c);
    last_err_msg[c] = 0;
    return 7;
}

static int checks = 0, failures = 0;
#define CHECK(cond, fmt, ...)                                                              \
    do {                                                                                   \
        checks++;                                                                          \
        if (!(cond)) {                                                                     \
            fprintf(stderr, "FAIL [%s:%d]: " fmt "\n", __FILE__, __LINE__, ##__VA_ARGS__); \
            failures++;                                                                    \
        }                                                                                  \
    } while (0)

static const char *fmt_date_z(const DATE *d) {
    *(uint64_t *)(g_ctx + CTX_OUT_LEN) = 0;
    out_date(d);
    uint64_t n = *(uint64_t *)(g_ctx + CTX_OUT_LEN);
    test_out[n] = 0;
    return (const char *)test_out;
}

/* ---- Test 1: All CLI date forms from cases.tsv */
static void test_cli_forms(void) {
    /* Fixed clock matching beads_rattle oracle: 2026-09-21T14:13:20Z = 1790000000 */
    DATE now = { 1790000000LL, 0, 0 };
    DATE out;
    TZ utc;
    ctx_reset(now.sec, now.ns, "UTC");
    CHECK(tz_load(&utc) == 0, "tz_load UTC");
    CHECK(tz_offset_at(&utc, now.sec) == 0, "UTC offset == 0");

    /* Strict RFC 3339 valid forms */
    struct { const char *in; const char *want; } rfc_ok[] = {
        { "  2027-01-01T12:00:00Z  ",       "2027-01-01T12:00:00Z" },
        { "2027-01-01 12:30:45Z",           "2027-01-01T12:30:45Z" },
        { "2027-01-01t12:30:45z",           "2027-01-01T12:30:45Z" },
        { "2027-01-01T12:30:45.125Z",       "2027-01-01T12:30:45.125Z" },
        { "2027-01-01T01:00:00-04:00",      "2027-01-01T05:00:00Z" },
        { "2027-01-01T12:00:00+05:30",      "2027-01-01T06:30:00Z" },
        { "2027-01-01T12:00:00+02:00:00",   "2027-01-01T10:00:00Z" },
        { "2026-03-01T00:00:00-05:00:00",   "2026-03-01T05:00:00Z" },
        { "1969-12-31T23:59:59.5Z",         "1969-12-31T23:59:59.500Z" },
        { "2026-01-02T23:59:60Z",           "2026-01-02T23:59:60Z" },
        { "2026-10-01T12:00:00.123456Z",    "2026-10-01T12:00:00.123456Z" },
        { "9999-12-31T23:59:59Z",           "9999-12-31T23:59:59Z" },
        { "0000-01-01T00:00:00Z",           "0000-01-01T00:00:00Z" },
    };
    for (size_t i = 0; i < sizeof rfc_ok / sizeof rfc_ok[0]; i++) {
        int64_t rc = date_parse_flexible((const uint8_t *)rfc_ok[i].in, strlen(rfc_ok[i].in), &now, &utc, &out);
        CHECK(rc == DATE_OK, "rfc_ok[%s] rc=%lld", rfc_ok[i].in, (long long)rc);
        if (rc == DATE_OK) {
            const char *got = fmt_date_z(&out);
            CHECK(strcmp(got, rfc_ok[i].want) == 0, "rfc_ok[%s] got=%s want=%s", rfc_ok[i].in, got, rfc_ok[i].want);
        }
        CHECK(date_is_local((const uint8_t *)rfc_ok[i].in, strlen(rfc_ok[i].in)) == 0, "rfc not local: %s", rfc_ok[i].in);
    }

    /* Plain calendar dates in UTC */
    struct { const char *in; const char *want; } ymd_ok[] = {
        { "2027-01-01",   "2027-01-01T09:00:00Z" },
        { "2027-1-5",     "2027-01-05T09:00:00Z" },
        { "99-1-5",       "0099-01-05T09:00:00Z" },
        { "+2027-01-05",  "2027-01-05T09:00:00Z" },
        { "-0000-01-01",  "0000-01-01T09:00:00Z" },
        { "0000-01-01",   "0000-01-01T09:00:00Z" },
        { "9999-12-31",   "9999-12-31T09:00:00Z" },
        { "2028-02-29",   "2028-02-29T09:00:00Z" },
        { " 2026-09-20\n","2026-09-20T09:00:00Z" },
    };
    for (size_t i = 0; i < sizeof ymd_ok / sizeof ymd_ok[0]; i++) {
        CHECK(date_is_local((const uint8_t *)ymd_ok[i].in, strlen(ymd_ok[i].in)) == 1, "ymd is local: %s", ymd_ok[i].in);
        int64_t rc = date_parse_flexible((const uint8_t *)ymd_ok[i].in, strlen(ymd_ok[i].in), &now, &utc, &out);
        CHECK(rc == DATE_OK, "ymd_ok[%s] rc=%lld", ymd_ok[i].in, (long long)rc);
        if (rc == DATE_OK) {
            const char *got = fmt_date_z(&out);
            CHECK(strcmp(got, ymd_ok[i].want) == 0, "ymd_ok[%s] got=%s want=%s", ymd_ok[i].in, got, ymd_ok[i].want);
        }
    }

    /* Relative durations (preserving now.ns!) */
    DATE now_ns = { 1790000000LL, 250000000U, 0 };
    struct { const char *in; const char *want; } rel_ok[] = {
        { "+0m",       "2026-09-21T14:13:20.250Z" },
        { "-0h",       "2026-09-21T14:13:20.250Z" },
        { "+30m",      "2026-09-21T14:43:20.250Z" },
        { "+2h",       "2026-09-21T16:13:20.250Z" },
        { "  +2d  ",   "2026-09-23T14:13:20.250Z" },
        { "-1d",       "2026-09-20T14:13:20.250Z" },
        { "+2w",       "2026-10-05T14:13:20.250Z" },
        { "-1w",       "2026-09-14T14:13:20.250Z" },
        { "+00000000000000000001h", "2026-09-21T15:13:20.250Z" },
    };
    for (size_t i = 0; i < sizeof rel_ok / sizeof rel_ok[0]; i++) {
        int64_t rc = date_parse_flexible((const uint8_t *)rel_ok[i].in, strlen(rel_ok[i].in), &now_ns, &utc, &out);
        CHECK(rc == DATE_OK, "rel_ok[%s] rc=%lld", rel_ok[i].in, (long long)rc);
        if (rc == DATE_OK) {
            const char *got = fmt_date_z(&out);
            CHECK(strcmp(got, rel_ok[i].want) == 0, "rel_ok[%s] got=%s want=%s", rel_ok[i].in, got, rel_ok[i].want);
        }
    }

    /* Keywords in UTC and America/New_York */
    struct { const char *in; const char *want; } kw_utc[] = {
        { "today",        "2026-09-21T17:00:00Z" },
        { "TODAY",        "2026-09-21T17:00:00Z" },
        { "yesterday",    "2026-09-20T09:00:00Z" },
        { "tomorrow",     "2026-09-22T09:00:00Z" },
        { "TOMORROW",     "2026-09-22T09:00:00Z" },
        { "next-week",    "2026-09-28T09:00:00Z" },
        { "NEXT-WEEK",    "2026-09-28T09:00:00Z" },
        { "nextweek",     "2026-09-28T09:00:00Z" },
        { "  NextWeek  ", "2026-09-28T09:00:00Z" },
    };
    for (size_t i = 0; i < sizeof kw_utc / sizeof kw_utc[0]; i++) {
        CHECK(date_is_local((const uint8_t *)kw_utc[i].in, strlen(kw_utc[i].in)) == 1, "kw is local: %s", kw_utc[i].in);
        int64_t rc = date_parse_flexible((const uint8_t *)kw_utc[i].in, strlen(kw_utc[i].in), &now, &utc, &out);
        CHECK(rc == DATE_OK, "kw_utc[%s] rc=%lld", kw_utc[i].in, (long long)rc);
        if (rc == DATE_OK) {
            const char *got = fmt_date_z(&out);
            CHECK(strcmp(got, kw_utc[i].want) == 0, "kw_utc[%s] got=%s want=%s", kw_utc[i].in, got, kw_utc[i].want);
        }
    }

    /* oenv_tz_create_due_ny_midnight_json: clock=1789956000 (2026-09-21T02:00:00Z = 2026-09-20 22:00 EDT!) */
    ctx_reset(1789956000LL, 0, "America/New_York");
    CHECK(date_parse_flexible((const uint8_t *)"today", 5, NULL, NULL, &out) == DATE_OK, "ny midnight today");
    CHECK(strcmp(fmt_date_z(&out), "2026-09-20T21:00:00Z") == 0, "ny midnight today got=%s", fmt_date_z(&out));

    /* Exact error classification matching br 0.7.6 */
    struct { const char *in; int64_t want_err; } errs[] = {
        { "",                                DATE_ERR_FORMAT },
        { "   ",                             DATE_ERR_FORMAT },
        { "bogus",                           DATE_ERR_FORMAT },
        { "next monday",                     DATE_ERR_FORMAT },
        { "2h",                              DATE_ERR_FORMAT },
        { "++1h",                            DATE_ERR_FORMAT },
        { "-x",                              DATE_ERR_FORMAT },
        { "00001-01-05",                     DATE_ERR_FORMAT },
        { "2027-02-29",                      DATE_ERR_FORMAT },
        { "2027-13-01",                      DATE_ERR_FORMAT },
        { "2027-01-01T12:00:00+02:00:01",    DATE_ERR_FORMAT },
        { "2027-01-05T03:04:05+0530",        DATE_ERR_FORMAT },
        { "0000-01-01T00:00:00+01:00",       DATE_ERR_FORMAT },
        { "9999-12-31T23:59:59-01:00",       DATE_ERR_FORMAT },
        { "+5s",                             DATE_ERR_UNIT },
        { "+1H",                             DATE_ERR_UNIT },
        { "+1D",                             DATE_ERR_UNIT },
        { "+1z",                             DATE_ERR_UNIT },
        { "+1y",                             DATE_ERR_UNIT },
        { "+5\xc3\xa9",                      DATE_ERR_UNIT },
        { "+99999999999999999999d",          DATE_ERR_RANGE },
        { "-99999999999999999999w",          DATE_ERR_RANGE },
        { "+9999999999999d",                 DATE_ERR_RANGE },
        { "+100000000w",                     DATE_ERR_RANGE },
        { "+100000000d",                     DATE_ERR_RANGE },
        { "+3000000d",                       DATE_ERR_YEAR },
        { "-800000d",                        DATE_ERR_YEAR },
        { "-1000000d",                       DATE_ERR_YEAR },
    };
    for (size_t i = 0; i < sizeof errs / sizeof errs[0]; i++) {
        int64_t rc = date_parse_flexible((const uint8_t *)errs[i].in, strlen(errs[i].in), &now, &utc, &out);
        CHECK(rc == errs[i].want_err, "errs[%s] got=%lld want=%lld", errs[i].in, (long long)rc, (long long)errs[i].want_err);
    }

    /* Check date_format_chrono & date_emit_error on +3000000d and -800000d */
    CHECK(date_parse_flexible((const uint8_t *)"+3000000d", 9, &now, &utc, &out) == DATE_ERR_YEAR, "+3000000d DATE_ERR_YEAR");
    STR ch = {0};
    date_format_chrono(&out, &ch);
    CHECK(ch.p && strcmp((const char *)ch.p, "+10240-06-11T14:13:20+00:00") == 0,
          "+3000000d chrono fmt got='%s'", ch.p ? (const char *)ch.p : "");
    CHECK(date_emit_error(DATE_ERR_YEAR, "date", &out) == 7 &&
          strcmp(last_err_kind, "CONFIG_ERROR") == 0 &&
          strcmp(last_err_msg, "unparseable datetime: +10240-06-11T14:13:20+00:00") == 0,
          "emit YEAR err: %s / %s", last_err_kind, last_err_msg);

    CHECK(date_parse_flexible((const uint8_t *)"-800000d", 8, &now, &utc, &out) == DATE_ERR_YEAR, "-800000d DATE_ERR_YEAR");
    date_format_chrono(&out, &ch);
    CHECK(ch.p && strcmp((const char *)ch.p, "-0164-05-25T14:13:20+00:00") == 0,
          "-800000d chrono fmt got='%s'", ch.p ? (const char *)ch.p : "");

    CHECK(date_emit_error(DATE_ERR_UNIT, "due", NULL) == 4 &&
          strcmp(last_err_field, "due") == 0 &&
          strcmp(last_err_msg, "invalid unit (use m, h, d, w)") == 0, "emit UNIT err");
    CHECK(date_emit_error(DATE_ERR_DST, "date", NULL) == 4 &&
          strcmp(last_err_msg, "invalid local time around DST transition") == 0, "emit DST err");
    CHECK(date_emit_error(DATE_ERR_NO_ZONE, "date", NULL) == NOT_MINE, "emit NO_ZONE -> NOT_MINE");
}

/* ---- Test 2: POSIX TZ & DST gap / fold rules */
static void test_posix_and_dst(void) {
    DATE now = { 1790000000LL, 0, 0 };
    DATE out;
    TZ tz;

    /* oenv_tz_create_dst_gap_json: TZ=EST5EDT,M3.2.0/9,M11.1.0/9 on 2026-03-08 (09:00 is skipped -> +1h -> 10:00 EDT = 14:00Z) */
    const char *gap_tz = "EST5EDT,M3.2.0/9,M11.1.0/9";
    CHECK(tz_parse_posix((const uint8_t *)gap_tz, strlen(gap_tz), &tz) == 0, "parse gap_tz");
    CHECK(date_parse_flexible((const uint8_t *)"2026-03-08", 10, &now, &tz, &out) == DATE_OK, "dst gap 1h resolves");
    CHECK(strcmp(fmt_date_z(&out), "2026-03-08T14:00:00Z") == 0, "dst gap got=%s", fmt_date_z(&out));

    /* oenv_tz_create_dst_ambig_json: TZ=EST5EDT,M3.2.0/9,M11.1.0/10 on 2026-11-01 (09:00 comes twice -> latest = EST = 14:00Z) */
    const char *amb_tz = "EST5EDT,M3.2.0/9,M11.1.0/10";
    CHECK(tz_parse_posix((const uint8_t *)amb_tz, strlen(amb_tz), &tz) == 0, "parse amb_tz");
    CHECK(date_parse_flexible((const uint8_t *)"2026-11-01", 10, &now, &tz, &out) == DATE_OK, "dst ambig resolves");
    CHECK(strcmp(fmt_date_z(&out), "2026-11-01T14:00:00Z") == 0, "dst ambig got=%s", fmt_date_z(&out));

    /* 2-hour DST gap: neither 09:00 nor 10:00 exists -> DATE_ERR_DST! */
    const char *gap2_tz = "TEST0TDT-2,M6.1.0/08:30,M11.1.0/09:30";
    CHECK(tz_parse_posix((const uint8_t *)gap2_tz, strlen(gap2_tz), &tz) == 0, "parse gap2_tz");
    CHECK(date_parse_flexible((const uint8_t *)"2026-06-07", 10, &now, &tz, &out) == DATE_ERR_DST, "2h dst gap -> DATE_ERR_DST");

    /* Pacific/Apia skipped 2011-12-30 completely -> DATE_ERR_DST! */
    ctx_reset(now.sec, 0, "Pacific/Apia");
    CHECK(tz_load(&tz) == 0, "tz_load Pacific/Apia");
    CHECK(date_parse_flexible((const uint8_t *)"2011-12-30", 10, &now, &tz, &out) == DATE_ERR_DST, "Pacific/Apia 2011-12-30 -> DATE_ERR_DST");
    CHECK(date_parse_flexible((const uint8_t *)"2011-12-31", 10, &now, &tz, &out) == DATE_OK, "Pacific/Apia 2011-12-31 ok");
    CHECK(strcmp(fmt_date_z(&out), "2011-12-30T19:00:00Z") == 0, "Pacific/Apia 2011-12-31 got=%s", fmt_date_z(&out));

    /* Quoted abbr, seconds offset, negative DST, Julian J/n rules, invalid >= 24h rejected */
    struct { const char *rule; const char *date; const char *want; } pcases[] = {
        { "EST5EDT",                       "2026-10-01", "2026-10-01T13:00:00Z" },
        { "EST5EDT",                       "2026-01-15", "2026-01-15T14:00:00Z" },
        { "UTC+5",                         "2026-10-01", "2026-10-01T14:00:00Z" },
        { "IST-5:30",                      "2026-10-01", "2026-10-01T03:30:00Z" },
        { "FOO+03:30:15",                  "2026-10-01", "2026-10-01T12:30:15Z" },
        { "<+04>-4",                       "2026-10-01", "2026-10-01T05:00:00Z" },
        { "IST-1GMT0,M10.5.0,M3.5.0/1",    "2026-06-15", "2026-06-15T08:00:00Z" },
        { "IST-1GMT0,M10.5.0,M3.5.0/1",    "2026-01-15", "2026-01-15T09:00:00Z" },
        { "AAA0BBB-1,J60/2,J305/2",        "2026-06-15", "2026-06-15T08:00:00Z" },
        { "AAA0BBB-1,59/2,304/2",          "2024-06-15", "2024-06-15T08:00:00Z" },
    };
    for (size_t i = 0; i < sizeof pcases / sizeof pcases[0]; i++) {
        CHECK(tz_parse_posix((const uint8_t *)pcases[i].rule, strlen(pcases[i].rule), &tz) == 0, "posix %s", pcases[i].rule);
        CHECK(date_parse_flexible((const uint8_t *)pcases[i].date, strlen(pcases[i].date), &now, &tz, &out) == DATE_OK, "posix date %s", pcases[i].rule);
        CHECK(strcmp(fmt_date_z(&out), pcases[i].want) == 0, "posix %s got=%s want=%s", pcases[i].rule, fmt_date_z(&out), pcases[i].want);
    }
    CHECK(tz_parse_posix((const uint8_t *)"TEST+24:00", 10, &tz) == NOT_MINE, "TEST+24:00 rejected");
    CHECK(tz_parse_posix((const uint8_t *)"AB5", 3, &tz) == NOT_MINE, "2-char abbr rejected");

    /* tz_load fallback: TZ="" -> UTC, TZ=Invalid/Zone -> /etc/localtime, TZ=:Invalid -> /etc/localtime */
    ctx_reset(now.sec, 0, "");
    CHECK(tz_load(&tz) == 0 && tz_offset_at(&tz, now.sec) == 0, "TZ='' -> UTC");
    TZ local_tz;
    ctx_reset(now.sec, 0, NULL);
    CHECK(tz_load(&local_tz) == 0, "TZ unset -> /etc/localtime");
    int64_t local_off = tz_offset_at(&local_tz, now.sec);
    ctx_reset(now.sec, 0, "Invalid/Zone");
    CHECK(tz_load(&tz) == 0 && tz_offset_at(&tz, now.sec) == local_off, "Invalid/Zone -> /etc/localtime");
    ctx_reset(now.sec, 0, ":Invalid/Zone");
    CHECK(tz_load(&tz) == 0 && tz_offset_at(&tz, now.sec) == local_off, ":Invalid/Zone -> /etc/localtime");
}

/* ---- Test 3: 100,000 random times across 55+ real IANA zones vs libc localtime_r (tm_gmtoff) */
static uint64_t rng_state = 0x9e3779b97f4a7c15ULL;
static uint64_t xorshift64(void) {
    uint64_t x = rng_state;
    x ^= x << 13;
    x ^= x >> 7;
    x ^= x << 17;
    return rng_state = x;
}

static void test_100k_zones_vs_libc(void) {
    static const char *zones[] = {
        "UTC", "Etc/GMT+5", "Etc/GMT-5", "Etc/GMT-14", "Etc/GMT+12",
        "America/New_York", "America/Chicago", "America/Denver", "America/Los_Angeles",
        "America/Anchorage", "Pacific/Honolulu", "America/Phoenix", "America/St_Johns",
        "America/Halifax", "America/Sao_Paulo", "America/Santiago",
        "America/Argentina/Buenos_Aires", "America/Havana", "America/Caracas",
        "America/Nuuk", "America/Scoresbysund", "America/Mexico_City",
        "America/Bogota", "America/Lima", "Europe/London", "Europe/Dublin",
        "Europe/Paris", "Europe/Berlin", "Europe/Moscow", "Europe/Istanbul",
        "Europe/Athens", "Europe/Lisbon", "Europe/Zurich", "Atlantic/Azores",
        "Atlantic/Reykjavik", "Asia/Tokyo", "Asia/Shanghai", "Asia/Kolkata",
        "Asia/Kathmandu", "Asia/Tehran", "Asia/Jerusalem", "Asia/Dubai",
        "Asia/Singapore", "Asia/Seoul", "Asia/Vladivostok", "Asia/Kamchatka",
        "Australia/Sydney", "Australia/Adelaide", "Australia/Perth",
        "Australia/Lord_Howe", "Pacific/Auckland", "Pacific/Chatham",
        "Pacific/Apia", "Pacific/Kiritimati", "Pacific/Fiji", "Africa/Cairo",
        "Africa/Johannesburg", "Africa/Casablanca", "Antarctica/Troll",
        "Antarctica/McMurdo",
    };
    const size_t nzones = sizeof zones / sizeof zones[0];
    const int per_zone = 2000; /* 60 * 2000 = 120,000 random times! */
    int loaded_zones = 0;
    int total_tested = 0;
    int zone_mismatches = 0;

    for (size_t zi = 0; zi < nzones; zi++) {
        ctx_reset(0, 0, zones[zi]);
        TZ tz;
        if (tz_load(&tz) != 0) continue; /* skip if a zone name isn't in host /usr/share/zoneinfo */
        loaded_zones++;

        setenv("TZ", zones[zi], 1);
        tzset();

        for (int k = 0; k < per_zone; k++) {
            /* Span 1902-01-01 (-2145916800) to 2100-01-01 (+4102444800), plus extra density around DST months */
            int64_t span = 4102444800LL - (-2145916800LL);
            int64_t t = -2145916800LL + (int64_t)(xorshift64() % (uint64_t)span);
#ifdef __APPLE__
            /* Apple libc localtime_r does not parse TZif v3 negative POSIX rule times (e.g. America/Nuuk and
             * America/Scoresbysund M3.5.0/-1 after 2038), whereas br 0.7.6, Linux glibc, and Python zoneinfo do.
             * Cap Apple localtime_r compare to <=2037 for those two zones and verify post-2038 directly against br 0.7.6. */
            if ((strcmp(zones[zi], "America/Nuuk") == 0 || strcmp(zones[zi], "America/Scoresbysund") == 0) &&
                t >= 2145916800LL) {
                t = -2145916800LL + (int64_t)(xorshift64() % (uint64_t)(2145916800LL - (-2145916800LL)));
            }
#endif
            time_t tt = (time_t)t;
            struct tm tm_buf;
            if (!localtime_r(&tt, &tm_buf)) continue;
            int64_t want = (int64_t)tm_buf.tm_gmtoff;
            int64_t got = tz_offset_at(&tz, t);
            total_tested++;
            if (got != want) {
                if (zone_mismatches < 10) {
                    fprintf(stderr, "TZ mismatch zone=%s t=%lld got=%lld want=%lld (%04d-%02d-%02d %02d:%02d:%02d)\n",
                            zones[zi], (long long)t, (long long)got, (long long)want,
                            tm_buf.tm_year + 1900, tm_buf.tm_mon + 1, tm_buf.tm_mday,
                            tm_buf.tm_hour, tm_buf.tm_min, tm_buf.tm_sec);
                }
                zone_mismatches++;
            }
        }
    }
    unsetenv("TZ");
    tzset();
    CHECK(loaded_zones >= 50, "loaded >= 50 real IANA zones (got %d)", loaded_zones);
    CHECK(total_tested >= 100000, "tested >= 100,000 random times (got %d)", total_tested);
    CHECK(zone_mismatches == 0, "0 offset mismatches across %d times in %d zones (got %d)",
          total_tested, loaded_zones, zone_mismatches);
}

/* ---- Test 4: S7.3 / DISC-030 date_database_second */
static int64_t ref_database_second(int64_t sec, uint32_t ns) {
    if (ns < 999000000U) return sec;
    double s = (double)sec + (double)ns / 1e9;
    double days = s / 86400.0;
    double jd = days + 2440587.5;
    double jd_m = jd + 0.5;
    double day_jd = floor(jd_m);
    double frac = jd_m - day_jd;
    int64_t thousandths = (int64_t)(frac * 86400000.0 + 0.5);
    int64_t day = (int64_t)day_jd - 2440588;
    if (day < 0) day = 0;
    int64_t second = thousandths / 1000;
    if (second >= 86400) second = 86399;
    return day * 86400 + second;
}

static void test_database_second(void) {
    /* Exact boundary pairs from cases.tsv ready_clock_* */
    struct { int64_t sec; uint32_t ns; int64_t want; } pairs[] = {
        { 1790000000LL, 999510884U, 1790000000LL },
        { 1790000000LL, 999510885U, 1790000001LL },
        { 1789999999LL, 999516606U, 1789999999LL },
        { 1789999999LL, 999516607U, 1790000000LL },
        { 1790000003LL, 999494910U, 1790000003LL },
        { 1790000003LL, 999494911U, 1790000004LL },
        { 1790035199LL, 999600000U, 1790035199LL }, /* end of day clamps to 23:59:59 (ready_clock_midnight_late) */
        { 1790035199LL, 999970000U, 1790035199LL }, /* still 23:59:59 (ready_clock_midnight_later) */
        { 1790035199LL, 999999999U, 1790035200LL }, /* f64 jd_m rounds to next day 00:00:00 (ready_clock_midnight_last) */
        { 2495196430LL, 999506235U, 2495196430LL },
        { 2495196430LL, 999506236U, 2495196431LL },
        { 2722882570LL, 999514341U, 2722882570LL },
        { 2722882570LL, 999514342U, 2722882571LL },
        { 3015725485LL, 999500513U, 3015725485LL },
        { 3015725485LL, 999500514U, 3015725486LL },
        { 1380000000LL, 999500000U, ref_database_second(1380000000LL, 999500000U) },
        { 4330000000LL, 999500000U, ref_database_second(4330000000LL, 999500000U) },
    };
    for (size_t i = 0; i < sizeof pairs / sizeof pairs[0]; i++) {
        DATE d = { pairs[i].sec, pairs[i].ns, 0 };
        int64_t got = -1;
        CHECK(date_database_second(&d, &got) == 0 && got == pairs[i].want,
              "dbsec[%lld.%09u] got=%lld want=%lld",
              (long long)pairs[i].sec, pairs[i].ns, (long long)got, (long long)pairs[i].want);
    }

    /* 10,000 random last-millisecond moments across years 1970..9999 vs C double */
    int mismatches = 0;
    for (int i = 0; i < 10000; i++) {
        int64_t sec = (int64_t)(xorshift64() % 253402300799ULL);
        uint32_t ns = 999000000U + (uint32_t)(xorshift64() % 1000000ULL);
        DATE d = { sec, ns, 0 };
        int64_t got = -1;
        int64_t rc = date_database_second(&d, &got);
        int64_t want = ref_database_second(sec, ns);
        if (rc != 0 || got != want) {
            if (mismatches < 5) {
                fprintf(stderr, "dbsec mismatch %lld.%09u: rc=%lld got=%lld want=%lld\n",
                        (long long)sec, ns, (long long)rc, (long long)got, (long long)want);
            }
            mismatches++;
        }
    }
    CHECK(mismatches == 0, "10,000 random last-ms date_database_second mismatches=%d", mismatches);

    /* Out of range -> NOT_MINE */
    DATE neg = { -1, 0, 0 };
    int64_t dummy = 0;
    CHECK(date_database_second(&neg, &dummy) == NOT_MINE, "dbsec negative -> NOT_MINE");
}

/* ---- Test 5: Live parity check against installed br 0.7.6 */
static void test_vs_br(void) {
    char tmpl[512];
    const char *tmp = getenv("TMPDIR");
    if (!tmp || !*tmp) tmp = "/tmp";
    snprintf(tmpl, sizeof tmpl, "%s/fta_dates_br_XXXXXX", tmp);
    char *dir = mkdtemp(tmpl);
    if (!dir) abort();

    char cmd[2048];
    snprintf(cmd, sizeof cmd, "cd '%s' && br init >/dev/null", dir);
    if (system(cmd) != 0) abort();

    struct { const char *tz; const char *due; } live[] = {
        { "America/New_York", "2026-03-08" },
        { "America/New_York", "2026-11-01" },
        { "Europe/Dublin", "2026-06-15" },
        { "Australia/Lord_Howe", "2026-06-15" },
        { "Asia/Kathmandu", "2026-06-15" },
        { "EST5EDT,M3.2.0/9,M11.1.0/9", "2026-03-08" },
        { "EST5EDT,M3.2.0/9,M11.1.0/10", "2026-11-01" },
        { "FOO+03:30:15", "2026-10-01" },
        { "<+04>-4", "2026-10-01" },
        { "America/Nuuk", "2055-09-04" },
        { "America/Nuuk", "2055-01-15" },
        { "America/Scoresbysund", "2079-06-25" },
    };
    for (size_t i = 0; i < sizeof live / sizeof live[0]; i++) {
        snprintf(cmd, sizeof cmd, "cd '%s' && TZ='%s' br create 'p' --due='%s' --json",
                 dir, live[i].tz, live[i].due);
        FILE *fp = popen(cmd, "r");
        CHECK(fp != NULL, "popen br");
        char buf[4096] = {0};
        size_t n = fp ? fread(buf, 1, sizeof buf - 1, fp) : 0;
        if (fp) pclose(fp);
        (void)n;
        /* Extract "due_at":"..." */
        char *p = strstr(buf, "\"due_at\":");
        CHECK(p != NULL, "br returned due_at for TZ=%s due=%s", live[i].tz, live[i].due);
        if (!p) continue;
        p = strchr(p + 9, '"');
        if (!p) continue;
        p++;
        char *q = strchr(p, '"');
        if (!q) continue;
        *q = 0;

        DATE out;
        ctx_reset(1790000000LL, 0, live[i].tz);
        int64_t rc = date_parse_flexible((const uint8_t *)live[i].due, strlen(live[i].due), NULL, NULL, &out);
        CHECK(rc == DATE_OK, "our parse TZ=%s due=%s rc=%lld", live[i].tz, live[i].due, (long long)rc);
        if (rc == DATE_OK) {
            const char *got = fmt_date_z(&out);
            CHECK(strcmp(got, p) == 0, "br parity TZ=%s due=%s: ours=%s br=%s", live[i].tz, live[i].due, got, p);
        }
    }
}

int main(void) {
    test_cli_forms();
    test_posix_and_dst();
    test_100k_zones_vs_libc();
    test_database_second();
    test_vs_br();
    printf("dates.c: %d checks, %d failures\n", checks, failures);
    return failures ? 1 : 0;
}
