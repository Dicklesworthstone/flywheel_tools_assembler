/* plain.c ROUNDS SEED: plain.S and sha256.S against beads_rattle's own functions and the system's SHA-256. The text of every call
 * ends at a page that can't be read. Every code point is tried alone, and behind and before a letter. */
#include <CommonCrypto/CommonDigest.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#define MOST 2048
#define NOT_MINE (-1)

enum { ROOM = 1 << 22 };   // an indent of half the text before each word of the other half, twice over
static uint8_t made[ROOM];
static uint64_t made_n;
void out_bytes(const void *p, uint64_t n) {
    if (made_n + n > sizeof made) abort();
    if (n) memcpy(made + made_n, p, n);
    made_n += n;
}

int64_t text_width(const uint8_t *, uint64_t);
int64_t out_wrapped(const uint8_t *, uint64_t, uint64_t);
uint64_t white(const uint8_t *, const uint8_t *);
void sha256(const uint8_t *, uint64_t, uint8_t *);
void jsonl_content_hash(const uint8_t *, uint64_t, uint8_t *);
void hex32(const uint8_t *, uint8_t *);
uint64_t ref_width(const uint8_t *, uint64_t);
uint64_t ref_white(const uint8_t *, uint64_t);
int64_t ref_wrapped(const uint8_t *, uint64_t, uint64_t, uint8_t *);

static uint64_t state;
static uint64_t below(uint64_t n) {
    state ^= state << 13, state ^= state >> 7, state ^= state << 17;
    return state % n;
}

static int put(uint8_t *p, uint32_t c) {
    if (c < 0x80) return p[0] = (uint8_t)c, 1;
    if (c < 0x800) return p[0] = (uint8_t)(0xc0 | c >> 6), p[1] = (uint8_t)(0x80 | (c & 63)), 2;
    if (c < 0x10000) return p[0] = (uint8_t)(0xe0 | c >> 12), p[1] = (uint8_t)(0x80 | (c >> 6 & 63)), p[2] = (uint8_t)(0x80 | (c & 63)), 3;
    return p[0] = (uint8_t)(0xf0 | c >> 18), p[1] = (uint8_t)(0x80 | (c >> 12 & 63)), p[2] = (uint8_t)(0x80 | (c >> 6 & 63)),
           p[3] = (uint8_t)(0x80 | (c & 63)), 4;
}

static void bad(const char *what, const uint8_t *p, uint64_t n, int64_t want, int64_t got) {
    printf("DIFFERENT %s: wanted %lld, got %lld, for %llu bytes:", what, (long long)want, (long long)got, (unsigned long long)n);
    for (uint64_t i = 0; i < n && i < 200; i++) printf(" %02x", p[i]);
    puts("");
    exit(1);
}

static const uint32_t usual[] = {0x2014, 0x2013, 0x2019, 0x201c, 0x201d, 0x2026, 0x2192, 0x2190, 0x2713, 0x2705, 0x274c, 0x26a0, 0xb7, 0xe9, 0xa0,
                                 0x4e2d, 0x3000, 0x1f600, 0x2500, 0x2264, 0x43f, 0x2003, 0x1680, 0x205f, 0xfe0f, 0x200d, 0x1f3fb, 0x301, 0x5d0};

