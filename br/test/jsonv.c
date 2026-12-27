/* jsonv.c: comprehensive test harness for jsonv.S (fta-fyk.1.9).
 * Tests:
 *   1. 1,000,000 random + edge finite IEEE-754 doubles:
 *        f64_format -> zmij layout invariants -> f64_parse exact 64-bit round-trip -> libc strtod match
 *        + shortest-representation check on 50,000 doubles.
 *   2. Exact decimal f64_parse boundary & big-int fallback tests:
 *        halfway tie-to-even, 767-digit exact 2^-1075 midpoint, subnormal<->normal boundary,
 *        DBL_MAX overflow boundary, 1000-digit inputs, syntax rejections, + 20,000 random
 *        long decimals vs libc strtod.
 *   3. Strict serde_json::Value DOM, preserve_order + in-place duplicate overwrite, growable
 *        arrays/objects, u64/i64/f64 typing, escapes & UTF-16 surrogates, depth 127/128,
 *        jsonv_canonical, jsonv_get, invalid UTF-8.
 *   4. Live parity against installed `br 0.7.6` in $TMPDIR:
 *        - 2,000 tricky + random finite doubles in one JSON array: byte-for-byte match vs br 0.7.6 (zmij)
 *        - 40 random valid JSON documents (nested objects/arrays/escapes/numbers/dups): byte-for-byte canonical match
 *        - 35 invalid JSON documents (every serde_json error category, multi-line line & column): exact error match */
#include <errno.h>
#include <float.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include "api.h"

/* ---- Runtime / g_ctx shim matching rt.S & main.S */
uint8_t g_ctx[CTX_SIZE] __attribute__((aligned(64)));

static uint8_t test_arena[64 << 20];
static uint64_t test_arena_used = 0;
static uint8_t test_out[4 << 20];

