/* tables.c: test harness for tables.S (change_issue, change_comment, change_done).
 * Links directly with real tables.o, export.o, jsonl.o, record.o, db.o, btree.o, kern.o, text.o, sha256.o, shablock.o.
 * Usage:
 *   ./tables_test <path-to-seeded-beads.db> [mode]
 * Modes:
 *   (default): runs full suite (create, comment, update, epic+hierarchy+blocked_cache, close, reopen, delete, NOT_MINE checks)
 *              and flushes mutated DBs to <path>.step1..5 plus <path>.out.jsonl for sqlite3 integrity_check & br read-back.
 */
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include "api.h"
#include "db.h"
#include "page.h"

/* ---- Minimal runtime stand-in (test only, never in br/arm-64) ---- */
uint8_t g_ctx[CTX_SIZE];
static uint8_t *g_arena_base;
static size_t g_arena_size = 64u * 1024u * 1024u;

static void rt_init(void) {
    memset(g_ctx, 0, sizeof(g_ctx));
    if (!g_arena_base) {
        g_arena_base = (uint8_t *)mmap(NULL, g_arena_size, PROT_READ | PROT_WRITE,
                                       MAP_PRIVATE | MAP_ANON, -1, 0);
        if (g_arena_base == MAP_FAILED) { perror("mmap arena"); exit(2); }
    }
    *(uint8_t **)(g_ctx + CTX_ARENA_CUR) = g_arena_base;
    *(uint8_t **)(g_ctx + CTX_ARENA_END) = g_arena_base + g_arena_size;
    size_t cap = 4u * 1024u * 1024u;
    uint8_t *out = (uint8_t *)calloc(1, cap);
    if (!out) { perror("calloc out"); exit(2); }
    *(uint8_t **)(g_ctx + CTX_OUT_PTR) = out;
    *(uint64_t *)(g_ctx + CTX_OUT_LEN) = 0;
    *(uint64_t *)(g_ctx + CTX_OUT_CAP) = cap;
}

static void rt_reset_arena(void) {
    uint8_t *cur = *(uint8_t **)(g_ctx + CTX_ARENA_CUR);
    size_t used = (size_t)(cur - g_arena_base);
    if (used > 0) memset(g_arena_base, 0, used);
    *(uint8_t **)(g_ctx + CTX_ARENA_CUR) = g_arena_base;
    *(uint64_t *)(g_ctx + CTX_OUT_LEN) = 0;
}

void *arena_alloc(uint64_t size) {
    uint64_t align = (size + 15u) & ~15u;
    if (align == 0) align = 16;
    uint8_t *cur = *(uint8_t **)(g_ctx + CTX_ARENA_CUR);
    uint8_t *end = *(uint8_t **)(g_ctx + CTX_ARENA_END);
    if (cur + align > end) { fprintf(stderr, "arena OOM\n"); abort(); }
    *(uint8_t **)(g_ctx + CTX_ARENA_CUR) = cur + align;
    return cur;
}

void out_bytes(const void *p, uint64_t n) {
    uint8_t *ptr = *(uint8_t **)(g_ctx + CTX_OUT_PTR);
    uint64_t len = *(uint64_t *)(g_ctx + CTX_OUT_LEN);
    uint64_t cap = *(uint64_t *)(g_ctx + CTX_OUT_CAP);
    if (len + n > cap) {
        while (len + n > cap) cap *= 2;
        ptr = (uint8_t *)realloc(ptr, cap);
        if (!ptr) abort();
        *(uint8_t **)(g_ctx + CTX_OUT_PTR) = ptr;
        *(uint64_t *)(g_ctx + CTX_OUT_CAP) = cap;
    }
    if (n > 0) memcpy(ptr + len, p, n);
    *(uint64_t *)(g_ctx + CTX_OUT_LEN) = len + n;
}

int64_t file_map(const char *path, STR *out) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) return -(int64_t)errno;
    struct stat st;
    if (fstat(fd, &st) < 0) { int e = errno; close(fd); return -(int64_t)e; }
    if (st.st_size == 0) {
        close(fd);
        out->p = (const uint8_t *)"";
        out->n = 0;
        return 0;
    }
    void *m = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    int e = errno;
    close(fd);
    if (m == MAP_FAILED) return -(int64_t)e;
    out->p = (const uint8_t *)m;
    out->n = (uint64_t)st.st_size;
    return 0;
}

static const char *g_override_env_name = NULL;
static const char *g_override_env_val = NULL;

const char *env_find(const char *name) {
    if (g_override_env_name && strcmp(name, g_override_env_name) == 0)
        return g_override_env_val;
    size_t klen = strlen(name);
    if (klen > 0 && name[klen - 1] == '=') klen--;
    char buf[128];
    if (klen >= sizeof(buf)) return NULL;
    memcpy(buf, name, klen);
    buf[klen] = '\0';
    return getenv(buf);
}