int main(int argc, char **argv) {
    uint64_t rounds = argc > 1 ? strtoull(argv[1], 0, 10) : 100000;
    state = (argc > 2 ? strtoull(argv[2], 0, 10) : 1) * 2654435761u + 1;
    size_t page = (size_t)sysconf(_SC_PAGESIZE);
    uint8_t *room = mmap(0, 3 * page, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0), *edge = room + 2 * page;
    if (room == MAP_FAILED || mprotect(edge, page, PROT_NONE)) return 2;
    static uint8_t text[MOST + 64], want[ROOM];
    uint64_t known = 0, points = 0, wrapped = 0, broken = 0;

    for (uint32_t c = 1; c < 0x110000; c++) {
        if (c >= 0xd800 && c < 0xe000) continue;
        points++;
        for (int form = 0; form < 3; form++) {   // alone, behind a letter, before one
            uint64_t n = 0;
            if (form == 1) text[n++] = 'a';
            n += (uint64_t)put(text + n, c);
            if (form == 2) text[n++] = 'a';
            uint8_t *p = edge - n;
            memcpy(p, text, n);
            int64_t got = text_width(p, n);
            if (got != NOT_MINE && got != (int64_t)ref_width(p, n)) bad("width", p, n, (int64_t)ref_width(p, n), got);
            known += form == 0 && got != NOT_MINE;
            if (form == 0 && white(p, edge) != ref_white(p, n)) bad("white", p, n, (int64_t)ref_white(p, n), (int64_t)white(p, edge));
        }
    }
    for (uint64_t round = 0; round < rounds; round++) {
        uint64_t n = 0, size = below(below(8) ? 300 : MOST), odd = below(3) ? 0 : 1 + below(40);
        if (below(6) == 0) while (n < size && below(40)) text[n++] = below(9) ? ' ' : '\t';   // an indent, perhaps wider than the line
        while (n < size) {
            uint64_t kind = below(24);
            if (odd && below(odd) == 0) n += (uint64_t)put(text + n, usual[below(below(3) ? 23 : sizeof usual / sizeof *usual)]);
            else if (kind < 4) text[n++] = ' ';
            else if (kind == 4 && below(6) == 0) text[n++] = '\n';
            else if (kind == 5 && below(6) == 0) text[n++] = '\t';
            else text[n++] = (uint8_t)('!' + below(94));
        }
        uint8_t *p = edge - n;
        memcpy(p, text, n);
        int64_t got = text_width(p, n);
        if (got != NOT_MINE && got != (int64_t)ref_width(p, n)) bad("width", p, n, (int64_t)ref_width(p, n), got);
        uint64_t width = below(12) ? 20 + below(100) : 0;
        made_n = 0;
        got = out_wrapped(p, n, width);
        if (got == 0) {
            int64_t length = ref_wrapped(p, n, width, want);
            wrapped++, broken += (uint64_t)length != n;
            if (length != (int64_t)made_n || memcmp(want, made, made_n)) bad("wrapped", p, n, length, (int64_t)made_n);
        } else if (!odd) {
            bad("refused", p, n, 0, got);
        }

        uint8_t mine[32], theirs[32], hex[64];
        sha256(p, n, mine);
        CC_SHA256(p, (CC_LONG)n, theirs);
        if (memcmp(mine, theirs, 32)) bad("sha256", p, n, 0, 1);
        hex32(mine, hex);
        for (int i = 0; i < 32; i++) {
            char two[3];
            snprintf(two, 3, "%02x", mine[i]);
            if (memcmp(two, hex + 2 * i, 2)) bad("hex32", p, n, 0, 1);
        }
        CC_SHA256_CTX all;
        CC_SHA256_Init(&all);
        for (uint64_t a = 0; a < n;) {
            uint64_t b = a;
            while (b < n && p[b] != '\n') b++;
            uint64_t from = a, to = b;
#define IS_SPACE(c) ((c) == ' ' || (c) == '\t' || (c) == '\n' || (c) == 12 || (c) == '\r')
            while (from < to && IS_SPACE(p[from])) from++;
            while (to > from && IS_SPACE(p[to - 1])) to--;
            if (to > from) CC_SHA256_Update(&all, p + from, (CC_LONG)(to - from)), CC_SHA256_Update(&all, "\n", 1);
            a = b + 1;
        }
        CC_SHA256_Final(theirs, &all);
        jsonl_content_hash(p, n, mine);
        if (memcmp(mine, theirs, 32)) bad("content hash", p, n, 0, 1);
    }
    printf("%llu code points, %llu with a width of ours; %llu rounds, %llu wrapped, %llu of them broken into lines\n", (unsigned long long)points,
           (unsigned long long)known, (unsigned long long)rounds, (unsigned long long)wrapped, (unsigned long long)broken);
    return known < 46000 || broken < rounds / 10;   // a run that refuses all, or breaks no line, is no run
}
