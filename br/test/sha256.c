/* br/test/sha256.c: standalone differential test for sha256.S + shablock.S (HW and scalar paths).
 * Runs on macOS and Linux with zero external crypto library dependencies (plain C FIPS 180-4 twin).
 * Every input ends right before a PROT_NONE guard page. Tests FIPS vectors, 10,000 random lengths
 * 0..5000, jsonl_content_hash, and hex32 under both sha_how=1 (HW) and sha_how=2 (scalar). */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#ifndef MAP_ANON
#define MAP_ANON MAP_ANONYMOUS
#endif

extern uint32_t sha_how;
extern void sha256(const uint8_t *p, uint64_t n, uint8_t out[32]);
extern void jsonl_content_hash(const uint8_t *p, uint64_t n, uint8_t out[32]);
extern void hex32(const uint8_t in[32], uint8_t out[64]);

/* ---- Plain C FIPS 180-4 SHA-256 reference ---- */
static const uint32_t K256[64] = {
    0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
    0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
    0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
    0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
    0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
    0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
    0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
    0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
};
static inline uint32_t ror32(uint32_t x, unsigned n) { return (x >> n) | (x << (32 - n)); }

static void ref_sha256_block(uint32_t h[8], const uint8_t blk[64]) {
    uint32_t w[64];
    for (int i = 0; i < 16; i++)
        w[i] = ((uint32_t)blk[4*i] << 24) | ((uint32_t)blk[4*i+1] << 16) | ((uint32_t)blk[4*i+2] << 8) | blk[4*i+3];
    for (int i = 16; i < 64; i++) {
        uint32_t s0 = ror32(w[i-15], 7) ^ ror32(w[i-15], 18) ^ (w[i-15] >> 3);
        uint32_t s1 = ror32(w[i-2], 17) ^ ror32(w[i-2], 19) ^ (w[i-2] >> 10);
        w[i] = w[i-16] + s0 + w[i-7] + s1;
    }
    uint32_t a=h[0], b=h[1], c=h[2], d=h[3], e=h[4], f=h[5], g=h[6], hh=h[7];
    for (int i = 0; i < 64; i++) {
        uint32_t S1 = ror32(e, 6) ^ ror32(e, 11) ^ ror32(e, 25);
        uint32_t ch = (e & f) ^ (~e & g);
        uint32_t t1 = hh + S1 + ch + K256[i] + w[i];
        uint32_t S0 = ror32(a, 2) ^ ror32(a, 13) ^ ror32(a, 22);
        uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
        uint32_t t2 = S0 + maj;
        hh=g; g=f; f=e; e=d+t1; d=c; c=b; b=a; a=t1+t2;
    }
    h[0]+=a; h[1]+=b; h[2]+=c; h[3]+=d; h[4]+=e; h[5]+=f; h[6]+=g; h[7]+=hh;
}

static void ref_sha256(const uint8_t *p, size_t n, uint8_t out[32]) {
    uint32_t h[8] = {0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19};
    uint8_t blk[64];
    size_t i = 0;
    for (; i + 64 <= n; i += 64) ref_sha256_block(h, p + i);
    size_t rem = n - i;
    if (rem) memcpy(blk, p + i, rem);
    blk[rem++] = 0x80;
    if (rem > 56) { memset(blk + rem, 0, 64 - rem); ref_sha256_block(h, blk); rem = 0; }
    memset(blk + rem, 0, 56 - rem);
    uint64_t bits = (uint64_t)n * 8;
    for (int k = 0; k < 8; k++) blk[56 + k] = (uint8_t)(bits >> (56 - 8*k));
    ref_sha256_block(h, blk);
    for (int k = 0; k < 8; k++) {
        out[4*k]   = (uint8_t)(h[k] >> 24);
        out[4*k+1] = (uint8_t)(h[k] >> 16);
        out[4*k+2] = (uint8_t)(h[k] >> 8);
        out[4*k+3] = (uint8_t)h[k];
    }
}