int64_t sys_open(const char *path, uint64_t flags, uint64_t mode) {
    int fd = open(path, (int)flags, (mode_t)mode);
    return fd < 0 ? -(int64_t)errno : (int64_t)fd;
}
int64_t sys_close(int64_t fd) {
    return close((int)fd) < 0 ? -(int64_t)errno : 0;
}
int64_t sys_fstat(int64_t fd, void *st) {
    return fstat((int)fd, (struct stat *)st) < 0 ? -(int64_t)errno : 0;
}
int64_t sys_mmap(uint64_t len, uint64_t prot, uint64_t flags, int64_t fd) {
    void *m = mmap(NULL, (size_t)len, (int)prot, (int)flags, (int)fd, 0);
    return m == MAP_FAILED ? -(int64_t)errno : (int64_t)(uintptr_t)m;
}

int64_t issue_text(const ISSUE *issue, uint64_t offset, STR *out) {
    const uint8_t *base = (const uint8_t *)issue;
    STR s;
    memcpy(&s, base + offset, sizeof(STR));
    uint64_t raw = *(const uint64_t *)(base + I_RAW);
    if (s.p && ((raw >> (offset >> 4)) & 1u)) {
        return json_unescape(s.p, s.n, out);
    }
    *out = s;
    return 0;
}

/* ---- Helpers ---- */
static int g_checks = 0, g_fails = 0;
#define CHECK(cond, msg) do { \
    g_checks++; \
    if (!(cond)) { fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); g_fails++; } \
} while (0)

static STR mkstr(const char *s) {
    STR r = { (const uint8_t *)s, s ? strlen(s) : 0 };
    return r;
}

static void put_str(uint8_t *base, size_t off, const char *s) {
    STR v = mkstr(s);
    memcpy(base + off, &v, sizeof(STR));
}

static void init_base_issue(uint8_t *iss, const char *id, const char *title,
                            const char *status, uint32_t prio, const char *type,
                            const char *created_at, const char *updated_at) {
    memset(iss, 0, ISSUE_SIZE);
    put_str(iss, I_ID, id);
    put_str(iss, I_TITLE, title);
    put_str(iss, I_STATUS, status);
    *(uint32_t *)(iss + I_PRIORITY) = prio;
    put_str(iss, I_TYPE, type);
    put_str(iss, I_CREATED_AT, created_at);
    put_str(iss, I_UPDATED_AT, updated_at);
    put_str(iss, I_CREATED_BY, "tester");
    put_str(iss, I_SOURCE_REPO, ".");
    *(int64_t *)(iss + I_DEFER_SEC) = INT64_MIN;
}

/* Flush pager dirty pages directly to a standalone SQLite DB file (merging base DB + WAL + dirty copies). */
static int flush_pager(PAGER *pager, const DB *db, const char *out_path) {
    uint64_t ps = pager->page_size;
    uint32_t pc = pager->page_count;
    /* beside it, then renamed: `db` still maps the old file, and a page of a file that was cut can't be read any more */
    char fresh[1024];
    snprintf(fresh, sizeof(fresh), "%s-new", out_path);
    int fd = open(fresh, O_RDWR | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) { perror("open flush"); return -1; }
    for (uint32_t p = 1; p <= pc; p++) {
        const uint8_t *buf = NULL;
        if (p < pager->cap && pager->pages && pager->pages[p]) {
            buf = pager->pages[p];
        } else {
            buf = db_page(db, p);
        }
        if (!buf) { fprintf(stderr, "missing page %u\n", p); close(fd); return -1; }
        ssize_t w = pwrite(fd, buf, ps, (off_t)(p - 1) * (off_t)ps);
        if (w != (ssize_t)ps) { perror("pwrite"); close(fd); return -1; }
    }
    /* Sync header db_size (bytes 28..31) & file_change_counter if needed */
    uint8_t hdr[100];
    if (pread(fd, hdr, 100, 0) != 100) { close(fd); return -1; }
    uint32_t fcc = ((uint32_t)hdr[24] << 24) | ((uint32_t)hdr[25] << 16) |
                   ((uint32_t)hdr[26] << 8) | (uint32_t)hdr[27];
    fcc++;
    hdr[24] = (uint8_t)(fcc >> 24); hdr[25] = (uint8_t)(fcc >> 16);
    hdr[26] = (uint8_t)(fcc >> 8);  hdr[27] = (uint8_t)(fcc);
    hdr[28] = (uint8_t)(pc >> 24);  hdr[29] = (uint8_t)(pc >> 16);
    hdr[30] = (uint8_t)(pc >> 8);   hdr[31] = (uint8_t)(pc);
    hdr[92] = hdr[24]; hdr[93] = hdr[25]; hdr[94] = hdr[26]; hdr[95] = hdr[27];
    if (pwrite(fd, hdr, 100, 0) != 100) { close(fd); return -1; }
    close(fd);
    if (rename(fresh, out_path) != 0) { perror("rename"); return -1; }
    /* Remove any stale -wal / -shm beside out_path */
    char side[1024];
    snprintf(side, sizeof(side), "%s-wal", out_path); unlink(side);
    snprintf(side, sizeof(side), "%s-shm", out_path); unlink(side);
    return 0;
}

static int write_bytes(const char *path, const uint8_t *p, uint64_t n) {
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) return -1;
    ssize_t w = write(fd, p, n);
    close(fd);
    return (w == (ssize_t)n) ? 0 : -1;
}

