// kernels.c: each kernel of kern.S and text.S against beads_rattle's own function (ref/ref.rs), on random texts.
//     kernels [ROUNDS] [SEED]
// Every text ends right before a page that can't be read, so a read past its end is a fault. The texts are made of the pieces that
// matter: runs of plain bytes, quotes, escapes, controls, UTF-8 of each length, and broken UTF-8.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include "api.h"

// The arena and the answer, in place of rt.S, whose start is the program's.
static uint8_t arena[1 << 20], answer[1 << 16];
static uint64_t arena_used, answered;
void *arena_alloc(uint64_t size) {
    uint8_t *p = arena + arena_used;
    arena_used += (size + 15) & ~15ull;
    if (arena_used > sizeof arena) abort();
    return memset(p, 0, size);
}
void out_bytes(const void *p, uint64_t n) {
    if (answered + n > sizeof answer) abort();
    memcpy(answer + answered, p, n);
    answered += n;
}
uint64_t ref_plain(const uint8_t *, uint64_t);
uint64_t ref_ascii(const uint8_t *, uint64_t);
uint64_t ref_line(const uint8_t *, uint64_t);
uint64_t ref_utf8(const uint8_t *, uint64_t);
uint64_t ref_less(const uint8_t *, uint64_t, const uint8_t *, uint64_t);
uint64_t ref_has(const uint8_t *, uint64_t, const uint8_t *, uint64_t);
int64_t ref_quoted(const uint8_t *, uint64_t, uint8_t *);
int64_t ref_unescape(const uint8_t *, uint64_t, uint8_t *);
int64_t ref_date(const uint8_t *, uint64_t, int64_t *, uint32_t *, uint8_t *);

static uint64_t state;
static uint64_t next(void) {
    state ^= state << 13;
    state ^= state >> 7;
    state ^= state << 17;
    return state;
}
static uint64_t below(uint64_t n) { return next() % n; }

enum { MOST = 700, GOOD = 22, GOODS = 7 };
static const char *const pieces[] = {
    "\"", "\\", "\\\"", "\\\\", "\\n", "\\u0041", "\\u00e9", "\\u20ac", "\\ud83d\\ude00", "\\ud83d", "\\ude00",
    "\\uZZZZ", "\\u12", "\\/", "\\b\\f\\r\\t", "\\x", "\n", "\r", "\t", "\x01", "\x1f", "\x7f",
    // from GOOD on, UTF-8 at the borders of its forms
    "\xc3\xa9", "\xe2\x82\xac", "\xf0\x9f\x98\x80", "\xe0\xa0\x80", "\xef\xbf\xbf", "\xf4\x8f\xbf\xbf", "\xed\x9f\xbf",
    // and what isn't UTF-8
    "\xc0\x80", "\xe0\x9f\xbf", "\xed\xa0\x80", "\xf4\x90\x80\x80", "\x80", "\xc3", "\xe2\x82", "\xf0\x9f\x98", "\xff",
    "\xf0\x8f\xbf\xbf", "\xf8\x88\x80\x80\x80"};

static uint64_t make(uint8_t *out) {
    uint64_t want = below(4) ? below(100) : below(MOST - 80), n = 0, kind = below(3);
    while (n < want) {
        const char *p = 0;
        if ((kind == 0 && below(40) == 0) || (kind == 1 && below(4) == 0)) p = pieces[below(sizeof pieces / sizeof *pieces)];
        else if (below(12) == 0) p = pieces[GOOD + below(GOODS)];
        if (p) {
            memcpy(out + n, p, strlen(p));
            n += strlen(p);
            continue;
        }
        for (uint64_t k = below(40) + 1; k; k--) {
            uint8_t c = 32 + below(95);
            out[n++] = c == '"' || c == '\\' ? 'a' : c;
        }
    }
    return n;
}

static const char *name;
static void bad(const uint8_t *p, uint64_t n, const char *what, int64_t want, int64_t got) {
    printf("DIFFERENT %s: %s: wanted %lld, got %lld, for %llu bytes:", name, what, (long long)want, (long long)got, (unsigned long long)n);
    for (uint64_t i = 0; i < n && i < 120; i++) printf(" %02x", p[i]);
    printf("\n");
    exit(1);
}
#define SAME(what, want, got)                                                                                                    \
    do {                                                                                                                         \
        int64_t w_ = (int64_t)(want), g_ = (int64_t)(got);                                                                       \
        if (w_ != g_) bad(p, n, what, w_, g_);                                                                                   \
    } while (0)
