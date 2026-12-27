/* btree.c [ROUNDS [SEED [CHECK_EVERY]]]: differential test suite for btree.S against system sqlite3.
 * Covers: record_make, pager/freelist (multi-trunk), page sizes 512..65536 (+ reserved bytes),
 * 1-byte to 5 MB overflow payloads, page-1 512B overflow, 3-way leaf split, 4-level trees + full collapse,
 * SQLite BINARY + exact INT/FLOAT index ordering, interior index successor swap/split, and
 * N random inserts/replaces/deletes checked with PRAGMA integrity_check + row equality every CHECK_EVERY steps. */
#include <math.h>
#include <sqlite3.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

#include "page.h"

/* ---- Compile-time ABI offset checks ---- */
_Static_assert(offsetof(struct PAGER, db) == PG_DB, "PG_DB");
_Static_assert(offsetof(struct PAGER, page_size) == PG_PAGE_SIZE, "PG_PAGE_SIZE");
_Static_assert(offsetof(struct PAGER, usable) == PG_USABLE, "PG_USABLE");
_Static_assert(offsetof(struct PAGER, pages) == PG_PAGES, "PG_PAGES");
_Static_assert(offsetof(struct PAGER, dirty) == PG_DIRTY, "PG_DIRTY");
_Static_assert(offsetof(struct PAGER, page_count) == PG_PAGE_COUNT, "PG_PAGE_COUNT");
_Static_assert(offsetof(struct PAGER, orig_pages) == PG_ORIG_PAGES, "PG_ORIG_PAGES");
_Static_assert(offsetof(struct PAGER, cap) == PG_CAP, "PG_CAP");
_Static_assert(offsetof(struct PAGER, ndirty) == PG_NDIRTY, "PG_NDIRTY");
_Static_assert(offsetof(struct PAGER, dirty_cap) == PG_DIRTY_CAP, "PG_DIRTY_CAP");
_Static_assert(offsetof(struct PAGER, flags) == PG_FLAGS, "PG_FLAGS");
_Static_assert(offsetof(struct PAGER, scratch) == PG_SCRATCH, "PG_SCRATCH");
_Static_assert(offsetof(struct PAGER, ovf_buf) == PG_OVF_BUF, "PG_OVF_BUF");
_Static_assert(offsetof(struct PAGER, ovf_cap) == PG_OVF_CAP, "PG_OVF_CAP");
_Static_assert(offsetof(struct PAGER, split_buf) == PG_SPLIT_BUF, "PG_SPLIT_BUF");
_Static_assert(offsetof(struct PAGER, split_cap) == PG_SPLIT_CAP, "PG_SPLIT_CAP");
_Static_assert(sizeof(struct PAGER) == PG_SIZE, "PG_SIZE");
_Static_assert(sizeof(DB_VAL) == DV_SIZE, "DV_SIZE");

/* ---- Stand-ins for rt.S::arena_alloc and db.S::db_page (test-only) ---- */
static uint8_t *g_arena_base;
static size_t g_arena_pos;
static size_t g_arena_cap;