static int export_and_finish(CHANGE *ch, const char *jsonl_path,
                             const ISSUE *const *changed, uint64_t count) {
    STR old_file = { NULL, 0 };
    if (file_map(jsonl_path, &old_file) != 0) {
        old_file.p = NULL;
        old_file.n = 0;
    }
    STR new_file = { NULL, 0 };
    int64_t rc = export_file(&old_file, changed, count, &new_file);
    if (rc != 0) return (int)rc;
    uint8_t fh[32];
    jsonl_content_hash(new_file.p, new_file.n, fh);
    rc = change_done(ch, fh);
    if (rc != 0) return (int)rc;
    if (write_bytes(jsonl_path, new_file.p, new_file.n) != 0) return -2;
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: %s <beads.db> <issues.jsonl>\n", argv[0]);
        return 2;
    }
    const char *db_path = argv[1];
    const char *jsonl_path = argv[2];
    rt_init();

    DB db;
    PAGER pager;
    CHANGE ch;
    int64_t rc;

    /* ---- Standalone modes on an already-seeded DB ---- */
    if (argc >= 4 && strcmp(argv[3], "--reopen-blk") == 0) {
        memset(&db, 0, sizeof(db));
        CHECK(db_open(db_path, &db) == 0, "reopen-blk db_open");
        CHECK(pager_open(&db, &pager) == 0, "reopen-blk pager_open");
        memset(&ch, 0, sizeof(ch));
        ch.pager = &pager; ch.db = &db;
        ch.actor = mkstr("tester");
        ch.now.sec = 1798336280; ch.now.ns = 0;
        uint8_t blk_c[ISSUE_SIZE], blk_r[ISSUE_SIZE];
        init_base_issue(blk_c, "bd-blk", "Blocker issue", "closed", 1, "task",
                        "2026-12-27T01:50:50Z", "2026-12-27T01:51:00Z");
        put_str(blk_c, I_CLOSED_AT, "2026-12-27T01:51:00Z");
        put_str(blk_c, I_CLOSE_REASON, "Shipped");
        *(uint32_t *)(blk_c + I_BITS) |= IB_TERMINAL;
        memcpy(blk_r, blk_c, ISSUE_SIZE);
        put_str(blk_r, I_STATUS, "open");
        put_str(blk_r, I_CLOSED_AT, NULL);
        put_str(blk_r, I_CLOSE_REASON, "");
        put_str(blk_r, I_UPDATED_AT, "2026-12-27T01:51:20Z");
        *(uint32_t *)(blk_r + I_BITS) &= ~IB_TERMINAL;
        CHECK(change_issue(&ch, (const ISSUE *)blk_c, (const ISSUE *)blk_r) == 0, "reopen bd-blk clears close_metadata");
        const ISSUE *pr[1] = { (const ISSUE *)blk_r };
        CHECK(export_and_finish(&ch, jsonl_path, pr, 1) == 0, "reopen-blk change_done");
        CHECK(flush_pager(&pager, &db, db_path) == 0, "reopen-blk flush");
        printf("tables.c (--reopen-blk): %d checks, %d failures\n", g_checks, g_fails);
        return g_fails ? 1 : 0;
    }
    if (argc >= 4 && strcmp(argv[3], "--refuse-exempt") == 0) {
        memset(&db, 0, sizeof(db));
        CHECK(db_open(db_path, &db) == 0, "exempt db_open");
        CHECK(pager_open(&db, &pager) == 0, "exempt pager_open");
        memset(&ch, 0, sizeof(ch));
        ch.pager = &pager; ch.db = &db;
        ch.actor = mkstr("tester");
        ch.now.sec = 1798336285; ch.now.ns = 0;
        uint8_t blk_o[ISSUE_SIZE], blk_ip[ISSUE_SIZE];
        init_base_issue(blk_o, "bd-blk", "Blocker issue", "open", 1, "task",
                        "2026-12-27T01:50:50Z", "2026-12-27T01:51:20Z");
        memcpy(blk_ip, blk_o, ISSUE_SIZE);
        put_str(blk_ip, I_STATUS, "in_progress");
        put_str(blk_ip, I_UPDATED_AT, "2026-12-27T01:51:25Z");
        CHECK(change_issue(&ch, (const ISSUE *)blk_o, (const ISSUE *)blk_ip) == NOT_MINE, "refuse status change with capacity_exemptions");
        CHECK(pager.ndirty == 0, "capacity_exemptions leaves pager clean");
        printf("tables.c (--refuse-exempt): %d checks, %d failures\n", g_checks, g_fails);
        return g_fails ? 1 : 0;
    }
    if (argc >= 4 && strcmp(argv[3], "--stress") == 0) {
        memset(&db, 0, sizeof(db));
        CHECK(db_open(db_path, &db) == 0, "stress db_open");
        CHECK(pager_open(&db, &pager) == 0, "stress pager_open");
        memset(&ch, 0, sizeof(ch));
        ch.pager = &pager; ch.db = &db;
        ch.actor = mkstr("tester");
        ch.now.sec = 1798336300; ch.now.ns = 0;
        const ISSUE *ptrs[150];
        uint8_t *pool = (uint8_t *)calloc(150, ISSUE_SIZE);
        char ids[150][16];
        char titles[150][64];
        uint8_t deps_pool[150][DEP_SIZE];
        memset(deps_pool, 0, sizeof(deps_pool));
        for (int i = 0; i < 150; i++) {
            snprintf(ids[i], sizeof(ids[i]), "bd-s%03d", i);
            snprintf(titles[i], sizeof(titles[i]), "Stress issue number %03d with padding text", i);
            uint8_t *it = pool + (size_t)i * ISSUE_SIZE;
            init_base_issue(it, ids[i], titles[i], "open", (uint32_t)(i % 5),
                            (i % 10 == 0) ? "epic" : "task",
                            "2026-12-27T01:51:40Z", "2026-12-27T01:51:40Z");
            if (i > 0) {
                put_str(deps_pool[i], D_ISSUE_ID, ids[i]);
                put_str(deps_pool[i], D_TARGET, ids[i - 1]);
                put_str(deps_pool[i], D_TYPE, (i % 3 == 0) ? "parent-child" : "blocks");
                put_str(deps_pool[i], D_CREATED_AT, "2026-12-27T01:51:40Z");
                put_str(deps_pool[i], D_CREATED_BY, "tester");
                put_str(deps_pool[i], D_METADATA, "{}");
                *(uint8_t **)(it + I_DEPS) = deps_pool[i];
                *(uint32_t *)(it + I_NDEPS) = 1;
            }
            CHECK(change_issue(&ch, NULL, (const ISSUE *)it) == 0, "stress create");
            ptrs[i] = (const ISSUE *)it;
        }
        CHECK(export_and_finish(&ch, jsonl_path, ptrs, 150) == 0, "stress change_done");
        CHECK(flush_pager(&pager, &db, db_path) == 0, "stress flush");
        free(pool);
        printf("tables.c (--stress): %d checks, %d failures\n", g_checks, g_fails);
        return g_fails ? 1 : 0;
    }

    /* ---- Step 1: CREATE root issue bd-t01 with labels ["alpha", "beta"] ---- */
    memset(&db, 0, sizeof(db));
    rc = db_open(db_path, &db);
    CHECK(rc == 0, "step1 db_open");
    if (rc != 0) return 1;
    rc = pager_open(&db, &pager);
    CHECK(rc == 0, "step1 pager_open");

    memset(&ch, 0, sizeof(ch));
    ch.pager = &pager;
    ch.db = &db;
    ch.actor = mkstr("tester");
    ch.now.sec = 1798336230; /* 2026-12-27T01:50:30Z */
    ch.now.ns = 123456000;

    uint8_t iss1[ISSUE_SIZE];
    init_base_issue(iss1, "bd-t01", "First issue", "open", 1, "task",
                    "2026-12-27T01:50:30.123456Z", "2026-12-27T01:50:30.123456Z");
    STR lbls1[2] = { mkstr("alpha"), mkstr("beta") };
    *(STR **)(iss1 + I_LABELS) = lbls1;
    *(uint32_t *)(iss1 + I_NLABELS) = 2;

    rc = change_issue(&ch, NULL, (const ISSUE *)iss1);
    CHECK(rc == 0, "step1 change_issue create bd-t01");
    const ISSUE *p1[1] = { (const ISSUE *)iss1 };
    rc = export_and_finish(&ch, jsonl_path, p1, 1);
    CHECK(rc == 0, "step1 change_done");
    CHECK(flush_pager(&pager, &db, db_path) == 0, "step1 flush_pager");

    /* ---- Step 2: change_comment on bd-t01 ---- */
    rt_reset_arena();
    memset(&db, 0, sizeof(db));
    CHECK(db_open(db_path, &db) == 0, "step2 db_open");
    CHECK(pager_open(&db, &pager) == 0, "step2 pager_open");
    ch.pager = &pager; ch.db = &db;
    ch.now.sec = 1798336235;
    ch.now.ns = 654321000;

    uint8_t cmt1[COMMENT_SIZE];
    memset(cmt1, 0, sizeof(cmt1));
    put_str(cmt1, C_ISSUE_ID, "bd-t01");
    put_str(cmt1, C_AUTHOR, "alice");
    put_str(cmt1, C_TEXT, "Hello world");
    put_str(cmt1, C_CREATED_AT, "2026-12-27T01:50:35Z");
    *(int64_t *)(cmt1 + C_ORDER) = 1798336235;
    uint64_t new_cid = 0;
    rc = change_comment(&ch, (const ISSUE *)iss1, (const COMMENT *)cmt1, &new_cid);
    CHECK(rc == 0, "step2 change_comment");
    CHECK(new_cid == 1, "step2 comment id == 1");

    *(int64_t *)(cmt1 + C_NUMBER) = (int64_t)new_cid;
    *(uint8_t **)(iss1 + I_COMMENTS) = cmt1;
    *(uint32_t *)(iss1 + I_NCOMMENTS) = 1;
    put_str(iss1, I_UPDATED_AT, "2026-12-27T01:50:35.654321Z");
    rc = export_and_finish(&ch, jsonl_path, p1, 1);
    CHECK(rc == 0, "step2 change_done");
    CHECK(flush_pager(&pager, &db, db_path) == 0, "step2 flush_pager");

    /* ---- Step 3: UPDATE bd-t01 (title, priority, assignee, labels add+remove) ---- */
    rt_reset_arena();
    memset(&db, 0, sizeof(db));
    CHECK(db_open(db_path, &db) == 0, "step3 db_open");
    CHECK(pager_open(&db, &pager) == 0, "step3 pager_open");
    ch.pager = &pager; ch.db = &db;
    ch.now.sec = 1798336240;
    ch.now.ns = 111000000;

    uint8_t iss1_after[ISSUE_SIZE];
    memcpy(iss1_after, iss1, ISSUE_SIZE);
    put_str(iss1_after, I_TITLE, "Updated title");
    *(uint32_t *)(iss1_after + I_PRIORITY) = 2;
    put_str(iss1_after, I_ASSIGNEE, "bob");
    put_str(iss1_after, I_UPDATED_AT, "2026-12-27T01:50:40.111Z");
    STR lbls2[2] = { mkstr("beta"), mkstr("urg") };
    *(STR **)(iss1_after + I_LABELS) = lbls2;
    *(uint32_t *)(iss1_after + I_NLABELS) = 2;

    rc = change_issue(&ch, (const ISSUE *)iss1, (const ISSUE *)iss1_after);
    CHECK(rc == 0, "step3 change_issue update bd-t01");
    const ISSUE *p1a[1] = { (const ISSUE *)iss1_after };
    rc = export_and_finish(&ch, jsonl_path, p1a, 1);
    CHECK(rc == 0, "step3 change_done");
    CHECK(flush_pager(&pager, &db, db_path) == 0, "step3 flush_pager");

    /* ---- Step 4: CREATE epic bd-ep1, blocker bd-blk, child bd-ep1.1, grandchild bd-ep1.1.1 ---- */
    rt_reset_arena();
    memset(&db, 0, sizeof(db));
    CHECK(db_open(db_path, &db) == 0, "step4 db_open");
    CHECK(pager_open(&db, &pager) == 0, "step4 pager_open");
    ch.pager = &pager; ch.db = &db;
    ch.now.sec = 1798336250;
    ch.now.ns = 0;

    uint8_t blk[ISSUE_SIZE], ep1[ISSUE_SIZE], ch1[ISSUE_SIZE], gch1[ISSUE_SIZE];
    init_base_issue(blk, "bd-blk", "Blocker issue", "open", 1, "task",
                    "2026-12-27T01:50:50Z", "2026-12-27T01:50:50Z");
    CHECK(change_issue(&ch, NULL, (const ISSUE *)blk) == 0, "step4 create bd-blk");

    init_base_issue(ep1, "bd-ep1", "Epic issue", "open", 1, "epic",
                    "2026-12-27T01:50:50Z", "2026-12-27T01:50:50Z");
    uint8_t dep_ep[DEP_SIZE];
    memset(dep_ep, 0, sizeof(dep_ep));
    put_str(dep_ep, D_ISSUE_ID, "bd-ep1");
    put_str(dep_ep, D_TARGET, "bd-blk");
    put_str(dep_ep, D_TYPE, "blocks");
    put_str(dep_ep, D_CREATED_AT, "2026-12-27T01:50:50Z");
    put_str(dep_ep, D_CREATED_BY, "tester");
    put_str(dep_ep, D_METADATA, "{}");
    *(uint8_t **)(ep1 + I_DEPS) = dep_ep;
    *(uint32_t *)(ep1 + I_NDEPS) = 1;
    CHECK(change_issue(&ch, NULL, (const ISSUE *)ep1) == 0, "step4 create bd-ep1");

    init_base_issue(ch1, "bd-ep1.1", "Child task", "open", 2, "task",
                    "2026-12-27T01:50:50Z", "2026-12-27T01:50:50Z");
    uint8_t dep_ch[DEP_SIZE];
    memset(dep_ch, 0, sizeof(dep_ch));
    put_str(dep_ch, D_ISSUE_ID, "bd-ep1.1");
    put_str(dep_ch, D_TARGET, "bd-ep1");
    put_str(dep_ch, D_TYPE, "parent-child");
    put_str(dep_ch, D_CREATED_AT, "2026-12-27T01:50:50Z");
    put_str(dep_ch, D_CREATED_BY, "tester");
    put_str(dep_ch, D_METADATA, "{}");
    *(uint8_t **)(ch1 + I_DEPS) = dep_ch;
    *(uint32_t *)(ch1 + I_NDEPS) = 1;
    CHECK(change_issue(&ch, NULL, (const ISSUE *)ch1) == 0, "step4 create bd-ep1.1");

    init_base_issue(gch1, "bd-ep1.1.1", "Grandchild task", "open", 2, "task",
                    "2026-12-27T01:50:50Z", "2026-12-27T01:50:50Z");
    uint8_t dep_gch[DEP_SIZE];
    memset(dep_gch, 0, sizeof(dep_gch));
    put_str(dep_gch, D_ISSUE_ID, "bd-ep1.1.1");
    put_str(dep_gch, D_TARGET, "bd-ep1.1");
    put_str(dep_gch, D_TYPE, "parent-child");
    put_str(dep_gch, D_CREATED_AT, "2026-12-27T01:50:50Z");
    put_str(dep_gch, D_CREATED_BY, "tester");
    put_str(dep_gch, D_METADATA, "{}");
    *(uint8_t **)(gch1 + I_DEPS) = dep_gch;
    *(uint32_t *)(gch1 + I_NDEPS) = 1;
    CHECK(change_issue(&ch, NULL, (const ISSUE *)gch1) == 0, "step4 create bd-ep1.1.1");

    const ISSUE *p4[4] = { (const ISSUE *)blk, (const ISSUE *)ep1, (const ISSUE *)ch1, (const ISSUE *)gch1 };
    rc = export_and_finish(&ch, jsonl_path, p4, 4);
    CHECK(rc == 0, "step4 change_done");
    CHECK(flush_pager(&pager, &db, db_path) == 0, "step4 flush_pager");

    /* Snapshot step4 DB for blocked-cache verification before closing */
    char snap4[1024];
    snprintf(snap4, sizeof(snap4), "%s.snap4", db_path);
    CHECK(flush_pager(&pager, &db, snap4) == 0, "step4 snap4");

    /* ---- Step 5: CLOSE bd-blk -> CLOSE bd-ep1.1 -> REOPEN bd-ep1.1 -> DELETE bd-ep1.1.1 ---- */
    rt_reset_arena();
    memset(&db, 0, sizeof(db));
    CHECK(db_open(db_path, &db) == 0, "step5 db_open");
    CHECK(pager_open(&db, &pager) == 0, "step5 pager_open");
    ch.pager = &pager; ch.db = &db;
    ch.now.sec = 1798336260;
    ch.now.ns = 0;

    uint8_t blk_c[ISSUE_SIZE];
    memcpy(blk_c, blk, ISSUE_SIZE);
    put_str(blk_c, I_STATUS, "closed");
    put_str(blk_c, I_CLOSED_AT, "2026-12-27T01:51:00Z");
    put_str(blk_c, I_CLOSE_REASON, "Shipped");
    put_str(blk_c, I_UPDATED_AT, "2026-12-27T01:51:00Z");
    *(uint32_t *)(blk_c + I_BITS) |= IB_TERMINAL;
    CHECK(change_issue(&ch, (const ISSUE *)blk, (const ISSUE *)blk_c) == 0, "step5 close bd-blk");

    uint8_t ch1_c[ISSUE_SIZE];
    memcpy(ch1_c, ch1, ISSUE_SIZE);
    put_str(ch1_c, I_STATUS, "closed");
    put_str(ch1_c, I_CLOSED_AT, "2026-12-27T01:51:00Z");
    put_str(ch1_c, I_CLOSE_REASON, "Done child");
    put_str(ch1_c, I_UPDATED_AT, "2026-12-27T01:51:00Z");
    *(uint32_t *)(ch1_c + I_BITS) |= IB_TERMINAL;
    CHECK(change_issue(&ch, (const ISSUE *)ch1, (const ISSUE *)ch1_c) == 0, "step5 close bd-ep1.1");

    uint8_t ch1_r[ISSUE_SIZE];
    memcpy(ch1_r, ch1_c, ISSUE_SIZE);
    put_str(ch1_r, I_STATUS, "open");
    put_str(ch1_r, I_CLOSED_AT, NULL);
    put_str(ch1_r, I_CLOSE_REASON, "");
    put_str(ch1_r, I_UPDATED_AT, "2026-12-27T01:51:01Z");
    *(uint32_t *)(ch1_r + I_BITS) &= ~IB_TERMINAL;
    ch.now.sec = 1798336261;
    CHECK(change_issue(&ch, (const ISSUE *)ch1_c, (const ISSUE *)ch1_r) == 0, "step5 reopen bd-ep1.1");

    uint8_t gch1_d[ISSUE_SIZE];
    memcpy(gch1_d, gch1, ISSUE_SIZE);
    put_str(gch1_d, I_STATUS, "tombstone");
    put_str(gch1_d, I_DELETED_AT, "2026-12-27T01:51:02Z");
    put_str(gch1_d, I_DELETED_BY, "tester");
    put_str(gch1_d, I_DELETE_REASON, "Cleanup");
    put_str(gch1_d, I_ORIGINAL_TYPE, "task");
    put_str(gch1_d, I_UPDATED_AT, "2026-12-27T01:51:02Z");
    *(uint32_t *)(gch1_d + I_BITS) |= IB_TERMINAL;
    *(uint8_t **)(gch1_d + I_DEPS) = NULL;
    *(uint32_t *)(gch1_d + I_NDEPS) = 0;
    ch.now.sec = 1798336262;
    CHECK(change_issue(&ch, (const ISSUE *)gch1, (const ISSUE *)gch1_d) == 0, "step5 delete bd-ep1.1.1");

    const ISSUE *p5[3] = { (const ISSUE *)blk_c, (const ISSUE *)ch1_r, (const ISSUE *)gch1_d };
    rc = export_and_finish(&ch, jsonl_path, p5, 3);
    CHECK(rc == 0, "step5 change_done");
    CHECK(flush_pager(&pager, &db, db_path) == 0, "step5 flush_pager");

    /* ---- Step 6: NOT_MINE pre-flight checks (must leave pager.ndirty == 0!) ---- */
    rt_reset_arena();
    memset(&db, 0, sizeof(db));
    CHECK(db_open(db_path, &db) == 0, "step6 db_open");
    CHECK(pager_open(&db, &pager) == 0, "step6 pager_open");
    ch.pager = &pager; ch.db = &db;

    /* 6a: duplicate ID on create */
    CHECK(change_issue(&ch, NULL, (const ISSUE *)iss1) == NOT_MINE, "refuse duplicate id");
    CHECK(pager.ndirty == 0, "dup id leaves pager clean");

    /* 6b: closed without closed_at (CHECK constraint) */
    uint8_t bad_c[ISSUE_SIZE];
    init_base_issue(bad_c, "bd-bad1", "Bad closed", "closed", 2, "task",
                    "2026-12-27T01:51:00Z", "2026-12-27T01:51:00Z");
    CHECK(change_issue(&ch, NULL, (const ISSUE *)bad_c) == NOT_MINE, "refuse closed without closed_at");
    CHECK(pager.ndirty == 0, "bad closed leaves pager clean");

    /* 6c: missing dep target */
    uint8_t bad_d[ISSUE_SIZE];
    init_base_issue(bad_d, "bd-bad2", "Bad dep", "open", 2, "task",
                    "2026-12-27T01:51:00Z", "2026-12-27T01:51:00Z");
    uint8_t d_miss[DEP_SIZE];
    memset(d_miss, 0, sizeof(d_miss));
    put_str(d_miss, D_ISSUE_ID, "bd-bad2");
    put_str(d_miss, D_TARGET, "bd-nonexistent");
    put_str(d_miss, D_TYPE, "blocks");
    *(uint8_t **)(bad_d + I_DEPS) = d_miss;
    *(uint32_t *)(bad_d + I_NDEPS) = 1;
    CHECK(change_issue(&ch, NULL, (const ISSUE *)bad_d) == NOT_MINE, "refuse missing dep target");
    CHECK(pager.ndirty == 0, "missing dep leaves pager clean");

    /* 6d: self dependency */
    put_str(d_miss, D_TARGET, "bd-bad2");
    CHECK(change_issue(&ch, NULL, (const ISSUE *)bad_d) == NOT_MINE, "refuse self dep");
    CHECK(pager.ndirty == 0, "self dep leaves pager clean");

    /* 6e: BR_AGENT_NAME set -> NOT_MINE */
    uint8_t ok_new[ISSUE_SIZE];
    init_base_issue(ok_new, "bd-ok9", "With agent env", "open", 2, "task",
                    "2026-12-27T01:51:00Z", "2026-12-27T01:51:00Z");
    g_override_env_name = "BR_AGENT_NAME=";
    g_override_env_val = "bot-1";
    CHECK(change_issue(&ch, NULL, (const ISSUE *)ok_new) == NOT_MINE, "refuse BR_AGENT_NAME");
    CHECK(pager.ndirty == 0, "BR_AGENT_NAME leaves pager clean");
    g_override_env_name = NULL;
    g_override_env_val = NULL;

    /* 6f: comment on tombstone -> NOT_MINE */
    uint64_t cid_bad = 0;
    CHECK(change_comment(&ch, (const ISSUE *)gch1_d, (const COMMENT *)cmt1, &cid_bad) == NOT_MINE,
          "refuse comment on tombstone");
    CHECK(pager.ndirty == 0, "comment on tombstone leaves pager clean");

    /* ---- Step 7: All 9 partial issues indexes + thread_id dep + prerequisites + wisp ---- */
    rt_reset_arena();
    memset(&db, 0, sizeof(db));
    CHECK(db_open(db_path, &db) == 0, "step7 db_open");
    CHECK(pager_open(&db, &pager) == 0, "step7 pager_open");
    ch.pager = &pager; ch.db = &db;
    ch.now.sec = 1798336270;
    ch.now.ns = 0;

    uint8_t full1[ISSUE_SIZE];
    init_base_issue(full1, "bd-full", "Full indexed issue", "open", 0, "feature",
                    "2026-12-27T01:51:10Z", "2026-12-27T01:51:10Z");
    put_str(full1, I_ASSIGNEE, "carol");
    put_str(full1, I_DUE_AT, "2027-01-01T00:00:00Z");
    put_str(full1, I_DEFER_UNTIL, "2027-01-02T00:00:00Z");
    put_str(full1, I_EXTERNAL_REF, "gh-999");
    put_str(full1, I_PREREQUISITES, "Step 1\nStep 2");
    put_str(full1, I_AGENT_CONTEXT, "{\"k\":1}");
    *(int64_t *)(full1 + I_MINUTES) = 45;
    *(uint32_t *)(full1 + I_BITS) |= (IB_PINNED | IB_TEMPLATE | IB_MINUTES);
    uint8_t fdeps[2 * DEP_SIZE];
    memset(fdeps, 0, sizeof(fdeps));
    put_str(fdeps, D_ISSUE_ID, "bd-full");
    put_str(fdeps, D_TARGET, "bd-t01");
    put_str(fdeps, D_TYPE, "conditional-blocks");
    put_str(fdeps, D_CREATED_AT, "2026-12-27T01:51:10Z");
    put_str(fdeps, D_CREATED_BY, "tester");
    put_str(fdeps, D_METADATA, "{\"a\":1}");
    put_str(fdeps, D_THREAD, "thr-1");
    put_str(fdeps + DEP_SIZE, D_ISSUE_ID, "bd-full");
    put_str(fdeps + DEP_SIZE, D_TARGET, "external:other:1");
    put_str(fdeps + DEP_SIZE, D_TYPE, "waits-for");
    put_str(fdeps + DEP_SIZE, D_CREATED_AT, "2026-12-27T01:51:10Z");
    put_str(fdeps + DEP_SIZE, D_CREATED_BY, "tester");
    put_str(fdeps + DEP_SIZE, D_METADATA, "{}");
    *(uint8_t **)(full1 + I_DEPS) = fdeps;
    *(uint32_t *)(full1 + I_NDEPS) = 2;
    CHECK(change_issue(&ch, NULL, (const ISSUE *)full1) == 0, "step7 create bd-full");

    /* Update bd-full: flip pinned/template -> 0 (enters ready & active partial indexes),
     * change external_ref, clear due_at/defer_until/assignee, swap deps */
    uint8_t full2[ISSUE_SIZE];
    memcpy(full2, full1, ISSUE_SIZE);
    put_str(full2, I_ASSIGNEE, NULL);
    put_str(full2, I_DUE_AT, NULL);
    put_str(full2, I_DEFER_UNTIL, NULL);
    put_str(full2, I_EXTERNAL_REF, "gh-1000");
    put_str(full2, I_UPDATED_AT, "2026-12-27T01:51:11Z");
    *(uint32_t *)(full2 + I_BITS) &= ~(uint32_t)(IB_PINNED | IB_TEMPLATE);
    uint8_t fdep_rel[DEP_SIZE];
    memset(fdep_rel, 0, sizeof(fdep_rel));
    put_str(fdep_rel, D_ISSUE_ID, "bd-full");
    put_str(fdep_rel, D_TARGET, "bd-t01");
    put_str(fdep_rel, D_TYPE, "related");
    put_str(fdep_rel, D_CREATED_AT, "2026-12-27T01:51:11Z");
    put_str(fdep_rel, D_CREATED_BY, "tester");
    put_str(fdep_rel, D_METADATA, "{}");
    *(uint8_t **)(full2 + I_DEPS) = fdep_rel;
    *(uint32_t *)(full2 + I_NDEPS) = 1;
    ch.now.sec = 1798336271;
    CHECK(change_issue(&ch, (const ISSUE *)full1, (const ISSUE *)full2) == 0, "step7 update bd-full");

    /* Create ephemeral wisp: enters idx_issues_ephemeral, skipped from export_hashes & jsonl_row_hashes */
    uint8_t wisp1[ISSUE_SIZE];
    init_base_issue(wisp1, "bd-wisp-1", "Ephemeral wisp", "open", 2, "task",
                    "2026-12-27T01:51:11Z", "2026-12-27T01:51:11Z");
    *(uint32_t *)(wisp1 + I_BITS) |= IB_WISP;
    CHECK(change_issue(&ch, NULL, (const ISSUE *)wisp1) == 0, "step7 create wisp");

    const ISSUE *p7[1] = { (const ISSUE *)full2 };
    CHECK(export_and_finish(&ch, jsonl_path, p7, 1) == 0, "step7 change_done");
    CHECK(flush_pager(&pager, &db, db_path) == 0, "step7 flush_pager");

    /* Duplicate external_ref check (on create AND update) */
    rt_reset_arena();
    memset(&db, 0, sizeof(db));
    CHECK(db_open(db_path, &db) == 0, "step7b db_open");
    CHECK(pager_open(&db, &pager) == 0, "step7b pager_open");
    ch.pager = &pager; ch.db = &db;
    uint8_t dup_ext[ISSUE_SIZE];
    init_base_issue(dup_ext, "bd-dupext", "Dup ext", "open", 2, "task",
                    "2026-12-27T01:51:12Z", "2026-12-27T01:51:12Z");
    put_str(dup_ext, I_EXTERNAL_REF, "gh-1000");
    CHECK(change_issue(&ch, NULL, (const ISSUE *)dup_ext) == NOT_MINE, "refuse dup external_ref on create");
    CHECK(pager.ndirty == 0, "dup external_ref create leaves pager clean");
    uint8_t upd_ext[ISSUE_SIZE];
    memcpy(upd_ext, iss1_after, ISSUE_SIZE);
    put_str(upd_ext, I_EXTERNAL_REF, "gh-1000");
    CHECK(change_issue(&ch, (const ISSUE *)iss1_after, (const ISSUE *)upd_ext) == NOT_MINE, "refuse dup external_ref on update");
    CHECK(pager.ndirty == 0, "dup external_ref update leaves pager clean");

    printf("tables.c: %d checks, %d failures\n", g_checks, g_fails);
    return g_fails ? 1 : 0;
}