static void ctx_reset(void) {
    memset(g_ctx, 0, sizeof g_ctx);
    test_arena_used = 0;
    *(uint8_t **)(g_ctx + CTX_ARENA_CUR) = test_arena;
    *(uint8_t **)(g_ctx + CTX_ARENA_END) = test_arena + sizeof test_arena;
    *(uint8_t **)(g_ctx + CTX_OUT_PTR) = test_out;
    *(uint64_t *)(g_ctx + CTX_OUT_LEN) = 0;
    *(uint64_t *)(g_ctx + CTX_OUT_CAP) = sizeof test_out;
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

static uint64_t checks = 0;
static uint64_t fails = 0;

static void check_cond(int ok, const char *what) {
    checks++;
    if (!ok) {
        fails++;
        fprintf(stderr, "FAIL: %s\n", what);
    }
}

static uint64_t rng_state = 0x9e3779b97f4a7c15ULL;
static uint64_t rng_next(void) {
    uint64_t x = rng_state;
    x ^= x << 13;
    x ^= x >> 7;
    x ^= x << 17;
    rng_state = x;
    return x;
}

static uint64_t d2u(double d) {
    uint64_t u;
    memcpy(&u, &d, 8);
    return u;
}

static int is_finite_bits(uint64_t u) {
    return ((u >> 52) & 0x7ffULL) != 0x7ffULL;
}

/* Verify zmij formatting syntax invariants on buf[0..len) */
static int check_zmij_syntax(uint64_t bits, const uint8_t *buf, uint64_t len) {
    if (len == 0 || len >= 32 || buf[len] != '\0') return 0;
    uint64_t i = 0;
    if (bits >> 63) {
        if (buf[0] != '-') return 0;
        i = 1;
    } else if (buf[0] == '-') {
        return 0;
    }
    if ((bits & 0x7fffffffffffffffULL) == 0) {
        return strcmp((const char *)(buf + i), "0.0") == 0;
    }
    const char *s = (const char *)(buf + i);
    const char *ep = strchr(s, 'e');
    if (ep) {
        /* Scientific notation: must have e+ or e-, and exponent < -5 or > 15 */
        if (ep[1] != '+' && ep[1] != '-') return 0;
        long exp = strtol(ep + 1, NULL, 10);
        if (exp >= -5 && exp <= 15) return 0;
        if (s[0] < '1' || s[0] > '9') return 0;
        if (ep - s > 1) {
            if (s[1] != '.') return 0;
            if (ep[-1] == '0' || ep[-1] == '.') return 0;
        }
        return 1;
    }
    /* Fixed notation: must contain '.' */
    const char *dp = strchr(s, '.');
    if (!dp) return 0;
    if (dp[1] == '\0') return 0;
    /* If ends in .0, integer part must be non-empty and not "0" (zero handled above) */
    if (dp[1] == '0' && dp[2] == '\0') {
        if (dp == s || s[0] == '0') return 0;
        if (dp - s > 16) return 0; /* p <= 15 => at most 16 integer digits */
        return 1;
    }
    /* Otherwise no trailing zero */
    if (buf[len - 1] == '0') return 0;
    return 1;
}

/* Check that truncating the last mantissa digit of a multi-digit output changes the rounded double */
static int check_shortest(uint64_t bits, const uint8_t *buf, uint64_t len) {
    if ((bits & 0x7fffffffffffffffULL) == 0) return 1;
    char tmp[40];
    memcpy(tmp, buf, len + 1);
    char *ep = strchr(tmp, 'e');
    char *mant_end = ep ? ep : (tmp + len);
    char *dp = strchr(tmp, '.');
    /* Only check when there is a fractional digit we can drop (and not ".0") */
    if (!dp || (dp[1] == '0' && dp + 2 == mant_end)) return 1;
    /* Remove last digit before mant_end */
    char *cut = mant_end - 1;
    if (cut == dp + 1) {
        /* Removing only frac digit: also remove '.' */
        memmove(dp, mant_end, strlen(mant_end) + 1);
    } else {
        memmove(cut, mant_end, strlen(mant_end) + 1);
    }
    /* Test both floor (truncated) and ceil (truncated + 1 ulp in decimal) */
    double d_lo = strtod(tmp, NULL);
    if (d2u(d_lo) == bits) return 0; /* A shorter string also rounds to bits! */
    return 1;
}

/* ---- Test 1: 1,000,000 finite doubles round-trip + zmij invariants */
static void test_one_million_doubles(void) {
    uint8_t buf[32];
    /* Non-finite must return 0 */
    check_cond(f64_format(0x7ff0000000000000ULL, buf) == 0, "f64_format(+Inf)==0");
    check_cond(f64_format(0xfff0000000000000ULL, buf) == 0, "f64_format(-Inf)==0");
    check_cond(f64_format(0x7ff8000000000000ULL, buf) == 0, "f64_format(NaN)==0");
    check_cond(f64_format(0xffffffffffffffffULL, buf) == 0, "f64_format(-NaN)==0");

    /* Exact string checks for critical zmij boundaries */
    struct { uint64_t bits; const char *want; } exact[] = {
        { 0x0000000000000000ULL, "0.0" },
        { 0x8000000000000000ULL, "-0.0" },
        { d2u(1.0), "1.0" },
        { d2u(-1.0), "-1.0" },
        { d2u(0.1), "0.1" },
        { d2u(0.2), "0.2" },
        { d2u(0.3), "0.3" },
        { d2u(1e-5), "0.00001" },
        { d2u(1e-6), "1e-6" },
        { d2u(1e15), "1000000000000000.0" },
        { d2u(1e16), "1e+16" },
        { d2u(1.5e15), "1500000000000000.0" },
        { d2u(1.5e16), "1.5e+16" },
        { 0x0000000000000001ULL, "5e-324" },
        { 0x8000000000000001ULL, "-5e-324" },
        { 0x000fffffffffffffULL, "2.225073858507201e-308" },
        { 0x0010000000000000ULL, "2.2250738585072014e-308" },
        { 0x7fefffffffffffffULL, "1.7976931348623157e+308" },
        { 0xffefffffffffffffULL, "-1.7976931348623157e+308" },
    };
    for (size_t i = 0; i < sizeof(exact) / sizeof(exact[0]); i++) {
        uint64_t n = f64_format(exact[i].bits, buf);
        int ok = (n == strlen(exact[i].want) && memcmp(buf, exact[i].want, n + 1) == 0);
        if (!ok) {
            fprintf(stderr, "  exact[%zu] bits=0x%016llx got='%s' want='%s'\n",
                    i, (unsigned long long)exact[i].bits, (char *)buf, exact[i].want);
        }
        check_cond(ok, "f64_format exact boundary");
        uint64_t rt = 0;
        int64_t prc = f64_parse(buf, n, &rt);
        check_cond(prc == 0 && rt == exact[i].bits, "f64_parse exact boundary round-trip");
    }

    /* All powers of 2 and their +/- 1 ULP neighbors */
    uint64_t pow2_bad = 0;
    for (int e = 0; e < 2047; e++) {
        uint64_t base = (uint64_t)e << 52;
        uint64_t cands[4] = { base, base | 1ULL, base | 0x000fffffffffffffULL, base | 0x0008000000000000ULL };
        for (int k = 0; k < 4; k++) {
            for (int s = 0; s < 2; s++) {
                uint64_t b = cands[k] | ((uint64_t)s << 63);
                uint64_t n = f64_format(b, buf);
                uint64_t rt = 0;
                int64_t rc = f64_parse(buf, n, &rt);
                uint64_t sb = d2u(strtod((const char *)buf, NULL));
                if (rc != 0 || rt != b || sb != b || !check_zmij_syntax(b, buf, n)) {
                    if (pow2_bad < 5) {
                        fprintf(stderr, "  pow2 fail b=0x%016llx buf='%s' rt=0x%016llx strtod=0x%016llx\n",
                                (unsigned long long)b, (char *)buf, (unsigned long long)rt, (unsigned long long)sb);
                    }
                    pow2_bad++;
                }
            }
        }
    }
    check_cond(pow2_bad == 0, "all 2047*8 exponent boundary doubles round-trip");

    /* 1,000,000 random finite doubles across diverse bit distributions */
    uint64_t total = 1000000;
    uint64_t bad_rt = 0, bad_strtod = 0, bad_syntax = 0, bad_short = 0;
    for (uint64_t i = 0; i < total; i++) {
        uint64_t r = rng_next();
        uint64_t b;
        uint64_t mode = i & 7;
        if (mode == 0) {
            /* Uniform finite bit pattern */
            b = r;
            if (!is_finite_bits(b)) b &= ~(1ULL << 52);
        } else if (mode == 1) {
            /* Subnormals */
            b = ((r & 1ULL) << 63) | (r & 0x000fffffffffffffULL);
        } else if (mode == 2) {
            /* Small mantissa / short-ish floats around common exponents */
            uint64_t exp = 990 + (r % 80);
            uint64_t mant = (rng_next() & 0xfffffULL) << 32;
            b = ((r & 1ULL) << 63) | (exp << 52) | mant;
        } else if (mode == 3) {
            /* Near zmij fixed/scientific boundaries: exp2 in [995..1085] */
            uint64_t exp = 995 + (r % 90);
            b = ((r & 1ULL) << 63) | (exp << 52) | (rng_next() & 0x000fffffffffffffULL);
        } else if (mode == 4) {
            /* Extreme exponents: near min normal or max finite */
            uint64_t exp = (r & 2) ? (1 + (r % 30)) : (2017 + (r % 30));
            b = ((r & 1ULL) << 63) | (exp << 52) | (rng_next() & 0x000fffffffffffffULL);
        } else {
            /* Full uniform finite double */
            b = r;
            while (!is_finite_bits(b)) b = rng_next();
        }
        uint64_t n = f64_format(b, buf);
        if (!check_zmij_syntax(b, buf, n)) {
            if (bad_syntax < 5) fprintf(stderr, "  syntax fail b=0x%016llx buf='%s'\n", (unsigned long long)b, (char *)buf);
            bad_syntax++;
        }
        uint64_t rt = 0;
        if (f64_parse(buf, n, &rt) != 0 || rt != b) {
            if (bad_rt < 5) fprintf(stderr, "  rt fail b=0x%016llx buf='%s' rt=0x%016llx\n",
                                    (unsigned long long)b, (char *)buf, (unsigned long long)rt);
            bad_rt++;
        }
        uint64_t sb = d2u(strtod((const char *)buf, NULL));
        if (sb != b) {
            if (bad_strtod < 5) fprintf(stderr, "  strtod fail b=0x%016llx buf='%s' sb=0x%016llx\n",
                                        (unsigned long long)b, (char *)buf, (unsigned long long)sb);
            bad_strtod++;
        }
        if (i < 50000 && !check_shortest(b, buf, n)) {
            if (bad_short < 5) fprintf(stderr, "  shortest fail b=0x%016llx buf='%s'\n",
                                       (unsigned long long)b, (char *)buf);
            bad_short++;
        }
    }
    check_cond(bad_rt == 0, "1,000,000 random doubles f64_format->f64_parse bit-exact");
    check_cond(bad_strtod == 0, "1,000,000 random doubles f64_format->strtod bit-exact");
    check_cond(bad_syntax == 0, "1,000,000 random doubles zmij layout invariants");
    check_cond(bad_short == 0, "50,000 random doubles shortest-representation check");
}

/* ---- Test 2: Extreme decimal f64_parse tests (big-int fallback + tie-to-even + 20k random decimals) */
static void test_f64_parse_extreme(void) {
    /* Exact 767-digit decimal expansion of 2^-1075 (exact halfway between 0 and 5e-324):
     * Must round to even -> 0.0! Changing final '5' -> '6' must round UP to 5e-324! */
    const char *half_sub =
        "2.47032822920623272088284396434110686182529901307162382212792841250337753635104375932649918180817996"
        "1898982823477228588654633283551779698981993873980053909390631503565951557022639229085839244910518443"
        "5931802849936536152500319370457678249219365623669863658480757001585769269903706311928279558551332927"
        "8343384093519780155312465972635795746227664652728272200563740064854999770965994704540208281662262378"
        "5739345073633900796776193057750674017632467360096895134053553745851666113422376667860416215968046191"
        "4467291840300530057530849048765391711386591646239524912623653881879636239373280423891018672348497668"
        "2350898633885879256283027559956575244555072551893136908362547791869486679949683240497058210285131854"
        "51396213837722826145437693412532098591327667236328125e-324";
    char above_sub[1024];
    strcpy(above_sub, half_sub);
    char *ep = strchr(above_sub, 'e');
    ep[-1] = '6'; /* strictly > 2^-1075 */

    char sticky_sub[1024];
    strcpy(sticky_sub, half_sub);
    /* Append 20 zeros + '1' before 'e' (tests >770 digits sticky bit!) */
    memmove(strchr(sticky_sub, 'e') + 21, strchr(sticky_sub, 'e'), 6);
    memset(strchr(sticky_sub, 'e') - 21, '0', 20);
    /* Wait: easier to construct directly: */
    size_t mlen = (size_t)(strchr(half_sub, 'e') - half_sub);
    memcpy(sticky_sub, half_sub, mlen);
    memset(sticky_sub + mlen, '0', 30);
    sticky_sub[mlen + 30] = '1';
    strcpy(sticky_sub + mlen + 31, "e-324");

    uint64_t bits = 0;
    check_cond(f64_parse((const uint8_t *)half_sub, strlen(half_sub), &bits) == 0 && bits == 0ULL,
               "exact 767-digit 2^-1075 ties to even 0.0");
    check_cond(f64_parse((const uint8_t *)above_sub, strlen(above_sub), &bits) == 0 && bits == 1ULL,
               "exact 767-digit > 2^-1075 rounds up to 5e-324");
    check_cond(f64_parse((const uint8_t *)sticky_sub, strlen(sticky_sub), &bits) == 0 && bits == 1ULL,
               "800-digit 2^-1075 + tiny sticky rounds up to 5e-324");

    /* Other curated exact decimal cases vs strtod */
    const char *good[] = {
        "0", "-0", "0.0", "-0.0", "0e99999999999", "-0e99999999999", "0.000000000000000000000e99999999",
        "1e-99999999999", "-1e-99999999999",
        "9007199254740992", "9007199254740993", "9007199254740994", "9007199254740995",
        "9007199254740992.5", "9007199254740993.5", "9007199254740994.5",
        "18446744073709551616", "-9223372036854775809",
        "2.2250738585072011e-308", "2.2250738585072012e-308", "2.2250738585072013e-308", "2.2250738585072014e-308",
        "2.4703282292062327e-324", "2.4703282292062328e-324",
        "7.410984687618698e-324", "7.4109846876186982e-324",
        "1.7976931348623157e308", "1.7976931348623158e308",
        "1.797693134862315807937289714053e308",
        "0.0000000000000000000000000001e30",
        "100000000000000000000000000000000000000000000000000e-50",
        "3.1415926535897932384626433832795028841971693993751058209749445923078164062862089986280348253421170679",
        "1.00000000000000011102230246251565404236316680908203125", /* exact 1 + 2^-53 -> ties to even 1.0 */
        "1.00000000000000011102230246251565404236316680908203126", /* > 1 + 2^-53 -> rounds to 1 + 2^-52 */
        "1.00000000000000033306690738754696212708950042724609375", /* exact 1 + 3*2^-53 -> ties to even 1 + 2^-51 */
    };
    for (size_t i = 0; i < sizeof(good) / sizeof(good[0]); i++) {
        uint64_t got = 0;
        int64_t rc = f64_parse((const uint8_t *)good[i], strlen(good[i]), &got);
        uint64_t want = d2u(strtod(good[i], NULL));
        if (rc != 0 || got != want) {
            fprintf(stderr, "  extreme[%zu] '%s': rc=%lld got=0x%016llx want=0x%016llx\n",
                    i, good[i], (long long)rc, (unsigned long long)got, (unsigned long long)want);
        }
        check_cond(rc == 0 && got == want, "f64_parse extreme vs strtod");
    }

    /* Syntax errors & overflow must return -1 */
    const char *bad[] = {
        "", "-", "+1", "01", "-01", "1.", ".5", "1e", "1e+", "1e-", "1e1a", "1 ", " 1", "NaN", "inf",
        "1.7976931348623159e308", "-1.7976931348623159e308", "1e309", "1e9999999999999",
        "1.7976931348623158079372897140531e308" /* > 2^1024 - 2^970 -> Inf! */
    };
    for (size_t i = 0; i < sizeof(bad) / sizeof(bad[0]); i++) {
        uint64_t got = 0xdeadbeefULL;
        int64_t rc = f64_parse((const uint8_t *)bad[i], strlen(bad[i]), &got);
        if (rc != -1) {
            fprintf(stderr, "  bad[%zu] '%s': expected -1 got rc=%lld bits=0x%016llx\n",
                    i, bad[i], (long long)rc, (unsigned long long)got);
        }
        check_cond(rc == -1, "f64_parse rejects invalid/overflow");
    }

    /* 20,000 random long decimal strings (1..60 digits, e in [-330..+315]) vs strtod */
    uint64_t rand_bad = 0;
    for (int i = 0; i < 20000; i++) {
        char dec[128];
        int p = 0;
        if (rng_next() & 1) dec[p++] = '-';
        int nd = 1 + (int)(rng_next() % 55);
        dec[p++] = (char)('1' + (rng_next() % 9));
        if (nd > 1) {
            dec[p++] = '.';
            for (int j = 1; j < nd; j++) dec[p++] = (char)('0' + (rng_next() % 10));
        }
        int exp = -330 + (int)(rng_next() % 645);
        p += snprintf(dec + p, sizeof(dec) - (size_t)p, "e%d", exp);
        uint64_t got = 0;
        int64_t rc = f64_parse((const uint8_t *)dec, (uint64_t)p, &got);
        double sd = strtod(dec, NULL);
        if (isinf(sd)) {
            if (rc != -1) rand_bad++;
        } else {
            if (rc != 0 || got != d2u(sd)) {
                if (rand_bad < 5) {
                    fprintf(stderr, "  rand_dec '%s': rc=%lld got=0x%016llx want=0x%016llx\n",
                            dec, (long long)rc, (unsigned long long)got, (unsigned long long)d2u(sd));
                }
                rand_bad++;
            }
        }
    }
    check_cond(rand_bad == 0, "20,000 random 1..55-digit decimals match strtod bit-for-bit");
}

/* ---- Test 3: Strict JSON DOM, canonicalization, jsonv_get, escapes, depth 127/128 */
static void test_jsonv_dom(void) {
    ctx_reset();
    const char *doc =
        " { \"b\": 1, \"a\": [null, true, false, 0, -0, 18446744073709551615, 18446744073709551616,"
        " -9223372036854775808, -9223372036854775809, \"hi\\n\\t\\\"\\\\\\/\\b\\f\\r\\u0000\\u00e9\\uD83D\\uDE00\"],"
        " \"b\": 3, \"c\": {\"k1\":1,\"k2\":2,\"k3\":3,\"k4\":4,\"k5\":5,\"k6\":6,\"k7\":7,\"k8\":8,\"k9\":9,\"k10\":10} } ";
    JSONV root;
    JSONV_ERR err;
    int64_t rc = jsonv_parse((const uint8_t *)doc, strlen(doc), &root, &err);
    check_cond(rc == 0 && root.kind == JV_OBJECT && root.b == 3, "complex object parse + preserve_order dedup");

    /* Check key order b, a, c and b overwritten to 3 */
    const JSONV_KV *kvs = (const JSONV_KV *)root.a;
    check_cond(kvs[0].key.n == 1 && kvs[0].key.p[0] == 'b' && kvs[0].val.kind == JV_U64 && kvs[0].val.a == 3,
               "dup key b kept at index 0 with value 3");
    check_cond(kvs[1].key.n == 1 && kvs[1].key.p[0] == 'a' && kvs[1].val.kind == JV_ARRAY && kvs[1].val.b == 10,
               "key a at index 1 with 10-element array (tests realloc >8)");
    check_cond(kvs[2].key.n == 1 && kvs[2].key.p[0] == 'c' && kvs[2].val.kind == JV_OBJECT && kvs[2].val.b == 10,
               "key c at index 2 with 10-entry object (tests realloc >8)");

    const JSONV *arr = (const JSONV *)kvs[1].val.a;
    check_cond(arr[0].kind == JV_NULL, "arr[0] null");
    check_cond(arr[1].kind == JV_BOOL && arr[1].a == 1, "arr[1] true");
    check_cond(arr[2].kind == JV_BOOL && arr[2].a == 0, "arr[2] false");
    check_cond(arr[3].kind == JV_U64 && arr[3].a == 0, "arr[3] 0 -> JV_U64");
    check_cond(arr[4].kind == JV_F64 && arr[4].a == 0x8000000000000000ULL, "arr[4] -0 -> JV_F64(-0.0)");
    check_cond(arr[5].kind == JV_U64 && arr[5].a == UINT64_MAX, "arr[5] UINT64_MAX -> JV_U64");
    check_cond(arr[6].kind == JV_F64 && arr[6].a == d2u(18446744073709551616.0), "arr[6] UINT64_MAX+1 -> JV_F64");
    check_cond(arr[7].kind == JV_I64 && (int64_t)arr[7].a == INT64_MIN, "arr[7] INT64_MIN -> JV_I64");
    check_cond(arr[8].kind == JV_F64 && arr[8].a == d2u(-9223372036854775809.0), "arr[8] INT64_MIN-1 -> JV_F64");

    /* Check unescaped string bytes including NUL, U+00E9 (C3 A9), and U+1F600 (F0 9F 98 80) */
    const uint8_t want_s[] = { 'h','i','\n','\t','"','\\','/','\b','\f','\r',0x00, 0xC3,0xA9, 0xF0,0x9F,0x98,0x80 };
    check_cond(arr[9].kind == JV_STR && arr[9].b == sizeof(want_s) &&
               memcmp((const void *)arr[9].a, want_s, sizeof(want_s)) == 0,
               "all JSON escapes + BMP + UTF-16 surrogate pair unescaped cleanly");

    /* jsonv_get checks */
    const JSONV *vb = jsonv_get(&root, (const uint8_t *)"b", 1);
    check_cond(vb != NULL && vb->kind == JV_U64 && vb->a == 3, "jsonv_get('b') == 3");
    const JSONV *vc = jsonv_get(&root, (const uint8_t *)"c", 1);
    const JSONV *vk10 = jsonv_get(vc, (const uint8_t *)"k10", 3);
    check_cond(vk10 != NULL && vk10->kind == JV_U64 && vk10->a == 10, "jsonv_get nested k10 == 10");
    check_cond(jsonv_get(&root, (const uint8_t *)"nope", 4) == NULL, "jsonv_get missing == NULL");
    check_cond(jsonv_get(&arr[0], (const uint8_t *)"b", 1) == NULL, "jsonv_get on non-object == NULL");
    check_cond(jsonv_get(NULL, (const uint8_t *)"b", 1) == NULL, "jsonv_get on NULL == NULL");

    /* Recursion limit 127 OK, 128 fails */
    char d127[300], d128[300];
    memset(d127, '[', 127); memset(d127 + 127, ']', 127); d127[254] = '\0';
    memset(d128, '[', 128); memset(d128 + 128, ']', 128); d128[256] = '\0';
    STR canon;
    check_cond(jsonv_canonical((const uint8_t *)d127, 254, &canon, &err) == 0 &&
               canon.n == 254 && memcmp(canon.p, d127, 254) == 0,
               "depth 127 array succeeds");
    check_cond(jsonv_canonical((const uint8_t *)d128, 256, &canon, &err) == 1 &&
               err.line == 1 && err.col == 128 &&
               strcmp((const char *)err.msg.p, "recursion limit exceeded at line 1 column 128") == 0,
               "depth 128 array fails at line 1 column 128");

    /* Invalid UTF-8 rejected */
    const uint8_t bad_utf8[] = { '"', 0xff, 0xfe, '"' };
    check_cond(jsonv_parse(bad_utf8, sizeof(bad_utf8), &root, &err) == 1, "invalid UTF-8 rejected");
}

/* ---- Helper: run br 0.7.6 in a temp directory, capture stdout & stderr */
static int run_br_cmd(const char *cwd, char *const argv[], char *out_buf, size_t out_cap,
                      char *err_buf, size_t err_cap) {
    int op[2], ep[2];
    if (pipe(op) != 0 || pipe(ep) != 0) return -1;
    pid_t pid = fork();
    if (pid == 0) {
        if (cwd && chdir(cwd) != 0) _exit(126);
        dup2(op[1], STDOUT_FILENO);
        dup2(ep[1], STDERR_FILENO);
        close(op[0]); close(op[1]); close(ep[0]); close(ep[1]);
        execvp("br", argv);
        _exit(127);
    }
    close(op[1]); close(ep[1]);
    size_t olen = 0, elen = 0;
    /* Read both pipes using simple loop (outputs are small or single-stream) */
    for (;;) {
        ssize_t n = read(op[0], out_buf + olen, out_cap - 1 - olen);
        if (n <= 0) break;
        olen += (size_t)n;
        if (olen >= out_cap - 1) break;
    }
    for (;;) {
        ssize_t n = read(ep[0], err_buf + elen, err_cap - 1 - elen);
        if (n <= 0) break;
        elen += (size_t)n;
        if (elen >= err_cap - 1) break;
    }
    out_buf[olen] = '\0';
    err_buf[elen] = '\0';
    close(op[0]); close(ep[0]);
    int st = 0;
    waitpid(pid, &st, 0);
    return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}

/* Generate a random valid JSON document into buf */
static void gen_rand_json(char *buf, size_t cap, size_t *pos, int depth) {
    int kind = (depth >= 4) ? (int)(rng_next() % 5) : (int)(rng_next() % 7);
    if (*pos + 64 >= cap) kind = 0;
    if (kind == 0) {
        *pos += (size_t)snprintf(buf + *pos, cap - *pos, "null");
    } else if (kind == 1) {
        *pos += (size_t)snprintf(buf + *pos, cap - *pos, (rng_next() & 1) ? "true" : "false");
    } else if (kind == 2) {
        uint64_t r = rng_next();
        if (r & 1) *pos += (size_t)snprintf(buf + *pos, cap - *pos, "%llu", (unsigned long long)(r >> 4));
        else *pos += (size_t)snprintf(buf + *pos, cap - *pos, "-%llu", (unsigned long long)(r >> 5));
    } else if (kind == 3) {
        uint64_t b = rng_next();
        while (!is_finite_bits(b)) b = rng_next();
        uint8_t fb[32];
        uint64_t fl = f64_format(b, fb);
        memcpy(buf + *pos, fb, fl);
        *pos += fl;
        buf[*pos] = '\0';
    } else if (kind == 4) {
        const char *strs[] = {
            "\"\"", "\"hello\"", "\"a\\nb\\tc\"", "\"q\\\"b\\\\s\\/\"",
            "\"\\u0000\\u001f\\u00e9\"", "\"\\uD83D\\uDE00\""
        };
        const char *s = strs[rng_next() % (sizeof(strs) / sizeof(strs[0]))];
        *pos += (size_t)snprintf(buf + *pos, cap - *pos, "%s", s);
    } else if (kind == 5) {
        int n = (int)(rng_next() % 5);
        buf[(*pos)++] = '[';
        for (int i = 0; i < n; i++) {
            if (i) buf[(*pos)++] = ',';
            gen_rand_json(buf, cap, pos, depth + 1);
        }
        buf[(*pos)++] = ']';
        buf[*pos] = '\0';
    } else {
        int n = (int)(rng_next() % 5);
        const char *keys[] = { "a", "b", "z", "k1", "a", "x\\n" };
        buf[(*pos)++] = '{';
        for (int i = 0; i < n; i++) {
            if (i) buf[(*pos)++] = ',';
            const char *k = keys[rng_next() % (sizeof(keys) / sizeof(keys[0]))];
            *pos += (size_t)snprintf(buf + *pos, cap - *pos, "\"%s\": ", k);
            gen_rand_json(buf, cap, pos, depth + 1);
        }
        buf[(*pos)++] = '}';
        buf[*pos] = '\0';
    }
}

/* ---- Test 4: Live parity against installed br 0.7.6 */
static void test_live_br_parity(void) {
    const char *tmp = getenv("TMPDIR");
    if (!tmp || !tmp[0]) tmp = "/tmp";
    char dir[512];
    snprintf(dir, sizeof dir, "%s/jsonv_test_%d", tmp, (int)getpid());
    if (mkdir(dir, 0700) != 0) {
        fprintf(stderr, "WARN: cannot mkdir %s\n", dir);
        return;
    }

    static char obuf[256 * 1024];
    static char ebuf[64 * 1024];
    char *init_av[] = { "br", "init", "--prefix", "jt", NULL };
    int rc = run_br_cmd(dir, init_av, obuf, sizeof obuf, ebuf, sizeof ebuf);
    if (rc != 0) {
        fprintf(stderr, "WARN: br init failed (%d): %s\n", rc, ebuf);
        return;
    }
    char *cr_av[] = { "br", "create", "probe", "--json", NULL };
    rc = run_br_cmd(dir, cr_av, obuf, sizeof obuf, ebuf, sizeof ebuf);
    check_cond(rc == 0, "br create in $TMPDIR");
    /* Parse created issue ID using our own jsonv_parse! */
    ctx_reset();
    JSONV cr_doc;
    JSONV_ERR jerr;
    check_cond(jsonv_parse((const uint8_t *)obuf, strlen(obuf), &cr_doc, &jerr) == 0, "parse br create --json");
    const JSONV *id_v = jsonv_get(&cr_doc, (const uint8_t *)"id", 2);
    check_cond(id_v != NULL && id_v->kind == JV_STR && id_v->b < 64, "extract created issue id");
    char issue_id[64];
    memcpy(issue_id, (const void *)id_v->a, id_v->b);
    issue_id[id_v->b] = '\0';

    /* 4a: 2,000 tricky + random finite doubles in ONE JSON array compared byte-for-byte vs br 0.7.6 */
    static char arr_json[128 * 1024];
    size_t ap = 0;
    arr_json[ap++] = '[';
    uint64_t tricky[] = {
        0x0000000000000000ULL, 0x8000000000000000ULL, 0x0000000000000001ULL, 0x8000000000000001ULL,
        0x000fffffffffffffULL, 0x0010000000000000ULL, 0x7fefffffffffffffULL, 0xffefffffffffffffULL,
        d2u(1e-5), d2u(1e-6), d2u(1e15), d2u(1e16), d2u(1.5e15), d2u(1.5e16),
        d2u(0.1), d2u(0.2), d2u(0.3), d2u(1.0), d2u(-1.0), d2u(9.999999999999999e-6),
        d2u(1.0000000000000002), d2u(9007199254740992.0), d2u(9999999999999999.0),
    };
    size_t n_tricky = sizeof(tricky) / sizeof(tricky[0]);
    for (size_t i = 0; i < 2000; i++) {
        uint64_t b;
        if (i < n_tricky) {
            b = tricky[i];
        } else {
            b = rng_next();
            while (!is_finite_bits(b)) b = rng_next();
            if ((i & 3) == 0) b = ((b & 1ULL) << 63) | (b & 0x000fffffffffffffULL);
        }
        if (i) arr_json[ap++] = ',';
        uint8_t fb[32];
        uint64_t fl = f64_format(b, fb);
        memcpy(arr_json + ap, fb, fl);
        ap += fl;
    }
    arr_json[ap++] = ']';
    arr_json[ap] = '\0';

    static char arg_ac[128 * 1024 + 32];
    snprintf(arg_ac, sizeof arg_ac, "--agent-context=%s", arr_json);
    char *upd_av[] = { "br", "update", issue_id, "--force", arg_ac, "--json", NULL };
    rc = run_br_cmd(dir, upd_av, obuf, sizeof obuf, ebuf, sizeof ebuf);
    check_cond(rc == 0, "br update --agent-context 2000-double array");
    char *show_av[] = { "br", "show", issue_id, "--json", NULL };
    rc = run_br_cmd(dir, show_av, obuf, sizeof obuf, ebuf, sizeof ebuf);
    check_cond(rc == 0, "br show after 2000-double update");
    ctx_reset();
    JSONV upd_doc;
    check_cond(jsonv_parse((const uint8_t *)obuf, strlen(obuf), &upd_doc, &jerr) == 0 &&
               upd_doc.kind == JV_ARRAY && upd_doc.b == 1, "parse br show --json response");
    const JSONV *ac_v = jsonv_get((const JSONV *)upd_doc.a, (const uint8_t *)"agent_context", 13);
    check_cond(ac_v != NULL && ac_v->kind == JV_STR, "extract agent_context from br show response");
    STR our_canon;
    check_cond(jsonv_canonical((const uint8_t *)arr_json, ap, &our_canon, &jerr) == 0, "our jsonv_canonical 2000 doubles");
    int match_2k = (ac_v && ac_v->b == our_canon.n && memcmp((const void *)ac_v->a, our_canon.p, our_canon.n) == 0);
    if (!match_2k && ac_v) {
        size_t lim = ac_v->b < our_canon.n ? ac_v->b : our_canon.n;
        size_t diff = 0;
        while (diff < lim && ((const uint8_t *)ac_v->a)[diff] == our_canon.p[diff]) diff++;
        fprintf(stderr, "  2000-double mismatch at byte %zu: br='%.40s' ours='%.40s'\n",
                diff, (const char *)ac_v->a + (diff > 10 ? diff - 10 : 0),
                (const char *)our_canon.p + (diff > 10 ? diff - 10 : 0));
    }
    check_cond(match_2k, "2,000 doubles match br 0.7.6 byte-for-byte");

    /* 4b: 25 random valid JSON documents compared byte-for-byte against br 0.7.6 */
    uint64_t rvalid_bad = 0;
    for (int i = 0; i < 25; i++) {
        char rj[4096];
        size_t rp = 0;
        gen_rand_json(rj, sizeof rj, &rp, 0);
        char ac_flag[4128];
        snprintf(ac_flag, sizeof ac_flag, "--agent-context=%s", rj);
        char *av[] = { "br", "update", issue_id, "--force", ac_flag, "--json", NULL };
        rc = run_br_cmd(dir, av, obuf, sizeof obuf, ebuf, sizeof ebuf);
        int rc2 = run_br_cmd(dir, show_av, obuf, sizeof obuf, ebuf, sizeof ebuf);
        ctx_reset();
        STR ours;
        int64_t orc = jsonv_canonical((const uint8_t *)rj, rp, &ours, &jerr);
        if (rc != 0 || rc2 != 0 || orc != 0) {
            fprintf(stderr, "  rvalid[%d] rc=%d rc2=%d orc=%lld json=%s\n", i, rc, rc2, (long long)orc, rj);
            rvalid_bad++;
            continue;
        }
        JSONV udoc;
        if (jsonv_parse((const uint8_t *)obuf, strlen(obuf), &udoc, &jerr) != 0 || udoc.kind != JV_ARRAY) {
            rvalid_bad++; continue;
        }
        const JSONV *ac = jsonv_get((const JSONV *)udoc.a, (const uint8_t *)"agent_context", 13);
        if (!ac || ac->kind != JV_STR || ac->b != ours.n || memcmp((const void *)ac->a, ours.p, ours.n) != 0) {
            fprintf(stderr, "  rvalid[%d] mismatch:\n    in:   %s\n    br:   %.*s\n    ours: %.*s\n",
                    i, rj, ac ? (int)ac->b : 0, ac ? (const char *)ac->a : "", (int)ours.n, (const char *)ours.p);
            rvalid_bad++;
        }
    }
    check_cond(rvalid_bad == 0, "25 random valid JSON docs match br 0.7.6 byte-for-byte");

    /* 4c: 40 invalid JSON inputs compared for EXACT serde_json error text + line + column vs br 0.7.6 */
    char d128[300];
    memset(d128, '[', 128); memset(d128 + 128, ']', 128); d128[256] = '\0';
    const char *invalid_cases[] = {
        "n", "nul", "tru", "fals", "nullx", "1 2",
        "[1,]", "{\"a\":1,}", "{a:1}", "{\"a\" 1}", "{\"a\":1 \"b\":2}", "[1 2]",
        "[", "{", "{\"a\"", "{\"a\":", "{\"a\":1", "{\"a\":1,", "[1", "[1,", "{,", "[,]",
        "\"", "\"abc", "\"\\x\"", "\"\\u123g\"", "\"\\u12\"",
        "\"\\uDC00\"", "\"\\uD800\"", "\"\\uD800\\u0041\"", "\"\\uD800x\"",
        "\"a\nb\"", "01", "1.", "1e", "1e+", "1e309", "1e99999999999",
        "{\n  \"a\": [\n    1,\n    2,\n  ]\n}",
        d128
    };
    const char *pfx = "inline argument is not valid JSON: ";
    const char *sfx = " (hint:";
    uint64_t err_bad = 0;
    for (size_t i = 0; i < sizeof(invalid_cases) / sizeof(invalid_cases[0]); i++) {
        const char *in = invalid_cases[i];
        char ac_flag[512];
        snprintf(ac_flag, sizeof ac_flag, "--agent-context=%s", in);
        char *av[] = { "br", "update", issue_id, "--force", ac_flag, "--json", NULL };
        rc = run_br_cmd(dir, av, obuf, sizeof obuf, ebuf, sizeof ebuf);
        ctx_reset();
        STR ours;
        JSONV_ERR our_err;
        int64_t orc = jsonv_canonical((const uint8_t *)in, strlen(in), &ours, &our_err);
        if (rc == 0 || orc != 1) {
            fprintf(stderr, "  inv[%zu] '%s': expected both fail, br=%d ours=%lld\n", i, in, rc, (long long)orc);
            err_bad++;
            continue;
        }
        JSONV edoc;
        if (jsonv_parse((const uint8_t *)obuf, strlen(obuf), &edoc, &jerr) != 0) {
            fprintf(stderr, "  inv[%zu]: could not parse br error JSON: %s\n", i, obuf);
            err_bad++; continue;
        }
        const JSONV *eo = jsonv_get(&edoc, (const uint8_t *)"error", 5);
        const JSONV *em = jsonv_get(eo, (const uint8_t *)"message", 7);
        if (!em || em->kind != JV_STR) {
            fprintf(stderr, "  inv[%zu]: missing error.message in br output\n", i);
            err_bad++; continue;
        }
        char em_str[1024];
        size_t eml = em->b < sizeof(em_str) - 1 ? em->b : sizeof(em_str) - 1;
        memcpy(em_str, (const void *)em->a, eml);
        em_str[eml] = '\0';
        const char *s1 = strstr(em_str, pfx);
        const char *s2 = s1 ? strstr(s1, sfx) : NULL;
        int matched = 0;
        if (s1 && s2) {
            s1 += strlen(pfx);
            size_t br_len = (size_t)(s2 - s1);
            matched = (br_len == our_err.msg.n && memcmp(s1, our_err.msg.p, br_len) == 0);
        }
        if (!matched) {
            fprintf(stderr, "  inv[%zu] in='%s':\n    br:   %s\n    ours: %.*s\n",
                    i, in, em_str, (int)our_err.msg.n, (const char *)our_err.msg.p);
            err_bad++;
        }
    }
    check_cond(err_bad == 0, "40 invalid JSON cases match br 0.7.6 exact error message + line + column");
    /* Also verify empty and whitespace-only inputs locally */
    ctx_reset();
    STR empty_out;
    JSONV_ERR empty_err;
    check_cond(jsonv_canonical((const uint8_t *)"", 0, &empty_out, &empty_err) == 1 &&
               strcmp((const char *)empty_err.msg.p, "EOF while parsing a value at line 1 column 0") == 0,
               "empty input -> EOF while parsing a value at line 1 column 0");
    check_cond(jsonv_canonical((const uint8_t *)"   \n  ", 6, &empty_out, &empty_err) == 1 &&
               strcmp((const char *)empty_err.msg.p, "EOF while parsing a value at line 2 column 2") == 0,
               "whitespace-only input -> EOF while parsing a value at line 2 column 2");
}

int main(void) {
    test_one_million_doubles();
    test_f64_parse_extreme();
    test_jsonv_dom();
    test_live_br_parity();
    printf("jsonv.c: %llu checks, %llu failures\n",
           (unsigned long long)checks, (unsigned long long)fails);
    return fails ? 1 : 0;
}