#define OUT answer
#define LEN answered

static const char *const zones[] = {"Z", "Z", "Z", "+00:00", "-05:00", "+05:30", "+14:00", "-23:59", "z", "+0000", "", "+24:00"};

static int make_date(char *day, size_t room) {
    int year = below(8) ? 1960 + (int)below(120) : (int)below(10000);
    int k = snprintf(day, room, "%04d-%02d-%02dT%02d:%02d:%02d", year, (int)(1 + below(12 + !below(9))), (int)(1 + below(28 + below(5))),
                     (int)below(24 + !below(9)), (int)below(60 + !below(9)), (int)below(60 + 2 * !below(9)));
    if (below(3)) {
        day[k++] = '.';
        for (int digits = (int)below(11); digits > 0; digits--) day[k++] = (char)('0' + below(10));
    }
    k += snprintf(day + k, room - k, "%s", zones[below(12)]);
    if (below(8) == 0) day[below(k)] = " .:-+T0Zz9"[below(10)];
    return k;
}

// The forms that `br` reads beside RFC 3339: signs, short and long fields, white space at the joints, other zones.
static int add(char *day, int k, const char *part) {
    size_t n = strlen(part);
    memcpy(day + k, part, n);
    return k + (int)n;
}
static int add_white(char *day, int k) {
    static const char *const white[] = {" ", "\t", "\n", "\x0b", "\x0c", "\r", "\xc2\xa0", "\xc2\x85", "\xe1\x9a\x80", "\xe2\x80\x80", "\xe2\x80\x8a",
        "\xe2\x80\xa8", "\xe2\x80\xa9", "\xe2\x80\xaf", "\xe2\x81\x9f", "\xe3\x80\x80",
        "\xe2\x80\x8b", "\xe2\x80\xaa", "\xc2\x86", "\xe1\x9a\x81", "\xe3\x80\x81", "\x1f", "\xe2\x80"};   // the last seven are none
    for (uint64_t i = below(3); i; i--) k = add(day, k, white[below(4) ? below(16) : below(sizeof white / sizeof *white)]);
    return k;
}
static int add_number(char *day, int k, int value) {
    static const char *const forms[] = {"%02d", "%02d", "%02d", "%d", "%03d"};
    return k + sprintf(day + k, forms[below(5)], value);
}
static int make_loose_date(char *day) {
    static const char *const years[] = {"%04d", "%04d", "%04d", "%d", "+%04d", "+%d", "+%06d", "-%d", "%05d"};
    static const char *const loose_zones[] = {"Z", "z", "UTC", "utc", "uTc", "UT", "+00:00", "+0530", "-05:00", "\xe2\x88\x92" "03:00", "\xe2\x88\x93" "03:00",
        "+23:59", "-24:00", "+05:60", "+5:30", "+05", "+05:3", "", "Q"};
    int k = below(3) ? 0 : add_white(day, 0), odd = below(6) == 0;
    k += sprintf(day + k, years[below(9)], below(10) ? 1 + (int)below(9999) : (int)below(3) * 5000);
    day[k++] = '-', k = add_number(day, k, odd ? (int)below(15) : 1 + (int)below(12));
    day[k++] = '-', k = add_number(day, k, odd ? (int)below(34) : 1 + (int)below(29));
    day[k++] = "TtT T"[below(5)];
    if (below(4) == 0) k = add_white(day, k);
    k = add_number(day, k, (int)below(24 + odd)), day[k++] = ':';
    k = add_number(day, k, (int)below(60 + odd)), day[k++] = ':';
    k = add_number(day, k, below(8) ? (int)below(60) : 58 + (int)below(4));
    if (below(2)) {
        day[k++] = '.';
        for (uint64_t digits = below(13); digits; digits--) day[k++] = (char)('0' + below(10));
    }
    if (below(4) == 0) k = add_white(day, k);
    k = add(day, k, loose_zones[below(sizeof loose_zones / sizeof *loose_zones)]);
    if (below(4) == 0) k = add_white(day, k);
    if (below(12) == 0) k -= (int)below((uint64_t)k);   // cut short
    return k;
}

