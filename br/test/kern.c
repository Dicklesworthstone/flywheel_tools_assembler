/* br/test/kern.c: exhaustive differential tests for kern.S and text.S with guard pages. */
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include "../include/api.h"

/* ---- Test runtime shims for arena_alloc and out_bytes ---- */
static uint8_t *g_arena_base;
static size_t g_arena_pos;
static size_t g_arena_cap;

static uint8_t g_out[65536];
static size_t g_out_len;

static void arena_reset(void) { g_arena_pos = 0; }
static void out_reset(void) { g_out_len = 0; }

void *arena_alloc(uint64_t size) {
    uint64_t n = (size + 15ULL) & ~15ULL;
    if (g_arena_pos + n > g_arena_cap) {
        fprintf(stderr, "test arena exhausted\n");
        abort();
    }
    void *p = g_arena_base + g_arena_pos;
    memset(p, 0, n);
    g_arena_pos += n;
    return p;
}

void out_bytes(const void *p, uint64_t n) {
    if (g_out_len + n > sizeof(g_out)) {
        fprintf(stderr, "test out buffer exhausted\n");
        abort();
    }
    if (n) memcpy(g_out + g_out_len, p, n);
    g_out_len += n;
}

/* ---- Guard-page buffers: [PROT_NONE][RW][PROT_NONE] ---- */
typedef struct {
    uint8_t *rw;
    size_t pagesz;
} GuardBuf;