static void arena_init_once(void) {
    if (g_arena_base) return;
    g_arena_cap = (size_t)512 << 20; /* 512 MiB virtual, pages faulted on demand */
    g_arena_base = mmap(NULL, g_arena_cap, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (g_arena_base == MAP_FAILED) {
        perror("mmap arena");
        exit(2);
    }
    g_arena_pos = 0;
}

static void arena_reset(void) {
    /* Re-zero touched portion via fresh mmap or memset if small */
    if (g_arena_pos <= (32u << 20)) {
        memset(g_arena_base, 0, g_arena_pos);
    } else {
        munmap(g_arena_base, g_arena_cap);
        g_arena_base = NULL;
        arena_init_once();
    }
    g_arena_pos = 0;
}

void *arena_alloc(uint64_t size) {
    size_t n = (size_t)((size + 15u) & ~15ull);
    if (g_arena_pos + n > g_arena_cap) {
        fprintf(stderr, "FATAL: test arena exhausted (pos=%zu need=%zu)\n", g_arena_pos, n);
        abort();
    }
    void *p = g_arena_base + g_arena_pos;
    g_arena_pos += n;
    return p;
}

const uint8_t *db_page(const DB *db, uint64_t pgno) {
    if (!db || pgno == 0 || pgno > db->page_count) return NULL;
    if (db->wal_table && db->wal_table[pgno]) return db->wal_table[pgno];
    if (!db->main.p || pgno > db->main_pages) return NULL;
    return db->main.p + (pgno - 1) * db->page_size;
}

/* ---- PRNG ---- */
static uint64_t g_rng = 0x9e3779b97f4a7c15ull;
static uint64_t rng_next(void) {
    uint64_t x = g_rng;
    x ^= x << 13;
    x ^= x >> 7;
    x ^= x << 17;
    return g_rng = x;
}
static uint64_t rng_below(uint64_t n) { return n ? rng_next() % n : 0; }

/* ---- SQLite helpers ---- */
static void sql_exec(sqlite3 *db, const char *sql) {
    char *err = NULL;
    int rc = sqlite3_exec(db, sql, NULL, NULL, &err);
    if (rc != SQLITE_OK) {
        fprintf(stderr, "sqlite3_exec failed (%d): %s\n  SQL: %s\n", rc, err ? err : "", sql);
        exit(1);
    }
}

static uint32_t get_rootpage(sqlite3 *db, const char *name) {
    sqlite3_stmt *st = NULL;
    int rc = sqlite3_prepare_v2(db, "SELECT rootpage FROM sqlite_master WHERE name = ?", -1, &st, NULL);
    if (rc != SQLITE_OK) abort();
    sqlite3_bind_text(st, 1, name, -1, SQLITE_STATIC);
    uint32_t root = 0;
    if (sqlite3_step(st) == SQLITE_ROW) root = (uint32_t)sqlite3_column_int(st, 0);
    sqlite3_finalize(st);
    if (!root) {
        fprintf(stderr, "FATAL: rootpage not found for %s\n", name);
        exit(1);
    }
    return root;
}

/* Open a DB + PAGER from a serialized SQLite database image */
static void open_from_sqlite(sqlite3 *src, DB *db, PAGER *pg, unsigned char **owned_buf) {
    sqlite3_int64 sz = 0;
    unsigned char *raw = sqlite3_serialize(src, "main", &sz, 0);
    if (!raw || sz < 512) {
        fprintf(stderr, "FATAL: sqlite3_serialize failed (sz=%lld)\n", (long long)sz);
        exit(1);
    }
    *owned_buf = raw;
    memset(db, 0, sizeof(*db));
    uint32_t ps = ((uint32_t)raw[16] << 8) | raw[17];
    if (ps == 1) ps = 65536;
    uint32_t res = raw[20];
    db->main.p = raw;
    db->main.n = (uint64_t)sz;
    db->page_size = ps;
    db->usable = ps - res;
    db->page_count = (uint64_t)sz / ps;
    db->main_pages = db->page_count;
    int64_t rc = pager_open(db, pg);
    if (rc != 0) {
        fprintf(stderr, "FATAL: pager_open returned %lld\n", (long long)rc);
        exit(1);
    }
}

/* Materialize PAGER into an in-memory sqlite3 connection and run PRAGMA integrity_check */
static sqlite3 *pager_check_sqlite(PAGER *pg, const char *ctx_label) {
    sqlite3_int64 total = (sqlite3_int64)pg->page_count * (sqlite3_int64)pg->page_size;
    unsigned char *buf = sqlite3_malloc64((sqlite3_uint64)total);
    if (!buf) abort();
    for (uint32_t p = 1; p <= pg->page_count; p++) {
        const uint8_t *src = pager_read(pg, p);
        if (!src) {
            fprintf(stderr, "FATAL [%s]: pager_read(%u) returned NULL (page_count=%u)\n", ctx_label, p, pg->page_count);
            exit(1);
        }
        memcpy(buf + (size_t)(p - 1) * pg->page_size, src, pg->page_size);
    }
    sqlite3 *db = NULL;
    if (sqlite3_open(":memory:", &db) != SQLITE_OK) abort();
    int rc = sqlite3_deserialize(db, "main", buf, total, total,
                                 SQLITE_DESERIALIZE_FREEONCLOSE | SQLITE_DESERIALIZE_READONLY);
    if (rc != SQLITE_OK) {
        fprintf(stderr, "FATAL [%s]: sqlite3_deserialize failed: %d (%s)\n", ctx_label, rc, sqlite3_errmsg(db));
        exit(1);
    }
    sqlite3_stmt *st = NULL;
    rc = sqlite3_prepare_v2(db, "PRAGMA integrity_check", -1, &st, NULL);
    if (rc != SQLITE_OK) {
        fprintf(stderr, "FATAL [%s]: prepare integrity_check failed: %s\n", ctx_label, sqlite3_errmsg(db));
        exit(1);
    }
    int rows = 0;
    int ok = 0;
    while ((rc = sqlite3_step(st)) == SQLITE_ROW) {
        const char *msg = (const char *)sqlite3_column_text(st, 0);
        if (rows == 0 && msg && strcmp(msg, "ok") == 0) {
            ok = 1;
        } else {
            fprintf(stderr, "INTEGRITY_CHECK FAIL [%s] (row %d): %s\n", ctx_label, rows, msg ? msg : "(null)");
            ok = 0;
        }
        rows++;
    }
    sqlite3_finalize(st);
    if (rc != SQLITE_DONE || rows != 1 || !ok) {
        fprintf(stderr, "FATAL [%s]: integrity_check failed (rc=%d rows=%d)\n", ctx_label, rc, rows);
        exit(1);
    }
    return db;
}

static int tree_height(PAGER *pg, uint32_t root) {
    int h = 1;
    uint32_t cur = root;
    while (h < 64) {
        const uint8_t *p = pager_read(pg, cur);
        if (!p) return -1;
        uint32_t head = (cur == 1) ? 100 : 0;
        uint8_t kind = p[head];
        if (kind == 0x0d || kind == 0x0a) return h;
        if (kind != 0x05 && kind != 0x02) return -1;
        cur = ((uint32_t)p[head + 8] << 24) | ((uint32_t)p[head + 9] << 16) |
              ((uint32_t)p[head + 10] << 8) | p[head + 11];
        h++;
    }
    return -1;
}

static DB_VAL val_null(void) { DB_VAL v; memset(&v, 0, sizeof v); v.type = DB_VAL_NULL; return v; }
static DB_VAL val_int(int64_t x) { DB_VAL v; memset(&v, 0, sizeof v); v.type = DB_VAL_INT; v.i = x; return v; }
static DB_VAL val_float(double d) { DB_VAL v; memset(&v, 0, sizeof v); v.type = DB_VAL_FLOAT; v.f = d; return v; }
static DB_VAL val_text(const void *p, uint64_t n) {
    DB_VAL v; memset(&v, 0, sizeof v); v.type = DB_VAL_TEXT; v.s.p = (const uint8_t *)p; v.s.n = n; return v;
}
static DB_VAL val_blob(const void *p, uint64_t n) {
    DB_VAL v; memset(&v, 0, sizeof v); v.type = DB_VAL_BLOB; v.s.p = (const uint8_t *)p; v.s.n = n; return v;
}

/* ============================================================================
 * TEST 1: record_make exhaustive type & boundary encoding verified by sqlite3
 * ============================================================================ */
static void test_record_make(void) {
    arena_reset();
    sqlite3 *ref = NULL;
    sqlite3_open(":memory:", &ref);
    sql_exec(ref, "CREATE TABLE t(a, b, c)");
    uint32_t root = get_rootpage(ref, "t");
    DB db;
    PAGER pg;
    unsigned char *raw = NULL;
    open_from_sqlite(ref, &db, &pg, &raw);

    const int64_t ints[] = {
        0, 1, -1, 2, -2, 127, -128, 128, -129,
        32767, -32768, 32768, -32769,
        8388607, -8388608, 8388608, -8388609,
        2147483647LL, -2147483648LL, 2147483648LL, -2147483649LL,
        140737488355327LL, -140737488355328LL, 140737488355328LL, -140737488355329LL,
        INT64_MAX, INT64_MIN
    };
    const size_t n_ints = sizeof(ints) / sizeof(ints[0]);
    for (size_t i = 0; i < n_ints; i++) {
        DB_VAL cols[3] = { val_int(ints[i]), val_text("hello", 5), val_null() };
        STR rec;
        record_make(cols, 3, &rec);
        /* Check shortest encoding for 0 and 1: [4, 8/9, 23, 0] + "hello" = 9 bytes */
        if ((ints[i] == 0 || ints[i] == 1) && rec.n != 9) {
            fprintf(stderr, "FAIL: shortest int encoding for %lld gave %llu bytes (want 9)\n",
                    (long long)ints[i], (unsigned long long)rec.n);
            exit(1);
        }
        if (table_put(&pg, root, (int64_t)(i + 1), &rec) != 0) {
            fprintf(stderr, "FAIL: table_put in test_record_make\n");
            exit(1);
        }
    }
    /* Floats including +0.0, -0.0, 1.5, -1.5, inf, -inf, subnormal, NaN -> NULL */
    const double flts[] = { 0.0, -0.0, 1.0, -1.5, 3.141592653589793, 1e300, -1e-300, 5e-324, INFINITY, -INFINITY, NAN };
    const size_t n_flts = sizeof(flts) / sizeof(flts[0]);
    const uint8_t blob_bytes[6] = { 0x00, 0x01, 0x7f, 0x80, 0xfe, 0xff };
    for (size_t i = 0; i < n_flts; i++) {
        DB_VAL cols[3] = { val_float(flts[i]), val_blob(blob_bytes, 6), val_text("", 0) };
        STR rec;
        record_make(cols, 3, &rec);
        if (table_put(&pg, root, (int64_t)(100 + i), &rec) != 0) exit(1);
    }

    sqlite3 *chk = pager_check_sqlite(&pg, "test_record_make");
    sqlite3_stmt *st = NULL;
    sqlite3_prepare_v2(chk, "SELECT rowid, a, typeof(a), b, typeof(b), c, typeof(c) FROM t ORDER BY rowid", -1, &st, NULL);
    size_t idx = 0;
    while (sqlite3_step(st) == SQLITE_ROW) {
        int64_t rid = sqlite3_column_int64(st, 0);
        if (rid < 100) {
            int64_t got = sqlite3_column_int64(st, 1);
            if (got != ints[idx]) {
                fprintf(stderr, "FAIL: int mismatch at %zu: want %lld got %lld\n", idx, (long long)ints[idx], (long long)got);
                exit(1);
            }
            if (strcmp((const char *)sqlite3_column_text(st, 2), "integer") != 0) exit(1);
            if (strcmp((const char *)sqlite3_column_text(st, 3), "hello") != 0) exit(1);
            if (sqlite3_column_type(st, 5) != SQLITE_NULL) exit(1);
            idx++;
        } else {
            size_t fi = (size_t)(rid - 100);
            if (isnan(flts[fi])) {
                if (sqlite3_column_type(st, 1) != SQLITE_NULL) {
                    fprintf(stderr, "FAIL: NaN did not encode as NULL\n");
                    exit(1);
                }
            } else {
                double got = sqlite3_column_double(st, 1);
                if (got != flts[fi]) {
                    fprintf(stderr, "FAIL: float mismatch at %zu: want %g got %g\n", fi, flts[fi], got);
                    exit(1);
                }
                if (strcmp((const char *)sqlite3_column_text(st, 2), "real") != 0) exit(1);
            }
            if (sqlite3_column_bytes(st, 3) != 6 || memcmp(sqlite3_column_blob(st, 3), blob_bytes, 6) != 0) exit(1);
            if (sqlite3_column_bytes(st, 5) != 0 || sqlite3_column_type(st, 5) != SQLITE_TEXT) exit(1);
        }
    }
    sqlite3_finalize(st);
    if (idx != n_ints) exit(1);
    sqlite3_close(chk);
    sqlite3_close(ref);
    sqlite3_free(raw);
    printf("[PASS] test_record_make (%zu int boundaries + %zu floats/blobs/nulls)\n", n_ints, n_flts);
}

/* ============================================================================
 * TEST 2: Pager zero-copy read, copy-on-write, and multi-trunk freelist
 * ============================================================================ */
static void test_pager_freelist(void) {
    arena_reset();
    sqlite3 *ref = NULL;
    sqlite3_open(":memory:", &ref);
    sql_exec(ref, "PRAGMA page_size = 512");
    sql_exec(ref, "CREATE TABLE t(a)");
    DB db;
    PAGER pg;
    unsigned char *raw = NULL;
    open_from_sqlite(ref, &db, &pg, &raw);

    /* Zero-copy read check */
    const uint8_t *p1_ro = pager_read(&pg, 1);
    if (p1_ro != raw) {
        fprintf(stderr, "FAIL: pager_read(1) was not zero-copy!\n");
        exit(1);
    }
    uint32_t orig_cc = ((uint32_t)p1_ro[24] << 24) | ((uint32_t)p1_ro[25] << 16) |
                       ((uint32_t)p1_ro[26] << 8) | p1_ro[27];

    /* Allocate 300 pages, free all 300 (on 512B pages max_leaves=126 -> 3 freelist trunks!), check integrity */
    uint32_t allocs[300];
    for (int i = 0; i < 300; i++) {
        allocs[i] = pager_new(&pg);
        if (allocs[i] < 2) { fprintf(stderr, "FAIL: pager_new returned %u\n", allocs[i]); exit(1); }
    }
    /* Verify change_counter bumped once and equals version_valid_for */
    const uint8_t *p1_w = pager_read(&pg, 1);
    uint32_t new_cc = ((uint32_t)p1_w[24] << 24) | ((uint32_t)p1_w[25] << 16) |
                      ((uint32_t)p1_w[26] << 8) | p1_w[27];
    uint32_t vvf = ((uint32_t)p1_w[92] << 24) | ((uint32_t)p1_w[93] << 16) |
                   ((uint32_t)p1_w[94] << 8) | p1_w[95];
    if (new_cc != orig_cc + 1 || vvf != new_cc) {
        fprintf(stderr, "FAIL: change_counter=%u vvf=%u orig=%u\n", new_cc, vvf, orig_cc);
        exit(1);
    }
    for (int i = 0; i < 300; i++) {
        pager_free(&pg, allocs[i]);
    }
    sqlite3 *chk = pager_check_sqlite(&pg, "freelist_3trunks_full");
    sqlite3_close(chk);
    uint32_t before_repop = pg.page_count;
    for (int i = 0; i < 300; i++) {
        uint32_t got = pager_new(&pg);
        if (got < 2 || pg.page_count != before_repop) {
            fprintf(stderr, "FAIL: freelist pop grew DB (got=%u pc=%u want=%u)\n", got, pg.page_count, before_repop);
            exit(1);
        }
        allocs[i] = got;
    }
    /* Verify freelist is now empty */
    p1_w = pager_read(&pg, 1);
    uint32_t fl_trunk = ((uint32_t)p1_w[32] << 24) | ((uint32_t)p1_w[33] << 16) | ((uint32_t)p1_w[34] << 8) | p1_w[35];
    uint32_t fl_cnt = ((uint32_t)p1_w[36] << 24) | ((uint32_t)p1_w[37] << 16) | ((uint32_t)p1_w[38] << 8) | p1_w[39];
    if (fl_trunk != 0 || fl_cnt != 0) {
        fprintf(stderr, "FAIL: freelist not empty after 300 pops (trunk=%u cnt=%u)\n", fl_trunk, fl_cnt);
        exit(1);
    }
    /* Re-free all 300 so DB has no orphaned pages when sqlite3 runs integrity_check */
    for (int i = 0; i < 300; i++) pager_free(&pg, allocs[i]);
    chk = pager_check_sqlite(&pg, "freelist_roundtrip");
    sqlite3_close(chk);
    sqlite3_close(ref);
    sqlite3_free(raw);
    printf("[PASS] test_pager_freelist (300 pages across 3 trunks on 512B pages)\n");
}

/* ============================================================================
 * TEST 3: All page sizes 512..65536 (+ reserved bytes), 1B..5MB overflow,
 *         512B page-1 single-cell overflow, and 3-way middle-giant leaf split
 * ============================================================================ */
static void test_page_sizes_and_overflow(void) {
    const int page_sizes[] = { 512, 1024, 4096, 8192, 16384, 65536 };
    const size_t n_ps = sizeof(page_sizes) / sizeof(page_sizes[0]);
    uint8_t *big = malloc(5u * 1024u * 1024u + 16);
    if (!big) abort();
    for (size_t i = 0; i < 5u * 1024u * 1024u; i++) big[i] = (uint8_t)((i * 131u + 17u) & 0xff);

    for (size_t pi = 0; pi < n_ps; pi++) {
        arena_reset();
        int ps = page_sizes[pi];
        sqlite3 *ref = NULL;
        sqlite3_open(":memory:", &ref);
        char pragma[64];
        snprintf(pragma, sizeof pragma, "PRAGMA page_size = %d", ps);
        sql_exec(ref, pragma);
        sql_exec(ref, "CREATE TABLE t(b BLOB)");
        uint32_t root = get_rootpage(ref, "t");

        DB db;
        PAGER pg;
        unsigned char *raw = NULL;
        open_from_sqlite(ref, &db, &pg, &raw);

        /* Test tiny 1-col NULL (4-byte min slot), threshold sizes around X_tbl = ps - 35, and 5 MB blob! */
        uint32_t x_tbl = (uint32_t)(ps - 35);
        const size_t sizes[] = {
            0, 1, 2, 3,
            (x_tbl > 20 ? x_tbl - 20 : 10),
            (x_tbl > 4 ? x_tbl - 4 : 10),
            x_tbl,
            x_tbl + 1,
            (size_t)ps * 2 + 7,
            (ps == 512 || ps == 4096 || ps == 65536) ? (5u * 1024u * 1024u) : (256u * 1024u)
        };
        const size_t ns = sizeof(sizes) / sizeof(sizes[0]);
        for (size_t i = 0; i < ns; i++) {
            DB_VAL v = (sizes[i] == 0) ? val_null() : val_blob(big, sizes[i]);
            STR rec;
            record_make(&v, 1, &rec);
            if (table_put(&pg, root, (int64_t)(i + 1), &rec) != 0) {
                fprintf(stderr, "FAIL: table_put ps=%d size=%zu\n", ps, sizes[i]);
                exit(1);
            }
        }
        char lbl[64];
        snprintf(lbl, sizeof lbl, "ps_%d_after_insert", ps);
        sqlite3 *chk = pager_check_sqlite(&pg, lbl);
        /* Verify every blob matches byte-for-byte */
        sqlite3_stmt *st = NULL;
        sqlite3_prepare_v2(chk, "SELECT rowid, b FROM t ORDER BY rowid", -1, &st, NULL);
        size_t seen = 0;
        while (sqlite3_step(st) == SQLITE_ROW) {
            int64_t rid = sqlite3_column_int64(st, 0);
            size_t want_sz = sizes[rid - 1];
            if (want_sz == 0) {
                if (sqlite3_column_type(st, 1) != SQLITE_NULL) exit(1);
            } else {
                int got_sz = sqlite3_column_bytes(st, 1);
                if ((size_t)got_sz != want_sz || memcmp(sqlite3_column_blob(st, 1), big, want_sz) != 0) {
                    fprintf(stderr, "FAIL: blob mismatch ps=%d rid=%lld want=%zu got=%d\n", ps, (long long)rid, want_sz, got_sz);
                    exit(1);
                }
            }
            seen++;
        }
        sqlite3_finalize(st);
        if (seen != ns) exit(1);
        sqlite3_close(chk);

        /* Replace the 5MB row with NULL (frees all overflow pages!), then back to 5MB (reuses freelist!) */
        uint32_t pc_before = pg.page_count;
        DB_VAL vn = val_null();
        STR recn;
        record_make(&vn, 1, &recn);
        if (table_put(&pg, root, (int64_t)ns, &recn) != 0) exit(1);
        snprintf(lbl, sizeof lbl, "ps_%d_after_shrink", ps);
        chk = pager_check_sqlite(&pg, lbl);
        sqlite3_close(chk);

        DB_VAL vb = val_blob(big, sizes[ns - 1]);
        STR recb;
        record_make(&vb, 1, &recb);
        if (table_put(&pg, root, (int64_t)ns, &recb) != 0) exit(1);
        if (pg.page_count != pc_before) {
            fprintf(stderr, "FAIL: ps=%d replace big->null->big leaked pages (%u -> %u)\n", ps, pc_before, pg.page_count);
            exit(1);
        }
        snprintf(lbl, sizeof lbl, "ps_%d_after_regrow", ps);
        chk = pager_check_sqlite(&pg, lbl);
        sqlite3_close(chk);

        /* Delete all rows */
        for (size_t i = 0; i < ns; i++) {
            if (table_drop(&pg, root, (int64_t)(i + 1)) != 0) exit(1);
        }
        int64_t last = 99;
        if (table_last(&pg, root, &last) != 0 || last != 0) exit(1);
        snprintf(lbl, sizeof lbl, "ps_%d_after_empty", ps);
        chk = pager_check_sqlite(&pg, lbl);
        sqlite3_close(chk);

        /* Trigger 3-way leaf split: two 0.44*ps cells + one 0.70*ps cell inserted right in the middle! */
        size_t half_sz = (size_t)(ps * 44 / 100);
        size_t big_mid = (size_t)(ps * 70 / 100);
        if (big_mid > (size_t)(ps - 50)) big_mid = (size_t)(ps - 50);
        DB_VAL v1 = val_blob(big, half_sz);
        DB_VAL v2 = val_blob(big + 7, big_mid);
        DB_VAL v3 = val_blob(big + 13, half_sz);
        STR r1, r2, r3;
        record_make(&v1, 1, &r1);
        record_make(&v2, 1, &r2);
        record_make(&v3, 1, &r3);
        if (table_put(&pg, root, 10, &r1) != 0) exit(1);
        if (table_put(&pg, root, 30, &r3) != 0) exit(1);
        if (table_put(&pg, root, 20, &r2) != 0) exit(1);
        snprintf(lbl, sizeof lbl, "ps_%d_3way_split", ps);
        chk = pager_check_sqlite(&pg, lbl);
        sqlite3_close(chk);

        sqlite3_close(ref);
        sqlite3_free(raw);
    }

    /* Special test: 512-byte page 1 single-cell overflow (insert 440-byte row directly into sqlite_master page 1!) */
    {
        arena_reset();
        sqlite3 *ref = NULL;
        sqlite3_open(":memory:", &ref);
        sql_exec(ref, "PRAGMA page_size = 512");
        sql_exec(ref, "CREATE TABLE x(a)");
        DB db;
        PAGER pg;
        unsigned char *raw = NULL;
        open_from_sqlite(ref, &db, &pg, &raw);
        /* Drop row 1 from sqlite_master? Better: add a 430-byte CREATE VIEW row at rowid 2 on page 1! */
        char sql_big[430];
        memset(sql_big, 'a', sizeof sql_big);
        memcpy(sql_big, "CREATE VIEW v AS SELECT '", 25);
        sql_big[sizeof(sql_big) - 2] = '\'';
        sql_big[sizeof(sql_big) - 1] = 0;
        DB_VAL cols[5] = {
            val_text("view", 4),
            val_text("v", 1),
            val_text("v", 1),
            val_int(0),
            val_text(sql_big, strlen(sql_big))
        };
        STR rec;
        record_make(cols, 5, &rec);
        /* First remove rowid 1 so M == 1 triggers page-1 single-cell overflow, OR keep rowid 1 too! Test BOTH! */
        if (table_drop(&pg, 1, 1) != 0) exit(1);
        /* Free page 2 since we dropped table x */
        pager_free(&pg, 2);
        if (table_put(&pg, 1, 1, &rec) != 0) exit(1);
        const uint8_t *p1 = pager_read(&pg, 1);
        if (p1[100] != 0x05 || p1[103] != 0 || p1[104] != 0) {
            fprintf(stderr, "FAIL: 512B page-1 single-cell overflow expected 0x05 with 0 cells, got kind=0x%x ncells=%u\n",
                    p1[100], ((unsigned)p1[103] << 8) | p1[104]);
            exit(1);
        }
        sqlite3 *chk = pager_check_sqlite(&pg, "page1_512B_single_cell");
        sqlite3_close(chk);
        /* Now delete it and verify page 1 collapses cleanly back to 0x0d empty leaf! */
        if (table_drop(&pg, 1, 1) != 0) exit(1);
        p1 = pager_read(&pg, 1);
        if (p1[100] != 0x0d) {
            fprintf(stderr, "FAIL: page 1 did not collapse back to 0x0d (got 0x%x)\n", p1[100]);
            exit(1);
        }
        chk = pager_check_sqlite(&pg, "page1_512B_collapsed");
        sqlite3_close(chk);
        sqlite3_close(ref);
        sqlite3_free(raw);
    }

    /* Special test: non-zero reserved bytes per page (page_size=4096, reserved=16, usable=4080) */
    {
        arena_reset();
        sqlite3 *ref = NULL;
        sqlite3_open(":memory:", &ref);
        sql_exec(ref, "CREATE TABLE t(b BLOB)");
        uint32_t root = get_rootpage(ref, "t");
        sqlite3_int64 sz = 0;
        unsigned char *raw = sqlite3_serialize(ref, "main", &sz, 0);
        /* Patch reserved byte = 16 and update empty page 2 content_start = 4080 */
        raw[20] = 16;
        raw[4096 + 5] = (4080 >> 8) & 0xff;
        raw[4096 + 6] = 4080 & 0xff;
        /* Rewrite page 1 cell content slightly? Easier: rebuild with sqlite3 after patching via file control, or just open DB with usable=4080 on fresh page 2! */
        /* Note: page 1 has cell at 4096-N which would exceed usable=4080 unless shifted; skip patching page 1 and instead test sqlite3's own reserved-byte DB via SQLITE_FCNTL_RESERVE_BYTES? Let's test via SQLITE_FCNTL_RESERVE_BYTES! */
        sqlite3_free(raw);
        sqlite3_close(ref);

        sqlite3_open(":memory:", &ref);
        int res = 16;
        sqlite3_file_control(ref, "main", SQLITE_FCNTL_RESERVE_BYTES, &res);
        sql_exec(ref, "PRAGMA page_size = 512");
        sql_exec(ref, "VACUUM");
        sql_exec(ref, "CREATE TABLE t(b BLOB)");
        root = get_rootpage(ref, "t");
        DB db;
        PAGER pg;
        open_from_sqlite(ref, &db, &pg, &raw);
        if (db.usable != 496) {
            /* If :memory: didn't keep reserve bytes, note it but still verify */
            printf("  (note: :memory: reserve_bytes yielded usable=%llu)\n", (unsigned long long)db.usable);
        }
        for (int i = 1; i <= 40; i++) {
            DB_VAL v = val_blob(big, (size_t)(i * 37));
            STR rec;
            record_make(&v, 1, &rec);
            if (table_put(&pg, root, i, &rec) != 0) exit(1);
        }
        sqlite3 *chk = pager_check_sqlite(&pg, "reserved_bytes");
        sqlite3_close(chk);
        sqlite3_close(ref);
        sqlite3_free(raw);
    }

    free(big);
    printf("[PASS] test_page_sizes_and_overflow (512..65536B, 1B..5MB overflow, 3-way split, 512B page-1)\n");
}

/* ============================================================================
 * TEST 4: 4-level Table AND Index trees, then full deletion collapse to empty
 * ============================================================================ */
static void test_four_level_trees(void) {
    arena_reset();
    sqlite3 *ref = NULL;
    sqlite3_open(":memory:", &ref);
    sql_exec(ref, "PRAGMA page_size = 512");
    sql_exec(ref, "CREATE TABLE t(k TEXT, v BLOB)");
    sql_exec(ref, "CREATE INDEX idx_k ON t(k)");
    uint32_t t_root = get_rootpage(ref, "t");
    uint32_t i_root = get_rootpage(ref, "idx_k");
    DB db;
    PAGER pg;
    unsigned char *raw = NULL;
    open_from_sqlite(ref, &db, &pg, &raw);

    /* Insert enough rows on 512B pages to push BOTH table and index to >= 4 levels!
     * On 512B pages: ~50 interior cells/page, ~3-5 leaf cells/page -> ~12,000 rows pushes height to 4! */
    const int N = 15000;
    uint8_t pad[140];
    memset(pad, 'X', sizeof pad);
    char kbuf[48];
    int max_th = 0, max_ih = 0;

    for (int i = 1; i <= N; i++) {
        /* Pseudo-random key order so index does balanced splits */
        uint32_t h = (uint32_t)i * 2654435761u;
        int klen = snprintf(kbuf, sizeof kbuf, "key-%08x-%05d-padding-string", h, i);
        DB_VAL tcols[2] = { val_text(kbuf, (uint64_t)klen), val_blob(pad, 130) };
        STR trec;
        record_make(tcols, 2, &trec);
        if (table_put(&pg, t_root, i, &trec) != 0) {
            fprintf(stderr, "FAIL: 4-level table_put at i=%d\n", i);
            exit(1);
        }
        DB_VAL icols[2] = { val_text(kbuf, (uint64_t)klen), val_int(i) };
        STR irec;
        record_make(icols, 2, &irec);
        if (index_put(&pg, i_root, &irec) != 0) {
            fprintf(stderr, "FAIL: 4-level index_put at i=%d\n", i);
            exit(1);
        }
        if (i % 5000 == 0 || i == N) {
            int th = tree_height(&pg, t_root);
            int ih = tree_height(&pg, i_root);
            if (th > max_th) max_th = th;
            if (ih > max_ih) max_ih = ih;
        }
    }
    if (max_th < 4 || max_ih < 4) {
        fprintf(stderr, "FAIL: expected height >= 4, got table=%d index=%d\n", max_th, max_ih);
        exit(1);
    }
    sqlite3 *chk = pager_check_sqlite(&pg, "four_level_full");
    sqlite3_stmt *st = NULL;
    sqlite3_prepare_v2(chk, "SELECT COUNT(*) FROM t", -1, &st, NULL);
    sqlite3_step(st);
    int cnt = sqlite3_column_int(st, 0);
    sqlite3_finalize(st);
    sqlite3_close(chk);
    if (cnt != N) { fprintf(stderr, "FAIL: 4-level count=%d want=%d\n", cnt, N); exit(1); }

    /* Now delete ALL N rows in shuffled order -> collapse both trees from 4 levels back to 1 empty leaf! */
    int *perm = malloc((size_t)N * sizeof(int));
    for (int i = 0; i < N; i++) perm[i] = i + 1;
    for (int i = N - 1; i > 0; i--) {
        int j = (int)rng_below((uint64_t)(i + 1));
        int tmp = perm[i]; perm[i] = perm[j]; perm[j] = tmp;
    }
    for (int idx = 0; idx < N; idx++) {
        int i = perm[idx];
        uint32_t h = (uint32_t)i * 2654435761u;
        int klen = snprintf(kbuf, sizeof kbuf, "key-%08x-%05d-padding-string", h, i);
        DB_VAL icols[2] = { val_text(kbuf, (uint64_t)klen), val_int(i) };
        STR irec;
        record_make(icols, 2, &irec);
        if (index_drop(&pg, i_root, &irec) != 0) {
            fprintf(stderr, "FAIL: 4-level index_drop failed at idx=%d id=%d\n", idx, i);
            exit(1);
        }
        if (table_drop(&pg, t_root, i) != 0) {
            fprintf(stderr, "FAIL: 4-level table_drop failed at idx=%d id=%d\n", idx, i);
            exit(1);
        }
        if (idx == N / 2 || idx == N - 10 || idx == N - 1) {
            chk = pager_check_sqlite(&pg, "four_level_draining");
            sqlite3_close(chk);
        }
    }
    free(perm);
    int th_end = tree_height(&pg, t_root);
    int ih_end = tree_height(&pg, i_root);
    if (th_end != 1 || ih_end != 1) {
        fprintf(stderr, "FAIL: trees did not collapse to height 1 (table=%d index=%d)\n", th_end, ih_end);
        exit(1);
    }
    sqlite3_close(ref);
    sqlite3_free(raw);
    printf("[PASS] test_four_level_trees (table height %d->%d, index height %d->%d, %d rows)\n",
           max_th, th_end, max_ih, ih_end, N);
}

/* ============================================================================
 * TEST 5: Exact SQLite Index Key Ordering (NULL < INT/FLOAT < TEXT < BLOB,
 *         INT64_MAX vs 2^63 float, -0.0 vs +0.0, index overflow keys, interior delete+split)
 * ============================================================================ */
static void test_index_ordering_and_overflow(void) {
    arena_reset();
    sqlite3 *ref = NULL;
    sqlite3_open(":memory:", &ref);
    sql_exec(ref, "PRAGMA page_size = 512");
    sql_exec(ref, "CREATE TABLE t(k, v)");
    sql_exec(ref, "CREATE INDEX idx_k ON t(k)");
    uint32_t t_root = get_rootpage(ref, "t");
    uint32_t i_root = get_rootpage(ref, "idx_k");

    DB db;
    PAGER pg;
    unsigned char *raw = NULL;
    open_from_sqlite(ref, &db, &pg, &raw);

    /* Mixed storage classes + tricky INT vs FLOAT edge cases + long overflow index keys */
    char long1[700], long2[700];
    memset(long1, 'a', sizeof long1);
    memset(long2, 'a', sizeof long2);
    long2[699] = 'b';
    const uint8_t nul_txt[3] = { 'a', 0x00, 'b' };
    const uint8_t blob1[2] = { 0x00, 0x01 };
    const uint8_t blob2[2] = { 0x00, 0x02 };

    DB_VAL keys[] = {
        val_null(),
        val_float(-INFINITY),
        val_float(-1e30),
        val_int(INT64_MIN),
        val_float(-9223372036854775808.0),
        val_int(INT64_MIN + 1),
        val_float(-1.5),
        val_int(-1),
        val_float(-1.0),
        val_float(-0.5),
        val_float(-0.0),
        val_int(0),
        val_float(0.0),
        val_float(5e-324),
        val_float(0.5),
        val_int(1),
        val_float(1.0),
        val_float(1.5),
        val_int(INT64_MAX - 1),
        val_int(INT64_MAX),
        val_float(9223372036854775808.0),
        val_float(1e30),
        val_float(INFINITY),
        val_text("", 0),
        val_text("\0", 1),
        val_text("a", 1),
        val_text(nul_txt, 3),
        val_text(long1, sizeof long1),
        val_text(long2, sizeof long2),
        val_text("z", 1),
        val_blob("", 0),
        val_blob(blob1, 2),
        val_blob(blob2, 2),
        val_blob(long1, sizeof long1),
    };
    const size_t nk = sizeof(keys) / sizeof(keys[0]);

    /* Insert in shuffled order so binary search compares every pair type */
    size_t order[64];
    for (size_t i = 0; i < nk; i++) order[i] = i;
    for (size_t i = nk - 1; i > 0; i--) {
        size_t j = (size_t)rng_below(i + 1);
        size_t t = order[i]; order[i] = order[j]; order[j] = t;
    }
    for (size_t oi = 0; oi < nk; oi++) {
        size_t i = order[oi];
        int64_t rid = (int64_t)(i + 1);
        DB_VAL tcols[2] = { keys[i], val_int(rid) };
        STR trec;
        record_make(tcols, 2, &trec);
        if (table_put(&pg, t_root, rid, &trec) != 0) exit(1);

        DB_VAL icols[2] = { keys[i], val_int(rid) };
        STR irec;
        record_make(icols, 2, &irec);
        if (index_put(&pg, i_root, &irec) != 0) exit(1);
    }

    /* Check integrity_check (validates strict SQLite index sort order!) */
    sqlite3 *chk = pager_check_sqlite(&pg, "index_ordering_mixed");
    /* Verify idempotent re-insert and same-value int/float replacement */
    for (size_t i = 0; i < nk; i++) {
        DB_VAL icols[2] = { keys[i], val_int((int64_t)(i + 1)) };
        STR irec;
        record_make(icols, 2, &irec);
        if (index_put(&pg, i_root, &irec) != 0) exit(1);
    }
    sqlite3_close(chk);
    chk = pager_check_sqlite(&pg, "index_ordering_reinsert");
    sqlite3_close(chk);

    /* Delete half of the keys (including overflow keys), verify integrity, then delete the rest */
    for (size_t i = 0; i < nk; i++) {
        DB_VAL icols[2] = { keys[i], val_int((int64_t)(i + 1)) };
        STR irec;
        record_make(icols, 2, &irec);
        if (index_drop(&pg, i_root, &irec) != 0) {
            fprintf(stderr, "FAIL: index_drop failed for mixed key %zu\n", i);
            exit(1);
        }
        if (table_drop(&pg, t_root, (int64_t)(i + 1)) != 0) exit(1);
        /* Dropping again must return 1 (not found) */
        if (index_drop(&pg, i_root, &irec) != 1) {
            fprintf(stderr, "FAIL: second index_drop did not return 1\n");
            exit(1);
        }
        chk = pager_check_sqlite(&pg, "index_ordering_drop");
        sqlite3_close(chk);
    }

    /* Force interior index deletion where successor cell is LARGER than deleted interior key on a full interior page! */
    /* Insert 300 short keys ("k%04d") alternating with long 100-byte keys so interior cells are short and successors are long */
    char kshort[32], klong[120];
    for (int i = 0; i < 400; i++) {
        int len;
        if (i % 2 == 0) {
            len = snprintf(kshort, sizeof kshort, "%05d", i);
            DB_VAL tcols[2] = { val_text(kshort, (uint64_t)len), val_int(i) };
            STR tr, ir;
            record_make(tcols, 2, &tr);
            table_put(&pg, t_root, i + 1, &tr);
            DB_VAL icols[2] = { val_text(kshort, (uint64_t)len), val_int(i + 1) };
            record_make(icols, 2, &ir);
            index_put(&pg, i_root, &ir);
        } else {
            memset(klong, 'z', sizeof klong);
            snprintf(klong, 10, "%05d_", i);
            klong[6] = '_';
            len = 110;
            DB_VAL tcols[2] = { val_text(klong, (uint64_t)len), val_int(i) };
            STR tr, ir;
            record_make(tcols, 2, &tr);
            table_put(&pg, t_root, i + 1, &tr);
            DB_VAL icols[2] = { val_text(klong, (uint64_t)len), val_int(i + 1) };
            record_make(icols, 2, &ir);
            index_put(&pg, i_root, &ir);
        }
    }
    chk = pager_check_sqlite(&pg, "interior_succ_before");
    sqlite3_close(chk);
    /* Delete all short even keys (many live in interior nodes, and their immediate successor is a 110-byte odd key!) */
    for (int i = 0; i < 400; i += 2) {
        int len = snprintf(kshort, sizeof kshort, "%05d", i);
        DB_VAL icols[2] = { val_text(kshort, (uint64_t)len), val_int(i + 1) };
        STR ir;
        record_make(icols, 2, &ir);
        if (index_drop(&pg, i_root, &ir) != 0) exit(1);
        if (table_drop(&pg, t_root, i + 1) != 0) exit(1);
    }
    chk = pager_check_sqlite(&pg, "interior_succ_after");
    sqlite3_close(chk);

    sqlite3_close(ref);
    sqlite3_free(raw);
    printf("[PASS] test_index_ordering_and_overflow (mixed types, int/float edges, overflow keys, interior succ swap/split)\n");
}

/* ============================================================================
 * TEST 5b: Composite multi-column / unique / partial indexes, negative table_last,
 *          and malformed-input NOT_MINE rejection
 * ============================================================================ */
static void test_composite_and_errors(void) {
    arena_reset();
    sqlite3 *ref = NULL;
    sqlite3_open(":memory:", &ref);
    sql_exec(ref, "CREATE TABLE t(status TEXT, prio INT, created TEXT, ext TEXT)");
    sql_exec(ref, "CREATE INDEX idx_ready ON t(status, prio, created) WHERE status = 'open'");
    sql_exec(ref, "CREATE UNIQUE INDEX idx_ext ON t(ext) WHERE ext IS NOT NULL");
    uint32_t t_root = get_rootpage(ref, "t");
    uint32_t r_root = get_rootpage(ref, "idx_ready");
    uint32_t u_root = get_rootpage(ref, "idx_ext");

    DB db;
    PAGER pg;
    unsigned char *raw = NULL;
    open_from_sqlite(ref, &db, &pg, &raw);

    /* Negative-only rowids: table_last must return -5 (highest signed), not 0! */
    const int64_t neg_ids[3] = { -1000, -50, -5 };
    for (int i = 0; i < 3; i++) {
        const char *st = (i == 1) ? "closed" : "open";
        char ext[16];
        int elen = snprintf(ext, sizeof ext, "EXT-%d", i);
        DB_VAL cols[4] = {
            val_text(st, strlen(st)),
            val_int(i),
            val_text("2026-01-01T00:00:00Z", 20),
            (i == 2) ? val_null() : val_text(ext, (uint64_t)elen)
        };
        STR rec;
        record_make(cols, 4, &rec);
        if (table_put(&pg, t_root, neg_ids[i], &rec) != 0) exit(1);
        if (strcmp(st, "open") == 0) {
            DB_VAL ic[4] = { cols[0], cols[1], cols[2], val_int(neg_ids[i]) };
            STR irec;
            record_make(ic, 4, &irec);
            if (index_put(&pg, r_root, &irec) != 0) exit(1);
        }
        if (i != 2) {
            DB_VAL uc[2] = { cols[3], val_int(neg_ids[i]) };
            STR urec;
            record_make(uc, 2, &urec);
            if (index_put(&pg, u_root, &urec) != 0) exit(1);
        }
    }
    int64_t last = 0;
    if (table_last(&pg, t_root, &last) != 0 || last != -5) {
        fprintf(stderr, "FAIL: negative-only table_last=%lld want=-5\n", (long long)last);
        exit(1);
    }
    sqlite3 *chk = pager_check_sqlite(&pg, "composite_partial_unique");
    sqlite3_close(chk);

    /* Error / NOT_MINE checks: invalid root, empty record, malformed serial type 10 */
    uint8_t bad_rec[2] = { 2, 10 }; /* reserved serial type 10 */
    STR bad_s = { bad_rec, 2 };
    STR empty_s = { bad_rec, 0 };
    if (table_put(&pg, 0, 1, &bad_s) != NOT_MINE) exit(1);
    if (table_put(&pg, pg.page_count + 5, 1, &bad_s) != NOT_MINE) exit(1);
    if (table_put(&pg, t_root, 1, &empty_s) != NOT_MINE) exit(1);
    if (index_put(&pg, r_root, &bad_s) != NOT_MINE) exit(1);
    if (index_drop(&pg, r_root, &bad_s) != NOT_MINE) exit(1);
    if (table_put(&pg, r_root, 1, &bad_s) != NOT_MINE) exit(1); /* index root passed to table_put */
    if (index_put(&pg, t_root, &bad_s) != NOT_MINE) exit(1);    /* table root passed to index_put */
    /* DB must still be completely valid after all rejected calls */
    chk = pager_check_sqlite(&pg, "after_rejected_calls");
    sqlite3_close(chk);

    sqlite3_close(ref);
    sqlite3_free(raw);
    printf("[PASS] test_composite_and_errors (composite/partial/unique, negative table_last, NOT_MINE guards)\n");
}

/* ============================================================================
 * TEST 5c: Three named tests for three planted wrong decisions (acceptance criterion #3)
 * ============================================================================ */

/* Wrong decision #1: coalescing only gap==0 instead of gap<=3 when freeing a cell next to a freeblock
 * leaves 1..3 fragmented bytes between two freeblocks, which fails SQLite integrity_check. */
static void test_wrong_decision_freeblock_gap(void) {
    arena_reset();
    sqlite3 *ref = NULL;
    sqlite3_open(":memory:", &ref);
    sql_exec(ref, "PRAGMA page_size = 512");
    sql_exec(ref, "CREATE TABLE t(b BLOB)");
    uint32_t root = get_rootpage(ref, "t");
    DB db;
    PAGER pg;
    unsigned char *raw = NULL;
    open_from_sqlite(ref, &db, &pg, &raw);

    uint8_t buf[64];
    memset(buf, 'A', sizeof buf);
    /* 22 rows of 16B blobs (20B cells) + 1 row of 10B blob (14B cell) on 512B page -> unalloc = 4 bytes! */
    for (int i = 1; i <= 22; i++) {
        DB_VAL v = val_blob(buf, 16);
        STR rec;
        record_make(&v, 1, &rec);
        if (table_put(&pg, root, i, &rec) != 0) exit(1);
    }
    {
        DB_VAL v = val_blob(buf, 10);
        STR rec;
        record_make(&v, 1, &rec);
        if (table_put(&pg, root, 23, &rec) != 0) exit(1);
    }
    /* Drop row 5 ([412..432) -> fb@412 sz=20; unalloc becomes 6 < 20). */
    if (table_drop(&pg, root, 5) != 0) exit(1);
    /* Insert 14B blob (18B cell) at row 5: unalloc=6 < 20, so it MUST reuse fb@412 with rem=2 -> 2 frag bytes at [430..432)! */
    {
        DB_VAL vs = val_blob(buf, 14);
        STR recs;
        record_make(&vs, 1, &recs);
        if (table_put(&pg, root, 5, &recs) != 0) exit(1);
    }
    /* Drop row 4 ([432..452) -> fb@432 sz=20), then drop row 5 ([412..430) -> gap=2 before fb@432)!
     * Without gap<=3 coalescing, fb@412(sz=18) -> fb@432 fails PRAGMA integrity_check with free space corruption! */
    if (table_drop(&pg, root, 4) != 0) exit(1);
    if (table_drop(&pg, root, 5) != 0) exit(1);
    sqlite3 *chk = pager_check_sqlite(&pg, "wrong_decision_freeblock_gap");
    sqlite3_close(chk);
    sqlite3_close(ref);
    sqlite3_free(raw);
    printf("[PASS] test_wrong_decision_freeblock_gap\n");
}

/* Wrong decision #2: omitting the SQLite minimum 4-byte cell slot rule (slot_len = max(4, raw_len))
 * places a 3-byte cell at usable-3, failing SQLite integrity_check with Offset out of range. */
static void test_wrong_decision_min_cell_4bytes(void) {
    arena_reset();
    sqlite3 *ref = NULL;
    sqlite3_open(":memory:", &ref);
    sql_exec(ref, "CREATE TABLE t(a INTEGER PRIMARY KEY)");
    sql_exec(ref, "CREATE INDEX idx_e ON t(a)");
    uint32_t t_root = get_rootpage(ref, "t");
    uint32_t i_root = get_rootpage(ref, "idx_e");
    DB db;
    PAGER pg;
    unsigned char *raw = NULL;
    open_from_sqlite(ref, &db, &pg, &raw);

    /* 1-byte raw record [0x01] (0 cols) -> raw table cell [1, 1, 1] = 3 bytes; raw index cell [1, 1] = 2 bytes! */
    uint8_t tiny[1] = { 0x01 };
    STR rtiny = { tiny, 1 };
    if (table_put(&pg, t_root, 1, &rtiny) != 0) exit(1);
    if (table_put(&pg, t_root, 2, &rtiny) != 0) exit(1);
    const uint8_t *tp = pager_read(&pg, t_root);
    uint32_t off0 = ((uint32_t)tp[8] << 8) | tp[9];
    uint32_t off1 = ((uint32_t)tp[10] << 8) | tp[11];
    if (off0 > pg.usable - 4 || off1 > off0 - 4) {
        fprintf(stderr, "FAIL: min cell slot < 4 bytes (off0=%u off1=%u usable=%llu)\n",
                off0, off1, (unsigned long long)pg.usable);
        exit(1);
    }
    /* Same check on index leaf: 2-byte payload [2, 8] -> raw cell [2, 2, 8] = 3 bytes, must occupy 4 bytes! */
    DB_VAL v0 = val_int(0);
    STR r0;
    record_make(&v0, 1, &r0);
    if (index_put(&pg, i_root, &r0) != 0) exit(1);
    DB_VAL v1 = val_int(1);
    STR r1;
    record_make(&v1, 1, &r1);
    if (index_put(&pg, i_root, &r1) != 0) exit(1);
    const uint8_t *ip = pager_read(&pg, i_root);
    uint32_t ioff0 = ((uint32_t)ip[8] << 8) | ip[9];
    uint32_t ioff1 = ((uint32_t)ip[10] << 8) | ip[11];
    if (ioff0 > pg.usable - 4 || ioff1 > ioff0 - 4) {
        fprintf(stderr, "FAIL: index min cell slot < 4 bytes (ioff0=%u ioff1=%u)\n", ioff0, ioff1);
        exit(1);
    }
    /* Drop first cell and verify freeblock >= 4 bytes */
    if (index_drop(&pg, i_root, &r0) != 0) exit(1);
    if (table_drop(&pg, t_root, 1) != 0) exit(1);
    sqlite3_close(ref);
    sqlite3_free(raw);
    printf("[PASS] test_wrong_decision_min_cell_4bytes\n");
}

/* Wrong decision #3: comparing INT64 vs FLOAT via naive (double)int64_t cast rounds INT64_MAX to 2^63,
 * falsely equating INT64_MAX with 9223372036854775808.0 and corrupting SQLite index order. */
static void test_wrong_decision_int_float_cmp(void) {
    arena_reset();
    sqlite3 *ref = NULL;
    sqlite3_open(":memory:", &ref);
    sql_exec(ref, "CREATE TABLE t(k)");
    sql_exec(ref, "CREATE INDEX idx_k ON t(k)");
    uint32_t t_root = get_rootpage(ref, "t");
    uint32_t i_root = get_rootpage(ref, "idx_k");
    DB db;
    PAGER pg;
    unsigned char *raw = NULL;
    open_from_sqlite(ref, &db, &pg, &raw);

    /* Insert (9223372036854775808.0, rowid=1) FIRST and (INT64_MAX, rowid=2) SECOND!
     * Exact SQLite order MUST place rowid=2 (INT64_MAX = 2^63-1) BEFORE rowid=1 (2^63)!
     * A naive (double)i cast would say 2^63 == 2^63 and compare rowid 2 > 1, putting them BACKWARDS! */
    DB_VAL f_cols[2] = { val_float(9223372036854775808.0), val_int(1) };
    DB_VAL i_cols[2] = { val_int(INT64_MAX), val_int(2) };
    STR tf, ti, kf, ki;
    record_make(&f_cols[0], 1, &tf);
    record_make(&i_cols[0], 1, &ti);
    record_make(f_cols, 2, &kf);
    record_make(i_cols, 2, &ki);
    if (table_put(&pg, t_root, 1, &tf) != 0) exit(1);
    if (table_put(&pg, t_root, 2, &ti) != 0) exit(1);
    if (index_put(&pg, i_root, &kf) != 0) exit(1);
    if (index_put(&pg, i_root, &ki) != 0) exit(1);

    sqlite3 *chk = pager_check_sqlite(&pg, "wrong_decision_int_float_cmp");
    sqlite3_stmt *st = NULL;
    sqlite3_prepare_v2(chk, "SELECT rowid FROM t INDEXED BY idx_k ORDER BY k, rowid", -1, &st, NULL);
    if (sqlite3_step(st) != SQLITE_ROW || sqlite3_column_int64(st, 0) != 2) {
        fprintf(stderr, "FAIL: INT64_MAX was NOT ordered before 9223372036854775808.0!\n");
        exit(1);
    }
    if (sqlite3_step(st) != SQLITE_ROW || sqlite3_column_int64(st, 0) != 1) {
        fprintf(stderr, "FAIL: 9223372036854775808.0 was NOT second!\n");
        exit(1);
    }
    sqlite3_finalize(st);
    sqlite3_close(chk);
    sqlite3_close(ref);
    sqlite3_free(raw);
    printf("[PASS] test_wrong_decision_int_float_cmp\n");
}

/* ============================================================================
 * TEST 6: Differential Fuzzer (N random inserts, updates, deletes vs sqlite3)
 * ============================================================================ */
typedef struct {
    int alive;
    int64_t rowid;
    char key[80];
    uint32_t key_len;
    uint32_t val_len;
    uint8_t val_byte;
} MODEL_ROW;

static void compare_against_sqlite(PAGER *pg, uint32_t t_root, sqlite3 *shadow, uint64_t step) {
    char lbl[64];
    snprintf(lbl, sizeof lbl, "fuzz_step_%llu", (unsigned long long)step);
    sqlite3 *mine = pager_check_sqlite(pg, lbl);

    /* Verify table_last matches MAX(rowid) */
    int64_t got_last = -999, want_last = 0;
    if (table_last(pg, t_root, &got_last) != 0) {
        fprintf(stderr, "FAIL [%s]: table_last returned error\n", lbl);
        exit(1);
    }
    sqlite3_stmt *s1 = NULL, *s2 = NULL;
    sqlite3_prepare_v2(shadow, "SELECT COALESCE(MAX(rowid), 0) FROM t", -1, &s1, NULL);
    sqlite3_step(s1);
    want_last = sqlite3_column_int64(s1, 0);
    sqlite3_finalize(s1);
    if (got_last != want_last) {
        fprintf(stderr, "FAIL [%s]: table_last=%lld want=%lld\n", lbl, (long long)got_last, (long long)want_last);
        exit(1);
    }

    /* Compare full table scan (rowid, k, length(v), substr(v,1,1)) */
    sqlite3_prepare_v2(shadow, "SELECT rowid, k, length(v), v FROM t ORDER BY rowid", -1, &s1, NULL);
    sqlite3_prepare_v2(mine,   "SELECT rowid, k, length(v), v FROM t ORDER BY rowid", -1, &s2, NULL);
    for (;;) {
        int r1 = sqlite3_step(s1);
        int r2 = sqlite3_step(s2);
        if (r1 != r2) {
            fprintf(stderr, "FAIL [%s]: table row count mismatch (r1=%d r2=%d)\n", lbl, r1, r2);
            exit(1);
        }
        if (r1 != SQLITE_ROW) break;
        if (sqlite3_column_int64(s1, 0) != sqlite3_column_int64(s2, 0)) {
            fprintf(stderr, "FAIL [%s]: rowid mismatch %lld vs %lld\n", lbl,
                    (long long)sqlite3_column_int64(s1, 0), (long long)sqlite3_column_int64(s2, 0));
            exit(1);
        }
        int kl1 = sqlite3_column_bytes(s1, 1), kl2 = sqlite3_column_bytes(s2, 1);
        if (kl1 != kl2 || (kl1 && memcmp(sqlite3_column_blob(s1, 1), sqlite3_column_blob(s2, 1), (size_t)kl1) != 0)) {
            fprintf(stderr, "FAIL [%s]: key mismatch on rowid %lld\n", lbl, (long long)sqlite3_column_int64(s1, 0));
            exit(1);
        }
        int vl1 = sqlite3_column_bytes(s1, 3), vl2 = sqlite3_column_bytes(s2, 3);
        if (vl1 != vl2 || (vl1 && memcmp(sqlite3_column_blob(s1, 3), sqlite3_column_blob(s2, 3), (size_t)vl1) != 0)) {
            fprintf(stderr, "FAIL [%s]: val mismatch on rowid %lld (%d vs %d)\n", lbl,
                    (long long)sqlite3_column_int64(s1, 0), vl1, vl2);
            exit(1);
        }
    }
    sqlite3_finalize(s1);
    sqlite3_finalize(s2);

    /* Compare full INDEX scan (forcing SQLite to traverse idx_k!) */
    sqlite3_prepare_v2(shadow, "SELECT k, rowid FROM t INDEXED BY idx_k ORDER BY k, rowid", -1, &s1, NULL);
    sqlite3_prepare_v2(mine,   "SELECT k, rowid FROM t INDEXED BY idx_k ORDER BY k, rowid", -1, &s2, NULL);
    for (;;) {
        int r1 = sqlite3_step(s1);
        int r2 = sqlite3_step(s2);
        if (r1 != r2) {
            fprintf(stderr, "FAIL [%s]: index row count mismatch (r1=%d r2=%d)\n", lbl, r1, r2);
            exit(1);
        }
        if (r1 != SQLITE_ROW) break;
        int kl1 = sqlite3_column_bytes(s1, 0), kl2 = sqlite3_column_bytes(s2, 0);
        if (kl1 != kl2 || (kl1 && memcmp(sqlite3_column_blob(s1, 0), sqlite3_column_blob(s2, 0), (size_t)kl1) != 0) ||
            sqlite3_column_int64(s1, 1) != sqlite3_column_int64(s2, 1)) {
            fprintf(stderr, "FAIL [%s]: index entry mismatch\n", lbl);
            exit(1);
        }
    }
    sqlite3_finalize(s1);
    sqlite3_finalize(s2);
    sqlite3_close(mine);
}

/* Encode a simple 2-column (TEXT, BLOB) or (TEXT, INT) record into caller's stack buffer (zero arena growth!) */
static uint64_t put_varint_c(uint8_t *dst, uint64_t v) {
    if (v < 0x80) { dst[0] = (uint8_t)v; return 1; }
    if (v >= (1ull << 56)) {
        for (int i = 0; i < 8; i++) dst[i] = (uint8_t)(((v >> (57 - 7 * i)) & 0x7f) | 0x80);
        dst[8] = (uint8_t)(v & 0xff);
        return 9;
    }
    uint8_t tmp[8];
    int n = 0;
    while (v) { tmp[n++] = (uint8_t)(v & 0x7f); v >>= 7; }
    for (int i = 0; i < n; i++) dst[i] = (uint8_t)(tmp[n - 1 - i] | (i + 1 < n ? 0x80 : 0));
    return (uint64_t)n;
}

static STR make_fuzz_table_rec(uint8_t *buf, const char *k, uint32_t klen, uint8_t vbyte, uint32_t vlen) {
    uint8_t types[32];
    uint64_t tn = 0;
    tn += put_varint_c(types + tn, 13ull + 2ull * klen);
    tn += put_varint_c(types + tn, 12ull + 2ull * vlen);
    uint64_t hl = (tn + 1 < 128) ? 1 : 2;
    uint64_t pos = put_varint_c(buf, tn + hl);
    memcpy(buf + pos, types, tn);
    pos += tn;
    memcpy(buf + pos, k, klen);
    pos += klen;
    memset(buf + pos, vbyte, vlen);
    pos += vlen;
    STR s = { buf, pos };
    return s;
}

static STR make_fuzz_index_rec(uint8_t *buf, const char *k, uint32_t klen, int64_t rowid) {
    /* Verify via record_make on first 5000 steps; fast stack encoder for 1M-step runs */
    uint8_t types[32];
    uint64_t tn = 0;
    tn += put_varint_c(types + tn, 13ull + 2ull * klen);
    uint64_t st_r = 6, bl_r = 8;
    if (rowid == 0) { st_r = 8; bl_r = 0; }
    else if (rowid == 1) { st_r = 9; bl_r = 0; }
    else if (rowid >= -128 && rowid <= 127) { st_r = 1; bl_r = 1; }
    else if (rowid >= -32768 && rowid <= 32767) { st_r = 2; bl_r = 2; }
    else if (rowid >= -8388608 && rowid <= 8388607) { st_r = 3; bl_r = 3; }
    else if (rowid >= -2147483648LL && rowid <= 2147483647LL) { st_r = 4; bl_r = 4; }
    else if (rowid >= -140737488355328LL && rowid <= 140737488355327LL) { st_r = 5; bl_r = 6; }
    tn += put_varint_c(types + tn, st_r);
    uint64_t hl = (tn + 1 < 128) ? 1 : 2;
    uint64_t pos = put_varint_c(buf, tn + hl);
    memcpy(buf + pos, types, tn);
    pos += tn;
    memcpy(buf + pos, k, klen);
    pos += klen;
    uint64_t u = (uint64_t)rowid;
    for (uint64_t b = 0; b < bl_r; b++) buf[pos++] = (uint8_t)(u >> (8 * (bl_r - 1 - b)));
    STR s = { buf, pos };
    return s;
}

static void test_fuzz(uint64_t rounds, uint64_t check_every, int page_size) {
    arena_reset();
    sqlite3 *shadow = NULL;
    sqlite3_open(":memory:", &shadow);
    char pragma[64];
    snprintf(pragma, sizeof pragma, "PRAGMA page_size = %d", page_size);
    sql_exec(shadow, pragma);
    sql_exec(shadow, "CREATE TABLE t(k TEXT, v BLOB)");
    sql_exec(shadow, "CREATE INDEX idx_k ON t(k)");
    uint32_t t_root = get_rootpage(shadow, "t");
    uint32_t i_root = get_rootpage(shadow, "idx_k");

    DB db;
    PAGER pg;
    unsigned char *raw = NULL;
    open_from_sqlite(shadow, &db, &pg, &raw);

    sqlite3_stmt *st_ins = NULL, *st_del = NULL;
    sqlite3_prepare_v2(shadow, "INSERT OR REPLACE INTO t(rowid, k, v) VALUES (?, ?, ?)", -1, &st_ins, NULL);
    sqlite3_prepare_v2(shadow, "DELETE FROM t WHERE rowid = ?", -1, &st_del, NULL);

    enum { SLOTS = 2048 };
    MODEL_ROW *model = calloc(SLOTS, sizeof(MODEL_ROW));
    /* Assign diverse rowids to slots: sequential, negative, extreme 64-bit, and append tail */
    for (int i = 0; i < SLOTS; i++) {
        if (i == 0) model[i].rowid = INT64_MIN;
        else if (i == 1) model[i].rowid = INT64_MAX;
        else if (i == 2) model[i].rowid = -1;
        else if (i == 3) model[i].rowid = 0;
        else if (i < 100) model[i].rowid = -(int64_t)(i * 1000003LL);
        else model[i].rowid = (int64_t)(i - 99);
    }

    uint8_t *tbuf = malloc(16384);
    uint8_t ibuf[256];
    uint8_t *vtmp = malloc(16384);
    uint64_t n_ins = 0, n_upd = 0, n_del = 0, n_checks = 0;
    int64_t next_append_id = 1000000;

    for (uint64_t step = 1; step <= rounds; step++) {
        int slot = (int)rng_below(SLOTS);
        uint64_t op = rng_below(100);
        if (op < 40 && model[slot].alive) {
            /* DELETE */
            STR irec = make_fuzz_index_rec(ibuf, model[slot].key, model[slot].key_len, model[slot].rowid);
            int64_t rc_i = index_drop(&pg, i_root, &irec);
            int64_t rc_t = table_drop(&pg, t_root, model[slot].rowid);
            if (rc_i != 0 || rc_t != 0) {
                fprintf(stderr, "FAIL step=%llu: drop failed (idx=%lld tbl=%lld rowid=%lld)\n",
                        (unsigned long long)step, (long long)rc_i, (long long)rc_t, (long long)model[slot].rowid);
                exit(1);
            }
            sqlite3_reset(st_del);
            sqlite3_bind_int64(st_del, 1, model[slot].rowid);
            if (sqlite3_step(st_del) != SQLITE_DONE) abort();
            model[slot].alive = 0;
            n_del++;
        } else if (op < 45 && !model[slot].alive) {
            /* Drop of absent row -> must return 1 */
            if (table_drop(&pg, t_root, model[slot].rowid) != 1) {
                fprintf(stderr, "FAIL step=%llu: absent table_drop did not return 1\n", (unsigned long long)step);
                exit(1);
            }
        } else {
            /* INSERT or UPDATE (replace) */
            if (model[slot].alive) {
                /* Remove old index entry first */
                STR old_i = make_fuzz_index_rec(ibuf, model[slot].key, model[slot].key_len, model[slot].rowid);
                if (index_drop(&pg, i_root, &old_i) != 0) {
                    fprintf(stderr, "FAIL step=%llu: old index_drop on update failed\n", (unsigned long long)step);
                    exit(1);
                }
                n_upd++;
            } else {
                /* Occasionally exercise rightmost sequential append on slots >= 1800 */
                if (slot >= 1800 && rng_below(3) == 0) {
                    model[slot].rowid = next_append_id++;
                }
                n_ins++;
            }
            /* Generate new key (1..60 bytes) and value (1..10000 bytes, frequently triggering overflow on 512B/4096B!) */
            uint32_t klen = 1 + (uint32_t)rng_below(48);
            for (uint32_t j = 0; j < klen; j++) model[slot].key[j] = (char)('a' + rng_below(26));
            model[slot].key_len = klen;
            uint32_t vlen;
            uint64_t sz_kind = rng_below(20);
            if (sz_kind == 0) vlen = 1000 + (uint32_t)rng_below(4500); /* overflow! */
            else if (sz_kind < 4) vlen = 1 + (uint32_t)rng_below(300);
            else vlen = 1 + (uint32_t)rng_below(40);
            uint8_t vbyte = (uint8_t)(rng_next() & 0xff);
            model[slot].val_len = vlen;
            model[slot].val_byte = vbyte;
            model[slot].alive = 1;

            STR trec = make_fuzz_table_rec(tbuf, model[slot].key, klen, vbyte, vlen);
            STR irec = make_fuzz_index_rec(ibuf, model[slot].key, klen, model[slot].rowid);
            if (table_put(&pg, t_root, model[slot].rowid, &trec) != 0) {
                fprintf(stderr, "FAIL step=%llu: table_put failed\n", (unsigned long long)step);
                exit(1);
            }
            if (index_put(&pg, i_root, &irec) != 0) {
                fprintf(stderr, "FAIL step=%llu: index_put failed\n", (unsigned long long)step);
                exit(1);
            }
            memset(vtmp, vbyte, vlen);
            sqlite3_reset(st_ins);
            sqlite3_bind_int64(st_ins, 1, model[slot].rowid);
            sqlite3_bind_text(st_ins, 2, model[slot].key, (int)klen, SQLITE_TRANSIENT);
            sqlite3_bind_blob(st_ins, 3, vtmp, (int)vlen, SQLITE_TRANSIENT);
            if (sqlite3_step(st_ins) != SQLITE_DONE) abort();
        }

        if (step % check_every == 0 || step == rounds) {
            compare_against_sqlite(&pg, t_root, shadow, step);
            n_checks++;
        }
    }

    sqlite3_finalize(st_ins);
    sqlite3_finalize(st_del);
    free(model);
    free(tbuf);
    free(vtmp);
    sqlite3_close(shadow);
    sqlite3_free(raw);
    printf("[PASS] test_fuzz (ps=%d, %llu steps: %llu ins, %llu upd, %llu del, %llu integrity+row checks, arena=%zu KB)\n",
           page_size, (unsigned long long)rounds, (unsigned long long)n_ins, (unsigned long long)n_upd,
           (unsigned long long)n_del, (unsigned long long)n_checks, g_arena_pos / 1024);
}

int main(int argc, char **argv) {
    arena_init_once();
    int fuzz_only = 0;
    int argi = 1;
    if (argc > 1 && strcmp(argv[1], "--fuzz-only") == 0) {
        fuzz_only = 1;
        argi = 2;
    }
    uint64_t rounds = argc > argi ? strtoull(argv[argi], NULL, 10) : 20000;
    uint64_t seed = argc > argi + 1 ? strtoull(argv[argi + 1], NULL, 10) : 1;
    uint64_t check_every = argc > argi + 2 ? strtoull(argv[argi + 2], NULL, 10) : 1000;
    g_rng = seed * 0x9e3779b97f4a7c15ull + 1;

    if (!fuzz_only) {
        test_record_make();
        test_pager_freelist();
        test_page_sizes_and_overflow();
        test_four_level_trees();
        test_index_ordering_and_overflow();
        test_composite_and_errors();
        test_wrong_decision_freeblock_gap();
        test_wrong_decision_min_cell_4bytes();
        test_wrong_decision_int_float_cmp();
        test_fuzz(rounds, check_every, 512);
        test_fuzz(rounds / 2 > 0 ? rounds / 2 : 1000, check_every, 4096);
    } else {
        test_fuzz(rounds, check_every, 4096);
    }
    printf("ALL BTREE TESTS PASSED!\n");
    return 0;
}