int main(int argc, char **argv) {
    uint64_t rounds = argc > 1 ? strtoull(argv[1], 0, 10) : 200000;
    state = argc > 2 ? strtoull(argv[2], 0, 10) * 2654435761u + 1 : 88172645463325252ull;
    long page = sysconf(_SC_PAGESIZE);
    uint8_t *room = mmap(0, (size_t)(4 * page), PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    uint8_t *edge = room + 3 * page;
    if (room == MAP_FAILED || mprotect(edge, (size_t)page, PROT_NONE)) return 2;
    static uint8_t text[MOST + 64], want[8 * MOST + 64], other[MOST + 64];
    uint64_t dates = 0, escapes = 0, hits = 0, misses = 0;
    /* Deterministic edge cases placed at the guard page (surrogates, year/tz boundaries, truncated fractions). */
    static const char *const edge_unesc[] = {
        "\\ud83d\\ude00", "\\ud800\\udc00", "\\udbff\\udfff",
        "\\ude00\\ude00", "\\udc00\\udc00", "\\udfff\\udc00",
        "\\ud83d\\xde00", "\\ud83d\\Ude00", "\\ud83d\\nde00", "\\ud83d\\\\de00",
        "\\ud83d\\ud83d", "\\ud83d\\udbff", "\\ud83d\\ue000", "\\ud83d\\u0041",
        "\\ud83d\\u123", "\\ud83d\\u", "\\ud83d\\", "\\ud83d", "\\ude00"
    };
    for (size_t i = 0; i < sizeof edge_unesc / sizeof *edge_unesc; i++) {
        uint64_t n = strlen(edge_unesc[i]);
        uint8_t *p = edge - n;
        memcpy(p, edge_unesc[i], n);
        arena_used = 0;
        STR made = {0, 0};
        int64_t status = json_unescape(p, n, &made);
        int64_t length = ref_unescape(p, n, want);
        name = "json_unescape_edge";
        if (length < 0) {
            SAME("malformed", NOT_MINE, status);
        } else if (status == 0) {
            SAME("length", length, made.n);
            SAME("bytes", 0, length ? memcmp(want, made.p, (size_t)length) : 0);
        } else {
            int half = 0;
            for (uint64_t j = 0; j + 3 < n; j++) half |= p[j] == '\\' && p[j + 1] == 'u' && (p[j + 2] | 32) == 'd';
            if (!half) SAME("status", 0, status);
        }
    }
    static const char *const edge_dates[] = {
        "9999-01-01T00:00:00Z", "+9999-01-01T00:00:00Z", "+10000-01-01T00:00:00Z",
        "+99999999999999999999-01-01T00:00:00Z",
        "9999-12-31T23:59:59-00:01", "9999-12-31T23:59:59-00:00", "9999-12-30T23:59:59-00:01",
        "0000-01-01T00:00:00+00:01", "0000-01-01T00:00:00+00:00", "0000-01-02T00:00:00+00:01",
        "2026-01-02T03:04:05", "2026-01-02T03:04:05.", "2026-01-02T03:04:05.5", "2026-01-02T03:04:05.Z",
        "2026-01-02T03:04:05+01:a0", "2026-01-02T03:04:05+01:/0", "2026-01-02T03:04:05+01:90",
        "6579-08-24T2 :36:08Z", "203 -07-16T01:02:03Z", "2026 - 1 - 2T3 : 4 : 5Z",
        "1999-01-15T20:48:58-23 59", "1999-01-15T20:48:58-23 : : 59"
    };
    for (size_t i = 0; i < sizeof edge_dates / sizeof *edge_dates; i++) {
        uint64_t n = strlen(edge_dates[i]);
        uint8_t *p = edge - n;
        memcpy(p, edge_dates[i], n);
        int64_t sec = 0;
        uint32_t nanos = 0;
        DATE date = {0, 0, 0};
        int64_t length = ref_date(p, n, &sec, &nanos, want);
        int64_t status = date_read(p, n, &date);
        name = "date_read_edge";
        SAME("status", length < 0 ? NOT_MINE : 0, status);
        if (status == 0) {
            SAME("seconds", sec, date.sec);
            SAME("nanoseconds", nanos, date.ns);
            name = "out_date_edge"; LEN = 0; out_date(&date);
            SAME("length", length, LEN);
            SAME("bytes", 0, memcmp(want, OUT, (size_t)length));
        }
    }
    for (uint64_t round = 0; round < rounds; round++) {
        uint64_t n = make(text), m = n;
        uint8_t *p = edge - n;
        memcpy(p, text, n);
        name = "k_plain"; SAME("count", ref_plain(p, n), k_plain(p, n));
        name = "k_ascii"; SAME("count", ref_ascii(p, n), k_ascii(p, n));
        name = "k_line"; SAME("count", ref_line(p, n), k_line(p, n));
        name = "k_utf8"; SAME("verdict", ref_utf8(p, n), k_utf8(p, n));

        memcpy(other, text, n);
        if (n && below(2)) other[below(n)] ^= (uint8_t)(1u << below(8));
        if (below(3) == 0) m = below(n + 1);
        STR a = {p, n}, b = {other, m};
        int64_t order = k_compare(&a, &b);
        name = "k_compare"; SAME("less", ref_less(p, n, other, m), order < 0);
        SAME("more", ref_less(other, m, p, n), order > 0);
        if (n == m) {
            name = "k_equal";
            SAME("verdict", !memcmp(p, other, n), k_equal(p, other, n));
        }

#if defined(__aarch64__)   /* x86-64 has no find.S yet */
        if (n) {   // a part of it in small letters, as it is, or with one byte changed, or too long
            m = below(3) ? 1 + below(6) : 1 + below(n);
            uint64_t at = m < n ? below(n - m + 1) : 0;
            for (uint64_t i = 0; i < m; i++) other[i] = at + i < n ? p[at + i] : 'x';
            if (below(2)) other[below(m)] ^= (uint8_t)(1u << below(8));
            for (uint64_t i = 0; i < m; i++) other[i] += other[i] >= 'A' && other[i] <= 'Z' ? 32 : 0;
            uint64_t has = ref_has(p, n, other, m);
            name = "k_has"; SAME("verdict", has, k_has(p, n, other, m));
            has ? hits++ : misses++;
        }
#endif

        name = "out_quoted"; LEN = 0; out_quoted(p, n);
        int64_t length = ref_quoted(p, n, want);
        SAME("length", length, LEN);
        SAME("bytes", 0, memcmp(want, OUT, (size_t)length));

        if (ref_utf8(p, n)) {
            arena_used = 0;
            STR made = {0, 0};
            int64_t status = json_unescape(p, n, &made);
            length = ref_unescape(p, n, want);
            name = "json_unescape";
            if (length < 0) {
                SAME("malformed", NOT_MINE, status);
            } else if (status == 0) {
                escapes++;
                SAME("length", length, made.n);
                SAME("bytes", 0, length ? memcmp(want, made.p, (size_t)length) : 0);
            } else {   // it may refuse surrogates that stand alone, and nothing else
                int half = 0;
                for (uint64_t i = 0; i + 3 < n; i++) half |= p[i] == '\\' && p[i + 1] == 'u' && (p[i + 2] | 32) == 'd';
                if (!half) SAME("status", 0, status);
            }
        }

        char day[128], number[32];
        n = (uint64_t)(below(2) ? make_date(day, sizeof day) : make_loose_date(day)), p = edge - n;
        memcpy(p, day, n);
        int64_t sec = 0;
        uint32_t nanos = 0;
        DATE date = {0, 0, 0};
        length = ref_date(p, n, &sec, &nanos, want);
        int64_t status = date_read(p, n, &date);
        name = "date_read";
        SAME("status", length < 0 ? NOT_MINE : 0, status);
        if (status == 0) {
            dates++;
            SAME("seconds", sec, date.sec);
            SAME("nanoseconds", nanos, date.ns);
            name = "out_date"; LEN = 0; out_date(&date);
            SAME("length", length, LEN);
            SAME("bytes", 0, memcmp(want, OUT, (size_t)length));
        }
        int64_t value = (int64_t)(next() >> below(64)) * (below(2) ? 1 : -1);
        int k = snprintf(number, sizeof number, "%lld", (long long)value);
        name = "out_i64"; LEN = 0; out_i64(value);
        SAME("length", k, LEN);
        SAME("bytes", 0, memcmp(number, OUT, (size_t)k));
        k = snprintf(number, sizeof number, "%llu", (unsigned long long)value);
        name = "out_u64"; LEN = 0; out_u64((uint64_t)value);
        SAME("length", k, LEN);
        SAME("bytes", 0, memcmp(number, OUT, (size_t)k));
    }
    printf("%llu rounds equal, %llu texts unescaped, %llu dates read\n", (unsigned long long)rounds, (unsigned long long)escapes,
           (unsigned long long)dates);
#if defined(__aarch64__)
    printf("%llu parts found, %llu not\n", (unsigned long long)hits, (unsigned long long)misses);
    if (hits < rounds / 4 || misses < rounds / 8) return 1;
#endif
    return escapes < rounds / 20 || dates < rounds / 4;   // a run in which the kernels refused all is no run
}
