/* br/test/toon.c: toon.S on texts of JSON, to compare with another encoder of TOON.
 *   toon < TEXTS > ANSWERS
 * A text is u32 mode (1: the page of `list`, 2: with the line of --stats), u32 length, and its bytes, little-endian.
 * An answer is u32 length, u32 length of the note, and both. A length of 0xffffffff stands for NOT_MINE. */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include "../include/api.h"

uint8_t g_ctx[CTX_SIZE] __attribute__((aligned(64)));
static uint8_t *arena, *out;
static uint64_t used;
enum { ARENA = 512u << 20, OUT = 64u << 20 };

static uint8_t *pages(uint64_t n) {
    uint8_t *p = mmap(NULL, n, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (p == MAP_FAILED) { perror("mmap"); exit(2); }
    return p;
}
#define CTX64(at) (*(uint64_t *)(g_ctx + (at)))

/* what rt.S and main.S have */
void *arena_alloc(uint64_t n) {
    void *p = arena + used;
    used += (n + 15) & ~15ull;
    if (used > ARENA) { fprintf(stderr, "the test's arena is full\n"); exit(2); }
    return p;
}
void out_bytes(const void *p, uint64_t n) {
    if (CTX64(CTX_OUT_LEN) + n > CTX64(CTX_OUT_CAP)) { fprintf(stderr, "the test's answer is full\n"); exit(2); }
    memcpy((uint8_t *)CTX64(CTX_OUT_PTR) + CTX64(CTX_OUT_LEN), p, n);
    CTX64(CTX_OUT_LEN) += n;
}
void sys_exit(int status) { fprintf(stderr, "sys_exit(%d)\n", status); exit(2); }
uint64_t text_is(const uint8_t *p, uint64_t n, const char *q) { return strlen(q) == n && memcmp(p, q, n) == 0; }
void out_as_note(uint64_t from) {
    uint64_t n = CTX64(CTX_OUT_LEN) - from;
    uint8_t *p = arena_alloc(n);
    memcpy(p, (uint8_t *)CTX64(CTX_OUT_PTR) + from, n);
    CTX64(CTX_NOTE) = (uint64_t)p;
    CTX64(CTX_NOTE + 8) = n;
    CTX64(CTX_OUT_LEN) = from;
}
/* format_flags and toon_finish ask these. toon_answer, which is tested here, doesn't: native.py's cases test those two */
static void never(const char *name) { fprintf(stderr, "%s was called\n", name); exit(2); }
const char *env_find(const char *name) { never(name); return NULL; }
int64_t line_cmd_id(void) { never("line_cmd_id"); return 0; }
const char *line_global(uint32_t slot) { (void)slot; never("line_global"); return NULL; }
uint64_t c_equal(const char *a, uint64_t unused, const char *b) { (void)a; (void)unused; (void)b; never("c_equal"); return 0; }

int main(void) {
    arena = pages(ARENA);
    out = pages(OUT);
    uint32_t head[2];
    static uint8_t text[16 << 20];
    while (fread(head, 4, 2, stdin) == 2) {
        uint32_t n = head[1];
        if (n > sizeof text || fread(text, 1, n, stdin) != n) { fprintf(stderr, "a text ends early or is too long\n"); return 2; }
        memset(arena, 0, used);
        used = 0;
        memset(g_ctx, 0, sizeof g_ctx);
        CTX64(CTX_OUT_PTR) = (uint64_t)out;
        CTX64(CTX_OUT_CAP) = OUT;
        out_bytes(text, n);
        int64_t status = toon_answer(head[0] & 1, head[0] >> 1 & 1);
        uint32_t made[2] = { status ? 0xffffffffu : (uint32_t)CTX64(CTX_OUT_LEN), status ? 0 : (uint32_t)CTX64(CTX_NOTE + 8) };
        fwrite(made, 4, 2, stdout);
        if (!status) {
            fwrite((void *)CTX64(CTX_OUT_PTR), 1, made[0], stdout);
            fwrite((void *)CTX64(CTX_NOTE), 1, made[1], stdout);
        }
    }
    return 0;
}