static int is_ascii_ws(uint8_t c) { return c==' ' || c=='\t' || c=='\n' || c=='\f' || c=='\r'; }
static void ref_jsonl_hash(const uint8_t *p, size_t n, uint8_t out[32]) {
    uint8_t *buf = malloc(n + 2);
    size_t out_n = 0, i = 0;
    while (i < n) {
        size_t s = i;
        while (i < n && p[i] != '\n') i++;
        size_t e = i;
        if (i < n) i++;
        while (s < e && is_ascii_ws(p[s])) s++;
        while (e > s && is_ascii_ws(p[e - 1])) e--;
        if (e > s) { memcpy(buf + out_n, p + s, e - s); out_n += e - s; buf[out_n++] = '\n'; }
    }
    ref_sha256(buf, out_n, out);
    free(buf);
}

static uint64_t rng = 0x9e3779b97f4a7c15ULL;
static uint64_t next_u64(void) { rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17; return rng; }

static void check_one(const char *tag, const uint8_t *p, size_t n, const char *want_hex, int test_hw) {
    uint8_t ref[32], d_sw[32], d_hw[32], h_sw[65], h_hw[65];
    ref_sha256(p, n, ref);
    sha_how = 2; sha256(p, n, d_sw); hex32(d_sw, h_sw); h_sw[64] = 0;
    if (memcmp(d_sw, ref, 32) || (want_hex && strcmp((char *)h_sw, want_hex))) {
        fprintf(stderr, "FAIL scalar %s (n=%zu): got %s want %s\n", tag, n, h_sw, want_hex ? want_hex : "(ref)");
        exit(1);
    }
    if (test_hw) {
        sha_how = 1; sha256(p, n, d_hw); hex32(d_hw, h_hw); h_hw[64] = 0;
        if (memcmp(d_hw, ref, 32) || strcmp((char *)h_hw, (char *)h_sw)) {
            fprintf(stderr, "FAIL hw %s (n=%zu): got %s sw %s\n", tag, n, h_hw, h_sw);
            exit(1);
        }
    }
}

int main(int argc, char **argv) {
    int test_hw = !(argc > 1 && strcmp(argv[1], "--scalar-only") == 0);
    /* FIPS 180-4 standard test vectors */
    check_one("empty", (const uint8_t *)"", 0, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", test_hw);
    check_one("abc", (const uint8_t *)"abc", 3, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", test_hw);
    check_one("448bit", (const uint8_t *)"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq", 56,
              "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1", test_hw);
    check_one("896bit", (const uint8_t *)"abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu", 112,
              "cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1", test_hw);
    uint8_t *million = malloc(1000000);
    if (!million) return 2;
    memset(million, 'a', 1000000);
    check_one("1M_a", million, 1000000, "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0", test_hw);
    free(million);

    size_t ps = (size_t)sysconf(_SC_PAGESIZE);
    uint8_t *m = mmap(NULL, 3 * ps, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (m == MAP_FAILED || mprotect(m + 2 * ps, ps, PROT_NONE)) return 2;
    uint8_t *edge = m + 2 * ps;

    for (int i = 0; i < 10000; i++) {
        size_t n = (i < 200) ? (size_t)i : (size_t)(next_u64() % 5001);
        uint8_t *p = edge - n;
        for (size_t j = 0; j < n; j++) p[j] = (uint8_t)next_u64();
        check_one("rand", p, n, NULL, test_hw);
    }

    for (int i = 0; i < 1000; i++) {
        size_t n = (size_t)(next_u64() % 2000);
        uint8_t *p = edge - n;
        for (size_t j = 0; j < n; j++) {
            uint64_t r = next_u64() % 18;
            p[j] = r == 0 ? '\n' : r == 1 ? ' ' : r == 2 ? '\t' : r == 3 ? '\r' : r == 4 ? '\f' : r == 5 ? '\x0b' : (uint8_t)('a' + (r % 26));
        }
        uint8_t ref[32], d_sw[32], d_hw[32];
        ref_jsonl_hash(p, n, ref);
        sha_how = 2; jsonl_content_hash(p, n, d_sw);
        if (memcmp(d_sw, ref, 32)) { fprintf(stderr, "FAIL jsonl scalar %d\n", i); return 1; }
        if (test_hw) {
            sha_how = 1; jsonl_content_hash(p, n, d_hw);
            if (memcmp(d_hw, ref, 32)) { fprintf(stderr, "FAIL jsonl hw %d\n", i); return 1; }
        }
    }
    printf("PASS sha256.c: FIPS 180-4 (incl 1M 'a') + 10,000 guarded random (0..5000B) + 1,000 jsonl_content_hash (%s)\n",
           test_hw ? "HW + scalar" : "scalar only");
    return 0;
}