static GuardBuf guard_new(void) {
    size_t ps = (size_t)sysconf(_SC_PAGESIZE);
    uint8_t *m = mmap(NULL, 3 * ps, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (m == MAP_FAILED) { perror("mmap"); exit(2); }
    if (mprotect(m + ps, ps, PROT_READ | PROT_WRITE) != 0) { perror("mprotect"); exit(2); }
    GuardBuf g = { m + ps, ps };
    return g;
}

/* Place data at right edge (touching trailing guard page) or left edge + align. */
static uint8_t *guard_place(GuardBuf g, const uint8_t *src, size_t n, int at_end, size_t align) {
    uint8_t *dst = at_end ? (g.rw + g.pagesz - n) : (g.rw + (align & 63));
    if (n) memcpy(dst, src, n);
    return dst;
}

/* ---- Deterministic PRNG (xoshiro256**) ---- */
static uint64_t rng_s[4] = {
    0x243f6a8885a308d3ULL, 0x13198a2e03707344ULL,
    0xa4093822299f31d0ULL, 0x082efa98ec4e6c89ULL
};
static uint64_t rotl64(uint64_t x, int k) { return (x << k) | (x >> (64 - k)); }
static uint64_t rng_u64(void) {
    uint64_t r = rotl64(rng_s[1] * 5, 7) * 9;
    uint64_t t = rng_s[1] << 17;
    rng_s[2] ^= rng_s[0]; rng_s[3] ^= rng_s[1]; rng_s[1] ^= rng_s[2]; rng_s[0] ^= rng_s[3];
    rng_s[2] ^= t; rng_s[3] = rotl64(rng_s[3], 45);
    return r;
}

/* ---- Plain C twins ---- */
static uint64_t ref_plain(const uint8_t *p, uint64_t n) {
    for (uint64_t i = 0; i < n; i++) {
        if (p[i] < 32 || p[i] == 34 || p[i] == 92) return i;
    }
    return n;
}

static uint64_t ref_ascii(const uint8_t *p, uint64_t n) {
    for (uint64_t i = 0; i < n; i++) {
        if (p[i] >= 128) return i;
    }
    return n;
}

static uint64_t ref_line(const uint8_t *p, uint64_t n) {
    for (uint64_t i = 0; i < n; i++) {
        if (p[i] == 10) return i;
    }
    return n;
}

static uint64_t ref_utf8(const uint8_t *p, uint64_t n) {
    uint8_t left = 0, lo = 128, hi = 191;
    for (uint64_t i = 0; i < n; i++) {
        uint8_t b = p[i];
        if (left > 0) {
            if (b < lo || b > hi) return 0;
            left--; lo = 128; hi = 191;
        } else if (b < 128) {
            lo = 128; hi = 191;
        } else if (b >= 194 && b <= 223) {
            left = 1; lo = 128; hi = 191;
        } else if (b >= 224 && b <= 239) {
            left = 2; lo = (b == 224) ? 160 : 128; hi = (b == 237) ? 159 : 191;
        } else if (b >= 240 && b <= 244) {
            left = 3; lo = (b == 240) ? 144 : 128; hi = (b == 244) ? 143 : 191;
        } else {
            return 0;
        }
    }
    return left == 0 ? 1 : 0;
}

static uint64_t ref_equal(const uint8_t *p, const uint8_t *q, uint64_t n) {
    for (uint64_t i = 0; i < n; i++) if (p[i] != q[i]) return 0;
    return 1;
}

static int64_t ref_compare(const STR *a, const STR *b) {
    uint64_t m = a->n < b->n ? a->n : b->n;
    for (uint64_t i = 0; i < m; i++) {
        if (a->p[i] != b->p[i]) return (int64_t)a->p[i] - (int64_t)b->p[i];
    }
    if (a->n < b->n) return -1;
    if (a->n > b->n) return 1;
    return 0;
}

static uint64_t wymix(uint64_t a, uint64_t b) {
    unsigned __int128 r = (unsigned __int128)a * (unsigned __int128)b;
    return (uint64_t)r ^ (uint64_t)(r >> 64);
}

static uint32_t ref_hash(const uint8_t *p, uint64_t n) {
    const uint64_t K1 = 0x9E3779B97F4A7C15ULL;
    const uint64_t K2 = 0xBF58476D1CE4E5B9ULL;
    const uint64_t K3 = 0x94D049BB133111EBULL;
    uint64_t h = n ^ K1;
    if (n >= 8) {
        uint64_t last = n - 8, i = 0;
        for (;;) {
            uint64_t w;
            memcpy(&w, p + i, 8);
            h = wymix(h ^ w, K2);
            if (i == last) break;
            i += 8;
            if (i > last) i = last;
        }
    } else if (n >= 4) {
        uint32_t lo, hi;
        memcpy(&lo, p, 4);
        memcpy(&hi, p + n - 4, 4);
        h = wymix(h ^ ((uint64_t)lo | ((uint64_t)hi << 32)), K2);
    } else if (n > 0) {
        uint64_t v = (uint64_t)p[0] | ((uint64_t)p[n >> 1] << 8) | ((uint64_t)p[n - 1] << 16);
        h = wymix(h ^ v, K2);
    }
    h = wymix(h ^ n, K3);
    return (uint32_t)(h ^ (h >> 32));
}

static size_t ref_quoted(const uint8_t *p, uint64_t n, uint8_t *dst) {
    static const char hx[] = "0123456789abcdef";
    size_t k = 0;
    dst[k++] = '"';
    for (uint64_t i = 0; i < n; i++) {
        uint8_t b = p[i];
        if (b == '"' || b == '\\') { dst[k++] = '\\'; dst[k++] = b; }
        else if (b >= 32) { dst[k++] = b; }
        else if (b == 8) { dst[k++] = '\\'; dst[k++] = 'b'; }
        else if (b == 9) { dst[k++] = '\\'; dst[k++] = 't'; }
        else if (b == 10) { dst[k++] = '\\'; dst[k++] = 'n'; }
        else if (b == 12) { dst[k++] = '\\'; dst[k++] = 'f'; }
        else if (b == 13) { dst[k++] = '\\'; dst[k++] = 'r'; }
        else {
            dst[k++] = '\\'; dst[k++] = 'u'; dst[k++] = '0'; dst[k++] = '0';
            dst[k++] = (uint8_t)('0' + (b >> 4));
            dst[k++] = (uint8_t)hx[b & 0xf];
        }
    }
    dst[k++] = '"';
    return k;
}

static int ref_hex4(const uint8_t *p, uint32_t *out) {
    uint32_t v = 0;
    for (int i = 0; i < 4; i++) {
        uint8_t b = p[i];
        uint32_t d;
        if (b >= '0' && b <= '9') d = b - '0';
        else if (b >= 'a' && b <= 'f') d = b - 'a' + 10;
        else if (b >= 'A' && b <= 'F') d = b - 'A' + 10;
        else return -1;
        v = (v << 4) | d;
    }
    *out = v;
    return 0;
}

static void ref_push_utf8(uint8_t *dst, size_t *k, uint32_t cp) {
    if (cp < 0x80) {
        dst[(*k)++] = (uint8_t)cp;
    } else if (cp < 0x800) {
        dst[(*k)++] = (uint8_t)(0xC0 | (cp >> 6));
        dst[(*k)++] = (uint8_t)(0x80 | (cp & 0x3F));
    } else if (cp < 0x10000) {
        dst[(*k)++] = (uint8_t)(0xE0 | (cp >> 12));
        dst[(*k)++] = (uint8_t)(0x80 | ((cp >> 6) & 0x3F));
        dst[(*k)++] = (uint8_t)(0x80 | (cp & 0x3F));
    } else {
        dst[(*k)++] = (uint8_t)(0xF0 | (cp >> 18));
        dst[(*k)++] = (uint8_t)(0x80 | ((cp >> 12) & 0x3F));
        dst[(*k)++] = (uint8_t)(0x80 | ((cp >> 6) & 0x3F));
        dst[(*k)++] = (uint8_t)(0x80 | (cp & 0x3F));
    }
}

static int64_t ref_json_unescape(const uint8_t *p, uint64_t n, uint8_t *dst, size_t *out_len) {
    size_t k = 0;
    uint64_t i = 0;
    while (i < n) {
        uint8_t b = p[i++];
        if (b < 32 || b == '"') return NOT_MINE;
        if (b != '\\') { dst[k++] = b; continue; }
        if (i >= n) return NOT_MINE;
        uint8_t e = p[i++];
        switch (e) {
            case '"': case '\\': case '/': dst[k++] = e; break;
            case 'b': dst[k++] = 8; break;
            case 'f': dst[k++] = 12; break;
            case 'n': dst[k++] = 10; break;
            case 'r': dst[k++] = 13; break;
            case 't': dst[k++] = 9; break;
            case 'u': {
                if (n - i < 4) return NOT_MINE;
                uint32_t c;
                if (ref_hex4(p + i, &c) != 0) return NOT_MINE;
                i += 4;
                if (c >= 0xDC00 && c <= 0xDFFF) return NOT_MINE;
                if (c >= 0xD800 && c <= 0xDBFF) {
                    if (n - i < 6 || p[i] != '\\' || p[i + 1] != 'u') return NOT_MINE;
                    uint32_t lo;
                    if (ref_hex4(p + i + 2, &lo) != 0) return NOT_MINE;
                    if (lo < 0xDC00 || lo > 0xDFFF) return NOT_MINE;
                    i += 6;
                    uint32_t cp = 0x10000 + ((c - 0xD800) << 10) + (lo - 0xDC00);
                    ref_push_utf8(dst, &k, cp);
                } else {
                    ref_push_utf8(dst, &k, c);
                }
                break;
            }
            default: return NOT_MINE;
        }
    }
    *out_len = k;
    return 0;
}

static size_t ref_white_at(const uint8_t *p, size_t n) {
    if (n == 0) return 0;
    uint8_t a = p[0], b = n > 1 ? p[1] : 0, c = n > 2 ? p[2] : 0;
    if ((a >= 9 && a <= 13) || a == 32) return 1;
    if (a == 194 && (b == 133 || b == 160)) return 2;
    if ((a == 225 && b == 154 && c == 128) ||
        (a == 226 && b == 128 && ((c >= 128 && c <= 138) || (c >= 168 && c <= 169) || c == 175)) ||
        (a == 226 && b == 129 && c == 159) ||
        (a == 227 && b == 128 && c == 128)) return 3;
    return 0;
}

static void ref_skip_ws(const uint8_t **p, size_t *n) {
    while (*n > 0) {
        size_t w = ref_white_at(*p, *n);
        if (w == 0) break;
        *p += w; *n -= w;
    }
}

static int ref_is_leap(uint32_t y) { return (y % 4 == 0) && (y % 100 != 0 || y % 400 == 0); }
static uint32_t ref_days_in(uint32_t y, uint32_t m) {
    static const uint8_t md[13] = {0,31,28,31,30,31,30,31,31,30,31,30,31};
    if (m == 2 && ref_is_leap(y)) return 29;
    return md[m];
}
static int64_t ref_days_to(uint32_t y, uint32_t m, uint32_t d) {
    int64_t my = m < 3 ? (int64_t)y + 399 : (int64_t)y + 400;
    return my * 365 + my / 4 - my / 100 + my / 400 + (153 * ((int64_t)(m + 9) % 12) + 2) / 5 + (d - 1);
}

static int64_t ref_date_read(const uint8_t *p, uint64_t n64, DATE *out) {
    size_t n = (size_t)n64;
    ref_skip_ws(&p, &n);
    if (n == 0) return NOT_MINE;
    uint8_t sign = p[0];
    if (sign == '+' || sign == '-') { p++; n--; }
    uint64_t y = 0; size_t ylen = 0;
    while (n > 0 && p[0] >= '0' && p[0] <= '9') {
        if (y <= 9999) y = y * 10 + (p[0] - '0');
        p++; n--; ylen++;
    }
    if (sign == '+') { if (ylen == 0 || y > 9999) return NOT_MINE; }
    else if (sign == '-') { if (ylen == 0 || y != 0) return NOT_MINE; }
    else { if (ylen < 1 || ylen > 4 || y > 9999) return NOT_MINE; }
    ref_skip_ws(&p, &n);
    if (n == 0 || p[0] != '-') return NOT_MINE;
    p++; n--;
    ref_skip_ws(&p, &n);
    uint32_t mo = 0; size_t mlen = 0;
    while (n > 0 && p[0] >= '0' && p[0] <= '9') { if (mlen < 2) mo = mo * 10 + (p[0] - '0'); p++; n--; mlen++; }
    if (mlen < 1 || mlen > 2 || mo < 1 || mo > 12) return NOT_MINE;
    ref_skip_ws(&p, &n);
    if (n == 0 || p[0] != '-') return NOT_MINE;
    p++; n--;
    ref_skip_ws(&p, &n);
    uint32_t da = 0; size_t dlen = 0;
    while (n > 0 && p[0] >= '0' && p[0] <= '9') { if (dlen < 2) da = da * 10 + (p[0] - '0'); p++; n--; dlen++; }
    if (dlen < 1 || dlen > 2 || da < 1 || da > ref_days_in((uint32_t)y, mo)) return NOT_MINE;
    if (n == 0 || !(p[0] == 'T' || p[0] == 't' || p[0] == ' ')) return NOT_MINE;
    p++; n--;
    ref_skip_ws(&p, &n);
    uint32_t hr = 0; size_t hlen = 0;
    while (n > 0 && p[0] >= '0' && p[0] <= '9') { if (hlen < 2) hr = hr * 10 + (p[0] - '0'); p++; n--; hlen++; }
    if (hlen < 1 || hlen > 2 || hr > 23) return NOT_MINE;
    ref_skip_ws(&p, &n);
    if (n == 0 || p[0] != ':') return NOT_MINE;
    p++; n--;
    ref_skip_ws(&p, &n);
    uint32_t mi = 0; size_t milen = 0;
    while (n > 0 && p[0] >= '0' && p[0] <= '9') { if (milen < 2) mi = mi * 10 + (p[0] - '0'); p++; n--; milen++; }
    if (milen < 1 || milen > 2 || mi > 59) return NOT_MINE;
    ref_skip_ws(&p, &n);
    if (n == 0 || p[0] != ':') return NOT_MINE;
    p++; n--;
    ref_skip_ws(&p, &n);
    uint32_t se = 0; size_t selen = 0;
    while (n > 0 && p[0] >= '0' && p[0] <= '9') { if (selen < 2) se = se * 10 + (p[0] - '0'); p++; n--; selen++; }
    if (selen < 1 || selen > 2 || se > 60) return NOT_MINE;
    uint32_t nanos = 0;
    if (n >= 2 && p[0] == '.' && p[1] >= '0' && p[1] <= '9') {
        p++; n--;
        uint32_t unit = 100000000U;
        while (n > 0 && p[0] >= '0' && p[0] <= '9') {
            nanos += (uint32_t)(p[0] - '0') * unit;
            unit /= 10;
            p++; n--;
        }
    }
    ref_skip_ws(&p, &n);
    if (n == 0) return NOT_MINE;
    uint32_t local = hr * 60 + mi;
    uint32_t mins = 0;
    if (p[0] == 'Z' || p[0] == 'z') {
        p++; n--;
        ref_skip_ws(&p, &n);
        if (n != 0) return NOT_MINE;
        mins = 1440 + local;
    } else if (n >= 3 && (p[0] | 32) == 'u' && (p[1] | 32) == 't' && (p[2] | 32) == 'c') {
        p += 3; n -= 3;
        ref_skip_ws(&p, &n);
        if (n != 0) return NOT_MINE;
        mins = 1440 + local;
    } else {
        int is_plus = 0;
        if (p[0] == '+') { is_plus = 1; p++; n--; }
        else if (p[0] == '-') { p++; n--; }
        else if (n >= 3 && p[0] == 226 && p[1] == 136 && p[2] == 146) { p += 3; n -= 3; }
        else return NOT_MINE;
        if (n < 2 || p[0] < '0' || p[0] > '9' || p[1] < '0' || p[1] > '9') return NOT_MINE;
        uint32_t oh = (uint32_t)(p[0] - '0') * 10 + (uint32_t)(p[1] - '0');
        if (oh > 23) return NOT_MINE;
        p += 2; n -= 2;
        for (;;) {
            ref_skip_ws(&p, &n);
            if (n > 0 && p[0] == ':') { p++; n--; continue; }
            break;
        }
        if (n < 2 || p[0] < '0' || p[0] > '9' || p[1] < '0' || p[1] > '9') return NOT_MINE;
        uint32_t om = (uint32_t)(p[0] - '0') * 10 + (uint32_t)(p[1] - '0');
        if (om > 59) return NOT_MINE;
        p += 2; n -= 2;
        ref_skip_ws(&p, &n);
        if (n != 0) return NOT_MINE;
        uint32_t off = oh * 60 + om;
        mins = is_plus ? (1440 + local - off) : (1440 + local + off);
    }
    uint32_t shift = mins / 1440;
    if ((shift == 0 && y == 0 && mo == 1 && da == 1) ||
        (shift == 2 && y == 9999 && mo == 12 && da == 31)) return NOT_MINE;
    int64_t days = ref_days_to((uint32_t)y, mo, da);
    int64_t total = (days - 1) * 86400LL + (int64_t)mins * 60LL + (se == 60 ? 59 : (int64_t)se);
    out->sec = total - 865565LL * 86400LL;
    out->ns = se == 60 ? (1000000000U + nanos) : nanos;
    out->zero = 0;
    return 0;
}

static size_t ref_out_date(const DATE *d, char *buf) {
    uint64_t t = (uint64_t)(d->sec + 865565LL * 86400LL);
    uint64_t days = t / 86400;
    uint32_t tod = (uint32_t)(t % 86400);
    uint64_t era = days / 146097;
    uint64_t doe = days % 146097;
    uint64_t yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    uint64_t y = yoe + era * 400;
    uint64_t doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    uint64_t mp = (5 * doy + 2) / 153;
    uint32_t day = (uint32_t)(doy - (153 * mp + 2) / 5 + 1);
    uint32_t month = (uint32_t)(mp < 10 ? mp + 3 : mp - 9);
    uint32_t year = (uint32_t)(y - 400 + (month <= 2 ? 1 : 0));
    uint32_t hour = tod / 3600;
    uint32_t min = (tod % 3600) / 60;
    uint32_t sec = tod % 60;
    uint32_t frac = d->ns;
    if (frac >= 1000000000U) { frac -= 1000000000U; sec++; }
    int len;
    if (frac == 0) {
        len = snprintf(buf, 32, "%04u-%02u-%02uT%02u:%02u:%02uZ", year, month, day, hour, min, sec);
    } else if (frac % 1000000U == 0) {
        len = snprintf(buf, 32, "%04u-%02u-%02uT%02u:%02u:%02u.%03uZ", year, month, day, hour, min, sec, frac / 1000000U);
    } else if (frac % 1000U == 0) {
        len = snprintf(buf, 32, "%04u-%02u-%02uT%02u:%02u:%02u.%06uZ", year, month, day, hour, min, sec, frac / 1000U);
    } else {
        len = snprintf(buf, 32, "%04u-%02u-%02uT%02u:%02u:%02u.%09uZ", year, month, day, hour, min, sec, frac);
    }
    return (size_t)len;
}

/* ---- Generators ---- */
static size_t gen_valid_utf8(uint8_t *buf, size_t target) {
    size_t k = 0;
    while (k < target) {
        uint64_t r = rng_u64();
        int cls = (int)(r & 7);
        size_t rem = target - k;
        if (cls < 3 || rem == 1) {
            buf[k++] = (uint8_t)((r >> 8) & 0x7F);
        } else if (cls < 5 || rem == 2) {
            uint32_t cp = 0x80 + (uint32_t)((r >> 8) % (0x800 - 0x80));
            ref_push_utf8(buf, &k, cp);
        } else if (cls < 7 || rem == 3) {
            uint32_t cp = 0x800 + (uint32_t)((r >> 8) % (0x10000 - 0x800 - 0x800));
            if (cp >= 0xD800) cp += 0x800;
            ref_push_utf8(buf, &k, cp);
        } else {
            uint32_t cp = 0x10000 + (uint32_t)((r >> 8) % (0x110000 - 0x10000));
            ref_push_utf8(buf, &k, cp);
        }
    }
    return k;
}

static size_t gen_json_inside(uint8_t *buf, size_t maxn) {
    static const char hx[] = "0123456789abcdefABCDEF";
    static const char sh[] = "\"\\/bfnrt";
    size_t k = 0;
    while (k < maxn) {
        uint64_t r = rng_u64();
        int m = (int)(r & 15);
        if (m < 10) {
            uint8_t b = (uint8_t)(32 + ((r >> 8) % 95));
            if (b == '"' || b == '\\') b = 'x';
            buf[k++] = b;
        } else if (m < 12 && k + 2 <= maxn) {
            buf[k++] = '\\';
            buf[k++] = (uint8_t)sh[(r >> 8) & 7];
        } else if (m == 12 && k + 6 <= maxn) {
            uint32_t cp = (uint32_t)((r >> 8) & 0xFFFF);
            if (cp >= 0xD800 && cp <= 0xDFFF) cp ^= 0x4000;
            buf[k++] = '\\'; buf[k++] = 'u';
            buf[k++] = (uint8_t)hx[(cp >> 12) & 15];
            buf[k++] = (uint8_t)hx[(cp >> 8) & 15];
            buf[k++] = (uint8_t)hx[(cp >> 4) & 15];
            buf[k++] = (uint8_t)hx[cp & 15];
        } else if (m == 13 && k + 12 <= maxn) {
            uint32_t hi = 0xD800 + (uint32_t)((r >> 8) & 0x3FF);
            uint32_t lo = 0xDC00 + (uint32_t)((r >> 20) & 0x3FF);
            buf[k++] = '\\'; buf[k++] = 'u';
            buf[k++] = (uint8_t)hx[(hi >> 12) & 15]; buf[k++] = (uint8_t)hx[(hi >> 8) & 15];
            buf[k++] = (uint8_t)hx[(hi >> 4) & 15];  buf[k++] = (uint8_t)hx[hi & 15];
            buf[k++] = '\\'; buf[k++] = 'u';
            buf[k++] = (uint8_t)hx[(lo >> 12) & 15]; buf[k++] = (uint8_t)hx[(lo >> 8) & 15];
            buf[k++] = (uint8_t)hx[(lo >> 4) & 15];  buf[k++] = (uint8_t)hx[lo & 15];
        } else {
            /* Inject random / possibly malformed byte or escape */
            buf[k++] = (uint8_t)(r >> 8);
        }
    }
    return k;
}

static void fail(const char *what, int iter) {
    fprintf(stderr, "FAIL %s at iter %d\n", what, iter);
    exit(1);
}

int main(void) {
    g_arena_cap = 64 * 1024 * 1024;
    g_arena_base = mmap(NULL, g_arena_cap, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (g_arena_base == MAP_FAILED) { perror("mmap arena"); return 2; }

    GuardBuf g1 = guard_new();
    GuardBuf g2 = guard_new();
    uint8_t raw1[320], raw2[320], refbuf[2048];
    const int N = 100000;

    /* 1. Random 100,000 inputs of length 0..300 at every alignment + trailing guard page */
    for (int it = 0; it < N; it++) {
        size_t n = (size_t)(rng_u64() % 301);
        int at_end = it & 1;
        size_t align = (size_t)(it & 63);
        int mode = it % 5;

        if (mode == 0) {
            /* Printable ASCII with rare stop chars so vector loops run far */
            for (size_t i = 0; i < n; i++) {
                uint64_t r = rng_u64();
                raw1[i] = (uint8_t)(33 + (r % 93));
                if (raw1[i] == '"' || raw1[i] == '\\') raw1[i] = 'a';
            }
            if (n > 0 && (rng_u64() & 1)) {
                size_t pos = (size_t)(rng_u64() % n);
                static const uint8_t stops[] = {0, 1, 8, 9, 10, 12, 13, 31, 34, 92, 128, 255};
                raw1[pos] = stops[rng_u64() % sizeof(stops)];
            }
        } else if (mode == 1) {
            /* Full random bytes */
            for (size_t i = 0; i < n; i++) raw1[i] = (uint8_t)rng_u64();
        } else if (mode == 2) {
            /* Valid UTF-8 */
            n = gen_valid_utf8(raw1, n);
        } else if (mode == 3) {
            /* Valid UTF-8 with 1 random mutation or truncation */
            n = gen_valid_utf8(raw1, n);
            if (n > 0) {
                uint64_t r = rng_u64();
                if ((r & 3) == 0) n--; /* truncate */
                else raw1[r % n] = (uint8_t)(r >> 16);
            }
        } else {
            /* JSON string interior */
            n = gen_json_inside(raw1, n);
        }

        uint8_t *p = guard_place(g1, raw1, n, at_end, align);

        /* k_plain */
        if (k_plain(p, n) != ref_plain(raw1, n)) fail("k_plain", it);
        /* k_ascii */
        if (k_ascii(p, n) != ref_ascii(raw1, n)) fail("k_ascii", it);
        /* k_line */
        if (k_line(p, n) != ref_line(raw1, n)) fail("k_line", it);
        /* k_utf8 */
        if (k_utf8(p, n) != ref_utf8(raw1, n)) fail("k_utf8", it);
        /* k_hash */
        if (k_hash(p, n) != ref_hash(raw1, n)) fail("k_hash", it);

        /* k_equal & k_compare */
        size_t n2 = (rng_u64() & 1) ? n : (size_t)(rng_u64() % 301);
        memcpy(raw2, raw1, n < n2 ? n : n2);
        for (size_t i = n; i < n2; i++) raw2[i] = (uint8_t)rng_u64();
        if (n2 > 0 && (rng_u64() & 1)) {
            size_t pos = (size_t)(rng_u64() % n2);
            raw2[pos] ^= (uint8_t)(1 + (rng_u64() % 255));
        }
        uint8_t *q = guard_place(g2, raw2, n2, !(it & 1), (size_t)((it * 7) & 63));
        if (n == n2) {
            if (k_equal(p, q, n) != ref_equal(raw1, raw2, n)) fail("k_equal", it);
        } else {
            uint64_t m = n < n2 ? n : n2;
            if (k_equal(p, q, m) != ref_equal(raw1, raw2, m)) fail("k_equal_min", it);
        }
        STR sa = { p, n }, sb = { q, n2 };
        int64_t gc = k_compare(&sa, &sb), rc = ref_compare(&sa, &sb);
        if ((gc < 0) != (rc < 0) || (gc > 0) != (rc > 0)) fail("k_compare", it);

        /* out_quoted */
        out_reset();
        out_quoted(p, n);
        size_t rlen = ref_quoted(raw1, n, refbuf);
        if (g_out_len != rlen || (rlen && memcmp(g_out, refbuf, rlen) != 0)) fail("out_quoted", it);

        /* json_unescape */
        arena_reset();
        STR uo = { 0, 0 };
        size_t rulen = 0;
        int64_t gu = json_unescape(p, n, &uo);
        int64_t ru = ref_json_unescape(raw1, n, refbuf, &rulen);
        if (gu != ru) fail("json_unescape status", it);
        if (gu == 0) {
            if (uo.n != rulen || (rulen && memcmp(uo.p, refbuf, rulen) != 0)) fail("json_unescape bytes", it);
        }
    }
    printf("ok    100000 random guarded inputs (k_plain, k_ascii, k_line, k_utf8, k_equal, k_compare, k_hash, out_quoted, json_unescape)\n");

    /* 1b. Deterministic json_unescape edge cases (surrogates, malformed pairs, guard-page placement) */
    static const char *const unesc_edges[] = {
        "\\ud83d\\ude00", "\\ud800\\udc00", "\\udbff\\udfff",
        "\\ude00\\ude00", "\\udc00\\udc00", "\\udfff\\udc00",
        "\\ud83d\\xde00", "\\ud83d\\Ude00", "\\ud83d\\nde00", "\\ud83d\\\\de00",
        "\\ud83d\\ud83d", "\\ud83d\\udbff", "\\ud83d\\ue000", "\\ud83d\\u0041",
        "\\ud83d\\u123", "\\ud83d\\u", "\\ud83d\\", "\\ud83d", "\\ude00",
        "a\\ud83d\\xde00b", "a\\ude00\\udc00b", "\\u0000\\u007f\\u0080\\u07ff\\u0800\\ud7ff\\ue000\\uffff"
    };
    for (size_t i = 0; i < sizeof(unesc_edges)/sizeof(unesc_edges[0]); i++) {
        size_t sl = strlen(unesc_edges[i]);
        uint8_t *p = guard_place(g1, (const uint8_t *)unesc_edges[i], sl, 1, 0);
        arena_reset();
        STR uo = { 0, 0 };
        size_t rulen = 0;
        int64_t gu = json_unescape(p, sl, &uo);
        int64_t ru = ref_json_unescape((const uint8_t *)unesc_edges[i], sl, refbuf, &rulen);
        if (gu != ru) fail("json_unescape_edge_status", (int)i);
        if (gu == 0 && (uo.n != rulen || (rulen && memcmp(uo.p, refbuf, rulen) != 0))) fail("json_unescape_edge_bytes", (int)i);
    }
    printf("ok    %zu deterministic guarded json_unescape surrogate/escape edge cases\n", sizeof(unesc_edges)/sizeof(unesc_edges[0]));

    /* 2. Exhaustive 2-byte UTF-8 pairs + targeted 3/4-byte edge cases at offsets 0..69 */
    for (int a = 0; a < 256; a++) {
        for (int b = 0; b < 256; b++) {
            uint8_t pair[2] = { (uint8_t)a, (uint8_t)b };
            uint8_t *p = guard_place(g1, pair, 2, 1, 0);
            if (k_utf8(p, 2) != ref_utf8(pair, 2)) fail("utf8_2byte", (a << 8) | b);
        }
    }
    static const uint8_t utf8_cases[][6] = {
        {0xC0, 0x80}, {0xC1, 0xBF}, {0xC2, 0x80}, {0xDF, 0xBF},
        {0xE0, 0x80, 0x80}, {0xE0, 0x9F, 0xBF}, {0xE0, 0xA0, 0x80},
        {0xED, 0x9F, 0xBF}, {0xED, 0xA0, 0x80}, {0xED, 0xBF, 0xBF},
        {0xEE, 0x80, 0x80}, {0xEF, 0xBF, 0xBF},
        {0xF0, 0x8F, 0xBF, 0xBF}, {0xF0, 0x90, 0x80, 0x80},
        {0xF4, 0x8F, 0xBF, 0xBF}, {0xF4, 0x90, 0x80, 0x80},
        {0xF5, 0x80, 0x80, 0x80}, {0xFF, 0x80, 0x80, 0x80},
        {0xF0, 0x90, 0x80, 0x80, 0x80}, {0xE2, 0x80, 0x80, 0x80},
        {0xE2, 0x80, 0x41}, {0xF0, 0x90, 0x80, 0x41}, {0xF0, 0x90, 0x41, 0x41},
        {0xC2, 0x80, 0x80}, {0xE2, 0x80}, {0xF0, 0x90, 0x80}, {0xF0, 0xE2, 0x80, 0x80}
    };
    static const uint8_t utf8_lens[] = {
        2,2,2,2, 3,3,3, 3,3,3, 3,3, 4,4, 4,4, 4,4, 5,4, 3,4,4, 3,2,3,4
    };
    for (size_t c = 0; c < sizeof(utf8_lens); c++) {
        for (size_t pad = 0; pad < 72; pad++) {
            for (size_t trail = 0; trail < 3; trail++) {
                size_t len = pad + utf8_lens[c] + trail * 16;
                memset(raw1, 'A', len);
                memcpy(raw1 + pad, utf8_cases[c], utf8_lens[c]);
                uint8_t *p = guard_place(g1, raw1, len, 1, 0);
                if (k_utf8(p, len) != ref_utf8(raw1, len)) fail("utf8_boundary", (int)(c * 1000 + pad));
            }
        }
    }
    printf("ok    UTF-8 exhaustive 2-byte (65536) + boundary placements across 16/32/64B edges\n");

    /* 3. out_u64 & out_i64 */
    static const uint64_t u64_edges[] = {
        0, 1, 9, 10, 99, 100, 999999999ULL, 1000000000ULL,
        (uint64_t)INT64_MAX, (uint64_t)INT64_MAX + 1ULL, UINT64_MAX - 1, UINT64_MAX
    };
    for (size_t i = 0; i < sizeof(u64_edges)/sizeof(u64_edges[0]); i++) {
        char exp[32];
        int el = snprintf(exp, sizeof(exp), "%" PRIu64, u64_edges[i]);
        out_reset(); out_u64(u64_edges[i]);
        if ((int)g_out_len != el || memcmp(g_out, exp, (size_t)el) != 0) fail("out_u64_edge", (int)i);
    }
    static const int64_t i64_edges[] = {
        0, 1, -1, 9, -9, 10, -10, 99, -99, INT64_MAX, INT64_MIN, INT64_MIN + 1
    };
    for (size_t i = 0; i < sizeof(i64_edges)/sizeof(i64_edges[0]); i++) {
        char exp[32];
        int el = snprintf(exp, sizeof(exp), "%" PRId64, i64_edges[i]);
        out_reset(); out_i64(i64_edges[i]);
        if ((int)g_out_len != el || memcmp(g_out, exp, (size_t)el) != 0) fail("out_i64_edge", (int)i);
    }
    for (int it = 0; it < N; it++) {
        uint64_t v = rng_u64();
        if (it % 3 == 0) v %= 1000000ULL;
        char exp[32];
        int el = snprintf(exp, sizeof(exp), "%" PRIu64, v);
        out_reset(); out_u64(v);
        if ((int)g_out_len != el || memcmp(g_out, exp, (size_t)el) != 0) fail("out_u64_rand", it);
        int64_t sv = (int64_t)v;
        el = snprintf(exp, sizeof(exp), "%" PRId64, sv);
        out_reset(); out_i64(sv);
        if ((int)g_out_len != el || memcmp(g_out, exp, (size_t)el) != 0) fail("out_i64_rand", it);
    }
    printf("ok    100000 random + edge out_u64 and out_i64\n");

    /* 4. Dates: exhaustive all 3,652,425 days 0000-01-01..9999-12-31 + 100,000 random/edge dates */
    int64_t prev_sec = -62167219200LL - 86400LL;
    uint64_t day_count = 0;
    for (uint32_t y = 0; y <= 9999; y++) {
        for (uint32_t m = 1; m <= 12; m++) {
            uint32_t dim = ref_days_in(y, m);
            for (uint32_t d = 1; d <= dim; d++) {
                char s[32];
                int sl = snprintf(s, sizeof(s), "%04u-%02u-%02uT00:00:00Z", y, m, d);
                DATE dt;
                if (date_read((const uint8_t *)s, (uint64_t)sl, &dt) != 0) fail("date_all_read", (int)day_count);
                if (dt.sec != prev_sec + 86400LL || dt.ns != 0 || dt.zero != 0) fail("date_all_sec", (int)day_count);
                prev_sec = dt.sec;
                out_reset();
                out_date(&dt);
                if ((int)g_out_len != sl || memcmp(g_out, s, (size_t)sl) != 0) fail("date_all_out", (int)day_count);
                day_count++;
            }
        }
    }
    printf("ok    exhaustive all %" PRIu64 " Gregorian days (0000-01-01..9999-12-31) roundtrip\n", day_count);

    static const char *date_edges[] = {
        "2026-01-02T03:04:05Z", "2026-01-02t03:04:05z", "2026-01-02 03:04:05Z",
        "2026-1-2T3:4:5Z", "2026-01-02  03:04:05  UTC ", " +000002026-01-02T03:04:05Z",
        "-0000-01-01T00:00:00Z", "-0-01-01T00:00:00Z", "-0001-01-01T00:00:00Z",
        "00026-01-02T03:04:05Z", "+10000-01-01T00:00:00Z", "+99999999999999999999-01-01T00:00:00Z",
        "0000-01-01T00:00:00+00:00", "0000-01-01T00:00:00+00:01",
        "0000-01-01T00:30:00+02:00", "0000-01-01T00:30:00-02:00",
        "9999-12-31T23:59:59-00:00", "9999-12-31T23:59:59-00:01",
        "9999-12-31T23:30:00+02:00", "9999-12-31T23:30:00-02:00",
        "2026-01-02T03:04:60Z", "2026-01-02T03:04:60.5Z", "2026-01-02T03:04:60.123456789999Z",
        "2026-01-02T03:04:05.000Z", "2026-01-02T03:04:05.1Z", "2026-01-02T03:04:05.1234Z",
        "2026-01-02T03:04:05.1234567Z", "2026-01-02T03:04:05.Z",
        "2026-01-02T03:04:05+0530", "2026-01-02T03:04:05-0530",
        "2026-01-02T03:04:05\xe2\x88\x92" "05:30", "2026-01-02T03:04:05\xe2\x88\x92" "0530",
        "\xc2\xa0\xe3\x80\x80" "2026-01-02T\xe2\x80\x83" "03:04:05\xc2\x85uTc\xe2\x80\xaf",
        "2026-02-29T00:00:00Z", "2000-02-29T00:00:00Z", "1900-02-29T00:00:00Z",
        "2026-01-02T03:04:05", "2026-01-02T03:04:05.", "2026-01-02T03:04:05.5",
        "2026-01-02T03:04:05+24:00", "2026-01-02T03:04:05+00:60",
        "2026-01-02T03:04:05+01:a0", "2026-01-02T03:04:05+01:/0", "2026-01-02T03:04:05+01:90",
        "9999-01-01T00:00:00Z", "+9999-01-01T00:00:00Z", "9999-12-30T23:59:59-00:01", "0000-01-02T00:00:00+00:01",
        "2026-01-02T03:04:05+5:00", "2026-01-02T03:04:05+05:0", "2026-01-02T03:04:05Z x",
        "", "   ", "2026-01-01T00:15:00+01:00", "2025-12-31T23:45:00-01:00"
    };
    for (size_t i = 0; i < sizeof(date_edges)/sizeof(date_edges[0]); i++) {
        size_t sl = strlen(date_edges[i]);
        uint8_t *p = guard_place(g1, (const uint8_t *)date_edges[i], sl, 1, 0);
        DATE gd = {0,0,0}, rd = {0,0,0};
        int64_t gr = date_read(p, sl, &gd), rr = ref_date_read(p, sl, &rd);
        if (gr != rr) fail("date_edge_status", (int)i);
        if (gr == 0) {
            if (gd.sec != rd.sec || gd.ns != rd.ns || gd.zero != 0) fail("date_edge_val", (int)i);
            char exp[32];
            size_t el = ref_out_date(&rd, exp);
            out_reset(); out_date(&gd);
            if (g_out_len != el || memcmp(g_out, exp, el) != 0) fail("date_edge_out", (int)i);
        }
    }
    static const char *zones[] = {"Z", "z", "UTC", "utc", "+00:00", "-00:00", "+05:30", "-08:00", "+23:59", "-23:59", "+0530", "\xe2\x88\x92" "04:15", "\xe2\x88\x92" "1145", "+24:00", "+00:60", ""};
    static const char *seps[] = {"T", "t", " ", "  ", "T\xc2\xa0", "X"};
    for (int it = 0; it < N; it++) {
        char s[128];
        uint64_t r = rng_u64();
        uint32_t y = (uint32_t)(r % 10002);
        uint32_t m = (uint32_t)((r >> 14) % 14);
        uint32_t d = (uint32_t)((r >> 18) % 33);
        uint32_t hr = (uint32_t)((r >> 24) % 25);
        uint32_t mi = (uint32_t)((r >> 29) % 62);
        uint32_t se = (uint32_t)((r >> 35) % 62);
        const char *sep = seps[(r >> 41) % 6];
        const char *zn = zones[(r >> 44) % 16];
        int frac_kind = (int)((r >> 48) % 5);
        char frac[24] = "";
        if (frac_kind == 1) snprintf(frac, sizeof(frac), ".%u", (uint32_t)(rng_u64() % 10));
        else if (frac_kind == 2) snprintf(frac, sizeof(frac), ".%03u", (uint32_t)(rng_u64() % 1000));
        else if (frac_kind == 3) snprintf(frac, sizeof(frac), ".%09u", (uint32_t)(rng_u64() % 1000000000U));
        else if (frac_kind == 4) snprintf(frac, sizeof(frac), ".%09u%03u", (uint32_t)(rng_u64() % 1000000000U), (uint32_t)(rng_u64() % 1000));
        const char *pre = (it % 7 == 0) ? " \xc2\xa0" : "";
        const char *post = (it % 11 == 0) ? "\xe3\x80\x80\t" : ((it % 23 == 0) ? "!" : "");
        const char *ys = (it % 13 == 0) ? "+" : "";
        int sl = snprintf(s, sizeof(s), "%s%s%u-%u-%u%s%u:%u:%u%s%s%s", pre, ys, y, m, d, sep, hr, mi, se, frac, zn, post);
        uint8_t *p = guard_place(g1, (const uint8_t *)s, (size_t)sl, 1, 0);
        DATE gd = {0,0,0}, rd = {0,0,0};
        int64_t gr = date_read(p, (uint64_t)sl, &gd), rr = ref_date_read(p, (uint64_t)sl, &rd);
        if (gr != rr) {
            fprintf(stderr, "date_rand status mismatch on '%s': got %" PRId64 " ref %" PRId64 "\n", s, gr, rr);
            return 1;
        }
        if (gr == 0) {
            if (gd.sec != rd.sec || gd.ns != rd.ns || gd.zero != 0) {
                fprintf(stderr, "date_rand val mismatch on '%s'\n", s);
                return 1;
            }
            char exp[32];
            size_t el = ref_out_date(&rd, exp);
            out_reset(); out_date(&gd);
            if (g_out_len != el || memcmp(g_out, exp, el) != 0) {
                fprintf(stderr, "date_rand out mismatch on '%s': got '%.*s' exp '%.*s'\n", s, (int)g_out_len, g_out, (int)el, exp);
                return 1;
            }
        }
    }
    printf("ok    100000 random + edge date_read and out_date\n");
    printf("ALL PASS\n");
    return 0;
}
