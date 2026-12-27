/* import.c: comprehensive test & benchmark harness for import.S (fta-fyk.3.5).
 * Links directly with real arm64/x86-64 objects (import.o, newdb.o, btree.o, db.o, rows.o,
 * store.o, jsonl.o, record.o, file.o, commit.o, errors.o, toon.o, line.o, setup.o, dates.o,
 * kern.o, text.o, sha256.o, shablock.o, rt.o) + -lsqlite3.
 */
#include <errno.h>
#include <execinfo.h>
#include <fcntl.h>
#include <signal.h>
#include <sqlite3.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

#include "api.h"
#include "db.h"
#include "page.h"
#include "hold.h"

extern uint8_t g_ctx[CTX_SIZE];
extern int64_t newdb_serialize(PAGER *pager, STR *out);

uint64_t text_is(const uint8_t *p, uint64_t n, const char *c) {
    return strlen(c) == n && memcmp(p, c, (size_t)n) == 0;
}
uint64_t c_length(const char *c) { return strlen(c); }
uint64_t c_equal(const char *a, uint64_t unused, const char *b) { (void)unused; return strcmp(a, b) == 0; }
const char *env_find(const char *name) {
    char **envp = *(char ***)(g_ctx + CTX_ENVP);
    size_t n = strlen(name);
    if (!envp) return NULL;
    for (size_t i = 0; envp[i]; i++) {
        if (strncmp(envp[i], name, n) == 0) return envp[i] + n;
    }
    return NULL;
}
void out_as_note(uint64_t from) { *(uint64_t *)(g_ctx + CTX_OUT_LEN) = from; }

struct SETUP {
    STR dir;
    STR jsonl;
    STR db;
    STR prefix;
    uint32_t has_jsonl;
    uint32_t has_db;
    void *cache;
    void *opened;
    uint64_t asks_waits;
    uint64_t bad_prefix;
    uint8_t _pad[SU_SIZE - 104];
};

static uint8_t g_arena[128u * 1024u * 1024u];
static uint8_t g_outbuf[8u * 1024u * 1024u];

static void reset_ctx(int64_t now_sec) {
    uint8_t *prev = *(uint8_t **)(g_ctx + CTX_ARENA_CUR);
    if (prev > g_arena && prev <= g_arena + sizeof(g_arena)) {
        memset(g_arena, 0, (size_t)(prev - g_arena));
    }
    memset(g_ctx, 0, sizeof(g_ctx));
    *(uint8_t **)(g_ctx + CTX_ARENA_CUR) = g_arena;
    *(uint8_t **)(g_ctx + CTX_ARENA_END) = g_arena + sizeof(g_arena);
    *(uint8_t **)(g_ctx + CTX_OUT_PTR) = g_outbuf;
    *(uint64_t *)(g_ctx + CTX_OUT_LEN) = 0;
    *(uint64_t *)(g_ctx + CTX_OUT_CAP) = sizeof(g_outbuf);
    *(int64_t *)(g_ctx + CTX_NOW_SEC) = now_sec;
    *(uint64_t *)(g_ctx + CTX_NOW_NSEC) = 0;
    static char *fake_argv[] = { "br", "sync", "--import-only", NULL };
    static char *fake_envp[] = { "PATH=/usr/bin:/bin", NULL };
    *(uint64_t *)(g_ctx + CTX_ARGC) = 3;
    *(char ***)(g_ctx + CTX_ARGV) = fake_argv;
    *(char ***)(g_ctx + CTX_ENVP) = fake_envp;
}

static int g_checks = 0, g_fails = 0;
#define CHECK(cond, msg) do { \
    g_checks++; \
    if (!(cond)) { fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); g_fails++; } \
} while (0)

static double now_ms(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (double)tv.tv_sec * 1000.0 + (double)tv.tv_usec / 1000.0;
}

static void write_file_all(const char *path, const void *p, size_t n) {
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) { perror(path); exit(2); }
    size_t off = 0;
    while (off < n) {
        ssize_t w = write(fd, (const uint8_t *)p + off, n - off);
        if (w <= 0) { perror("write"); exit(2); }
        off += (size_t)w;
    }
    close(fd);
}

static void check_sqlite_integrity(const char *path, const char *label) {
    sqlite3 *s = NULL;
    CHECK(sqlite3_open(path, &s) == SQLITE_OK, label);
    sqlite3_stmt *st = NULL;
    CHECK(sqlite3_prepare_v2(s, "PRAGMA integrity_check;", -1, &st, NULL) == SQLITE_OK, label);
    int rows = 0, ok = 0;
    while (sqlite3_step(st) == SQLITE_ROW) {
        const char *t = (const char *)sqlite3_column_text(st, 0);
        if (rows == 0 && t && strcmp(t, "ok") == 0) ok = 1;
        else fprintf(stderr, "integrity_check [%s]: %s\n", label, t ? t : "(null)");
        rows++;
    }
    sqlite3_finalize(st);
    sqlite3_close(s);
    CHECK(rows == 1 && ok == 1, label);
}

static int64_t query_i64(const char *path, const char *sql) {
    sqlite3 *s = NULL;
    if (sqlite3_open(path, &s) != SQLITE_OK) return -999999;
    sqlite3_stmt *st = NULL;
    int64_t v = -999999;
    if (sqlite3_prepare_v2(s, sql, -1, &st, NULL) == SQLITE_OK) {
        if (sqlite3_step(st) == SQLITE_ROW) v = sqlite3_column_int64(st, 0);
        sqlite3_finalize(st);
    }
    sqlite3_close(s);
    return v;
}

static void query_str(const char *path, const char *sql, char *buf, size_t cap) {
    buf[0] = '\0';
    sqlite3 *s = NULL;
    if (sqlite3_open(path, &s) != SQLITE_OK) return;
    sqlite3_stmt *st = NULL;
    if (sqlite3_prepare_v2(s, sql, -1, &st, NULL) == SQLITE_OK) {
        if (sqlite3_step(st) == SQLITE_ROW) {
            const char *t = (const char *)sqlite3_column_text(st, 0);
            if (t) { strncpy(buf, t, cap - 1); buf[cap - 1] = '\0'; }
        }
        sqlite3_finalize(st);
    }
    sqlite3_close(s);
}

/* Helper: write minimal 100-byte SQLite header onto page 1 for standalone bulk B-tree test */
static void stamp_min_header(PAGER *pager) {
    uint8_t *p1 = pager_write(pager, 1);
    memcpy(p1, "SQLite format 3\0", 16);
    memset(p1 + 16, 0, 84);
    p1[16] = 0x10; p1[17] = 0x00; /* 4096 */
    p1[18] = 1; p1[19] = 1;
    p1[21] = 64; p1[22] = 32; p1[23] = 32;
    p1[27] = 1; /* fcc = 1 */
    uint32_t pc = pager->page_count;
    p1[28] = (uint8_t)(pc >> 24); p1[29] = (uint8_t)(pc >> 16);
    p1[30] = (uint8_t)(pc >> 8);  p1[31] = (uint8_t)(pc);
    p1[43] = 1; /* schema cookie = 1 */
    p1[47] = 4; /* schema format = 4 */
    p1[59] = 1; /* UTF-8 */
    p1[95] = 1; /* version_valid_for = 1 */
    uint32_t ver = 3052000;
    p1[96] = (uint8_t)(ver >> 24); p1[97] = (uint8_t)(ver >> 16);
    p1[98] = (uint8_t)(ver >> 8);  p1[99] = (uint8_t)(ver);
}

static void test_bulk_btrees(const char *dir) {
    reset_ctx(1798336200);
    DB db;
    PAGER pager;
    memset(&db, 0, sizeof(db));
    db.page_size = 4096;
    db.usable = 4096;
    CHECK(pager_open(&db, &pager) == 0, "bulk pager_open");
    CHECK(pager_new(&pager) == 1, "bulk reserve page 1");

    /* Build 2,500 table rows including two huge overflow payloads (6,000B and 12,000B)
     * plus 2,500 sorted index keys including an overflow index key (1,500B)! */
    const int N = 2500;
    BULK_ROW *trows = (BULK_ROW *)arena_alloc((uint64_t)N * sizeof(BULK_ROW));
    STR *ikeys = (STR *)arena_alloc((uint64_t)N * sizeof(STR));
    char *big6k = (char *)arena_alloc(6001);
    memset(big6k, 'A', 6000);
    char *big12k = (char *)arena_alloc(12001);
    memset(big12k, 'B', 12000);
    char *big1500 = (char *)arena_alloc(1501);
    memset(big1500, 'K', 1500);

    for (int i = 0; i < N; i++) {
        char *kbuf = (char *)arena_alloc(32);
        int klen = snprintf(kbuf, 32, "key-%06d", i);
        DB_VAL tv[2];
        memset(tv, 0, sizeof(tv));
        tv[0].type = DB_VAL_TEXT;
        if (i == 1234) { tv[0].s.p = (const uint8_t *)big1500; tv[0].s.n = 1500; }
        else { tv[0].s.p = (const uint8_t *)kbuf; tv[0].s.n = (uint64_t)klen; }
        tv[1].type = DB_VAL_TEXT;
        if (i == 500) { tv[1].s.p = (const uint8_t *)big6k; tv[1].s.n = 6000; }
        else if (i == 2000) { tv[1].s.p = (const uint8_t *)big12k; tv[1].s.n = 12000; }
        else { tv[1].s.p = (const uint8_t *)kbuf; tv[1].s.n = (uint64_t)klen; }
        trows[i].rowid = (int64_t)(i + 1);
        record_make(tv, 2, &trows[i].rec);

        /* Index key: (col0, rowid). Note 'K'*1500 sorts BEFORE 'k' in ASCII! Put it in sorted position! */
        DB_VAL iv[2];
        memset(iv, 0, sizeof(iv));
        iv[0] = tv[0];
        iv[1].type = DB_VAL_INT;
        iv[1].i = (int64_t)(i + 1);
        record_make(iv, 2, &ikeys[i]);
    }
    /* Move i=1234 ('KKKK...') to index 0 so ikeys[] is strictly sorted in ASCII! */
    STR saved = ikeys[1234];
    memmove(&ikeys[1], &ikeys[0], 1234 * sizeof(STR));
    ikeys[0] = saved;

    uint32_t tbl_root = 0, idx_root = 0, m_root = 0;
    CHECK(btree_bulk_table(&pager, trows, (uint64_t)N, 0, &tbl_root) == 0, "btree_bulk_table 2500 rows");
    CHECK(btree_bulk_index(&pager, ikeys, (uint64_t)N, &idx_root) == 0, "btree_bulk_index 2500 keys");

    /* Write sqlite_master (2 rows: table t + index idx_t_k) onto page 1 */
    BULK_ROW mrows[2];
    DB_VAL mv[5];
    const char *sql_t = "CREATE TABLE t(k TEXT, v TEXT)";
    const char *sql_i = "CREATE INDEX idx_t_k ON t(k)";
    memset(mv, 0, sizeof(mv));
    mv[0].type = DB_VAL_TEXT; mv[0].s.p = (const uint8_t *)"table"; mv[0].s.n = 5;
    mv[1].type = DB_VAL_TEXT; mv[1].s.p = (const uint8_t *)"t"; mv[1].s.n = 1;
    mv[2].type = DB_VAL_TEXT; mv[2].s.p = (const uint8_t *)"t"; mv[2].s.n = 1;
    mv[3].type = DB_VAL_INT;  mv[3].i = tbl_root;
    mv[4].type = DB_VAL_TEXT; mv[4].s.p = (const uint8_t *)sql_t; mv[4].s.n = strlen(sql_t);
    mrows[0].rowid = 1; record_make(mv, 5, &mrows[0].rec);

    mv[0].s.p = (const uint8_t *)"index"; mv[0].s.n = 5;
    mv[1].s.p = (const uint8_t *)"idx_t_k"; mv[1].s.n = 7;
    mv[3].i = idx_root;
    mv[4].s.p = (const uint8_t *)sql_i; mv[4].s.n = strlen(sql_i);
    mrows[1].rowid = 2; record_make(mv, 5, &mrows[1].rec);

    CHECK(btree_bulk_table(&pager, mrows, 2, 1, &m_root) == 0, "btree_bulk_table master on page 1");
    CHECK(m_root == 1, "master root is page 1");
    stamp_min_header(&pager);

    STR raw_db = { NULL, 0 };
    CHECK(newdb_serialize(&pager, &raw_db) == 0, "serialize bulk btree test DB");
    char path[512];
    snprintf(path, sizeof(path), "%s/bulk_test.db", dir);
    write_file_all(path, raw_db.p, raw_db.n);

    check_sqlite_integrity(path, "bulk_test.db integrity_check");
    CHECK(query_i64(path, "SELECT count(*) FROM t;") == N, "bulk table row count == 2500");
    CHECK(query_i64(path, "SELECT length(v) FROM t WHERE rowid = 501;") == 6000, "bulk table 6k overflow");
    CHECK(query_i64(path, "SELECT length(v) FROM t WHERE rowid = 2001;") == 12000, "bulk table 12k overflow");
    CHECK(query_i64(path, "SELECT count(*) FROM t INDEXED BY idx_t_k WHERE k >= '';") == N, "bulk index full scan == 2500");
    CHECK(query_i64(path, "SELECT rowid FROM t INDEXED BY idx_t_k WHERE length(k) = 1500;") == 1235, "bulk index 1500B overflow lookup");
    printf("  [OK] test_bulk_btrees: 2500 rows + 2500 index keys + overflows (%llu pages)\n",
           (unsigned long long)pager.page_count);
}

static void init_setup(SETUP *su, const char *beads_dir, const char *db_path, const char *jsonl_path, const char *pfx) {
    memset(su, 0, sizeof(*su));
    su->dir.p = (const uint8_t *)beads_dir; su->dir.n = strlen(beads_dir);
    su->jsonl.p = (const uint8_t *)jsonl_path; su->jsonl.n = strlen(jsonl_path);
    su->db.p = (const uint8_t *)db_path; su->db.n = strlen(db_path);
    su->prefix.p = (const uint8_t *)pfx; su->prefix.n = strlen(pfx);
    su->has_jsonl = 1;
    su->has_db = (access(db_path, F_OK) == 0) ? 1 : 0;
}

static void test_fresh_and_merge_and_old(const char *dir) {
    char bdir[512], dbp[512], jp[512];
    snprintf(bdir, sizeof(bdir), "%s/case1/.beads", dir);
    snprintf(dbp, sizeof(dbp), "%s/beads.db", bdir);
    snprintf(jp, sizeof(jp), "%s/issues.jsonl", bdir);
    char mk[600];
    snprintf(mk, sizeof(mk), "mkdir -p %s", bdir);
    (void)system(mk);

    const char *j1 =
        "{\"id\":\"t-1\",\"title\":\"Epic parent\",\"status\":\"open\",\"priority\":1,\"issue_type\":\"epic\","
        "\"created_at\":\"2026-01-01T00:00:00Z\",\"updated_at\":\"2026-01-01T00:00:00Z\",\"labels\":[\"b\",\"a\"],"
        "\"comments\":[{\"id\":5,\"issue_id\":\"t-1\",\"author\":\"alice\",\"text\":\"first\",\"created_at\":\"2026-01-01T01:00:00Z\"}]}\n"
        "{\"id\":\"t-1.1\",\"title\":\"Child task\",\"status\":\"open\",\"priority\":2,\"issue_type\":\"task\","
        "\"created_at\":\"2026-01-01T00:00:00Z\",\"updated_at\":\"2026-01-01T00:00:00Z\","
        "\"dependencies\":[{\"issue_id\":\"t-1.1\",\"depends_on_id\":\"t-1\",\"type\":\"parent-child\",\"created_at\":\"2026-01-01T00:00:00Z\"},"
        "{\"issue_id\":\"t-1.1\",\"depends_on_id\":\"t-2\",\"type\":\"blocks\",\"created_at\":\"2026-01-01T00:00:00Z\"},"
        "{\"issue_id\":\"t-1.1\",\"depends_on_id\":\"ghost-9\",\"type\":\"blocks\",\"created_at\":\"2026-01-01T00:00:00Z\"}]}\n"
        "{\"id\":\"t-2\",\"title\":\"Blocker\",\"status\":\"open\",\"priority\":0,\"issue_type\":\"bug\","
        "\"external_ref\":\"EXT-2\",\"source_repo_path\":\"/repo/a\","
        "\"created_at\":\"2026-01-01T00:00:00Z\",\"updated_at\":\"2026-01-02T00:00:00Z\","
        "\"comments\":[{\"id\":6,\"issue_id\":\"t-2\",\"author\":\"bob\",\"text\":\"auto id\",\"created_at\":\"2026-01-02T01:00:00Z\"}]}\n"
        "{\"id\":\"t-3\",\"title\":\"Deleted\",\"status\":\"tombstone\",\"priority\":2,\"issue_type\":\"task\","
        "\"created_at\":\"2026-01-01T00:00:00Z\",\"updated_at\":\"2026-01-02T00:00:00Z\",\"deleted_at\":\"2026-01-02T00:00:00Z\"}\n"
        "{\"id\":\"t-wisp-1\",\"title\":\"Ephemeral\",\"status\":\"open\",\"priority\":2,\"issue_type\":\"task\",\"ephemeral\":true,"
        "\"created_at\":\"2026-01-01T00:00:00Z\",\"updated_at\":\"2026-01-01T00:00:00Z\"}\n";
    write_file_all(jp, j1, strlen(j1));

    reset_ctx(1798336200);
    SETUP su;
    init_setup(&su, bdir, dbp, jp, "t");
    IMPORT_RESULT res;
    CHECK(import_jsonl_to_db(&su, NULL, 0, IMPO_DEFAULT, NULL, &res) == 0, "fresh import_jsonl_to_db");
    CHECK(res.created == 4, "fresh created == 4 (wisp skipped)");
    CHECK(res.skipped == 1, "fresh skipped == 1 (wisp)");
    check_sqlite_integrity(dbp, "case1 fresh integrity_check");
    CHECK(query_i64(dbp, "SELECT count(*) FROM issues;") == 4, "case1 issues == 4");
    CHECK(query_i64(dbp, "SELECT count(*) FROM dependencies;") == 2, "case1 deps == 2 (ghost-9 dropped)");
    CHECK(query_i64(dbp, "SELECT seq FROM sqlite_sequence WHERE name='comments';") == 6, "case1 sqlite_sequence comments == 6");
    CHECK(query_i64(dbp, "SELECT last_child FROM child_counters WHERE parent_id='t-1';") == 1, "case1 child_counters t-1 == 1");
    char blk[256];
    query_str(dbp, "SELECT blocked_by FROM blocked_issues_cache WHERE issue_id='t-1';", blk, sizeof(blk));
    CHECK(strcmp(blk, "[\"t-1.1:child-open\"]") == 0, "case1 epic child-open");
    query_str(dbp, "SELECT blocked_by FROM blocked_issues_cache WHERE issue_id='t-1.1';", blk, sizeof(blk));
    CHECK(strcmp(blk, "[\"t-2:open\"]") == 0, "case1 direct blocker");

    /* Second import: incremental merge!
     * - t-2 updated via external_ref alias "t-alias" with empty source_repo_path (must preserve /repo/a!) + new comment
     * - t-3 resurrection attempt (must be tombstone_skipped!)
     * - t-1 older/equal skipped, with one new comment unioned!
     * - t-1.1 omitted from JSONL -> must stay in DB and appear in import_omitted_ids!
     * - t-4 brand-new created! */
    const char *j2 =
        "{\"id\":\"t-1\",\"title\":\"Epic parent\",\"status\":\"open\",\"priority\":1,\"issue_type\":\"epic\","
        "\"created_at\":\"2026-01-01T00:00:00Z\",\"updated_at\":\"2026-01-01T00:00:00Z\",\"labels\":[\"a\",\"b\"],"
        "\"comments\":[{\"id\":5,\"issue_id\":\"t-1\",\"author\":\"alice\",\"text\":\"first\",\"created_at\":\"2026-01-01T01:00:00Z\"},"
        "{\"id\":7,\"issue_id\":\"t-1\",\"author\":\"carol\",\"text\":\"unioned\",\"created_at\":\"2026-01-03T00:00:00Z\"}]}\n"
        "{\"id\":\"t-alias\",\"title\":\"Blocker UPDATED\",\"status\":\"in_progress\",\"priority\":0,\"issue_type\":\"bug\","
        "\"external_ref\":\"EXT-2\","
        "\"created_at\":\"2026-01-01T00:00:00Z\",\"updated_at\":\"2026-01-05T00:00:00Z\","
        "\"comments\":[{\"id\":99,\"issue_id\":\"t-alias\",\"author\":\"dave\",\"text\":\"updated cmt\",\"created_at\":\"2026-01-05T00:00:00Z\"}]}\n"
        "{\"id\":\"t-3\",\"title\":\"Resurrect try\",\"status\":\"open\",\"priority\":2,\"issue_type\":\"task\","
        "\"created_at\":\"2026-01-01T00:00:00Z\",\"updated_at\":\"2026-01-09T00:00:00Z\"}\n"
        "{\"id\":\"t-4\",\"title\":\"Brand new\",\"status\":\"open\",\"priority\":3,\"issue_type\":\"task\","
        "\"created_at\":\"2026-01-04T00:00:00Z\",\"updated_at\":\"2026-01-04T00:00:00Z\"}\n";
    write_file_all(jp, j2, strlen(j2));
    reset_ctx(1798336300);
    init_setup(&su, bdir, dbp, jp, "t");
    CHECK(import_jsonl_to_db(&su, NULL, 0, IMPO_DEFAULT, NULL, &res) == 0, "incremental merge import_jsonl_to_db");
    CHECK(res.created == 1, "merge created == 1 (t-4)");
    CHECK(res.updated == 1, "merge updated == 1 (t-2 via EXT-2)");
    CHECK(res.skipped == 1, "merge skipped == 1 (t-1)");
    CHECK(res.tombstone_skipped == 1, "merge tombstone_skipped == 1 (t-3)");
    check_sqlite_integrity(dbp, "case1 merge integrity_check");
    CHECK(query_i64(dbp, "SELECT count(*) FROM issues;") == 5, "merge issues == 5");
    query_str(dbp, "SELECT title FROM issues WHERE id='t-2';", blk, sizeof(blk));
    CHECK(strcmp(blk, "Blocker UPDATED") == 0, "merge t-2 updated via EXT-2");
    query_str(dbp, "SELECT source_repo_path FROM issues WHERE id='t-2';", blk, sizeof(blk));
    CHECK(strcmp(blk, "/repo/a") == 0, "merge t-2 preserved source_repo_path");
    query_str(dbp, "SELECT status FROM issues WHERE id='t-3';", blk, sizeof(blk));
    CHECK(strcmp(blk, "tombstone") == 0, "merge t-3 tombstone protected");
    CHECK(query_i64(dbp, "SELECT count(*) FROM comments WHERE issue_id='t-1';") == 2, "merge t-1 unioned comment");
    CHECK(query_i64(dbp, "SELECT count(*) FROM comments WHERE issue_id='t-2';") == 2, "merge t-2 unioned comment");
    query_str(dbp, "SELECT value FROM metadata WHERE key='import_omitted_ids';", blk, sizeof(blk));
    CHECK(strcmp(blk, "[\"t-1.1\"]") == 0, "merge import_omitted_ids == [\"t-1.1\"]");
    query_str(dbp, "SELECT value FROM metadata WHERE key='needs_flush';", blk, sizeof(blk));
    CHECK(strcmp(blk, "true") == 0, "merge needs_flush == true (uncertified local wins)");

    /* Third test: current shortcut (same JSONL -> IRF_CURRENT)! */
    reset_ctx(1798336400);
    init_setup(&su, bdir, dbp, jp, "t");
    /* Wait: DB has 5 exportable issues while j2 has 4 -> not current (matching br!). Let's import with --force! */
    CHECK(import_jsonl_to_db(&su, NULL, IMPF_FORCE, IMPO_DEFAULT, NULL, &res) == 0, "force import");
    check_sqlite_integrity(dbp, "case1 force integrity_check");
    CHECK(query_i64(dbp, "SELECT count(*) FROM issues;") == 4, "force issues == 4 (t-3 tombstone kept, t-1.1 gone)");

    /* Fourth test: old schema user_version = 12 safe audit vs DB-only refusal */
    sqlite3 *s = NULL;
    CHECK(sqlite3_open(dbp, &s) == SQLITE_OK, "open for schema=12 downgrade");
    CHECK(sqlite3_exec(s, "PRAGMA user_version = 12;", NULL, NULL, NULL) == SQLITE_OK, "set user_version=12");
    sqlite3_close(s);

    /* After --force of j2, DB has t-1, t-alias, t-3, t-4. A JSONL missing t-alias -> MUST REFUSE (1)! */
    const char *j_missing =
        "{\"id\":\"t-1\",\"title\":\"Epic\",\"status\":\"open\",\"priority\":1,\"issue_type\":\"epic\",\"created_at\":\"2026-01-01T00:00:00Z\",\"updated_at\":\"2026-02-01T00:00:00Z\"}\n"
        "{\"id\":\"t-2\",\"title\":\"Other\",\"status\":\"open\",\"priority\":0,\"issue_type\":\"bug\",\"created_at\":\"2026-01-01T00:00:00Z\",\"updated_at\":\"2026-02-01T00:00:00Z\"}\n"
        "{\"id\":\"t-3\",\"title\":\"Del\",\"status\":\"tombstone\",\"priority\":2,\"issue_type\":\"task\",\"created_at\":\"2026-01-01T00:00:00Z\",\"updated_at\":\"2026-02-01T00:00:00Z\"}\n"
        "{\"id\":\"t-4\",\"title\":\"New\",\"status\":\"open\",\"priority\":3,\"issue_type\":\"task\",\"created_at\":\"2026-01-04T00:00:00Z\",\"updated_at\":\"2026-02-01T00:00:00Z\"}\n";
    reset_ctx(1798336500);
    STR jms = { (const uint8_t *)j_missing, strlen(j_missing) };
    uint32_t ver = 99;
    CHECK(import_old_schema_safe(dbp, &jms, &ver) == 1, "old schema DB-only row refused (1)");
    CHECK(ver == 12, "old schema reported ver == 12");

    /* Now write a JSONL that carries all 4 DB IDs (t-1, t-alias, t-3, t-4) with newer updated_at -> MUST BE SAFE (0)! */
    const char *j_carry =
        "{\"id\":\"t-1\",\"title\":\"Epic\",\"status\":\"open\",\"priority\":1,\"issue_type\":\"epic\",\"created_at\":\"2026-01-01T00:00:00Z\",\"updated_at\":\"2026-02-01T00:00:00Z\"}\n"
        "{\"id\":\"t-alias\",\"title\":\"Blk\",\"status\":\"open\",\"priority\":0,\"issue_type\":\"bug\",\"created_at\":\"2026-01-01T00:00:00Z\",\"updated_at\":\"2026-02-01T00:00:00Z\"}\n"
        "{\"id\":\"t-3\",\"title\":\"Del\",\"status\":\"tombstone\",\"priority\":2,\"issue_type\":\"task\",\"created_at\":\"2026-01-01T00:00:00Z\",\"updated_at\":\"2026-02-01T00:00:00Z\"}\n"
        "{\"id\":\"t-4\",\"title\":\"New\",\"status\":\"open\",\"priority\":3,\"issue_type\":\"task\",\"created_at\":\"2026-01-04T00:00:00Z\",\"updated_at\":\"2026-02-01T00:00:00Z\"}\n";
    write_file_all(jp, j_carry, strlen(j_carry));
    STR jcs = { (const uint8_t *)j_carry, strlen(j_carry) };
    CHECK(import_old_schema_safe(dbp, &jcs, &ver) == 0, "old schema fully carried -> safe (0)");
    init_setup(&su, bdir, dbp, jp, "t");
    CHECK(import_jsonl_to_db(&su, NULL, 0, IMPO_DEFAULT, NULL, &res) == 0, "old schema auto-upgrade commit");
    check_sqlite_integrity(dbp, "case1 upgraded schema-19 integrity_check");
    CHECK(query_i64(dbp, "PRAGMA user_version;") == 19, "upgraded user_version == 19");
    struct stat st;
    CHECK(stat(dbp, &st) == 0 && (st.st_mode & 0777) == 0600, "upgraded schema-19 DB mode == 0600");

    /* Fifth test: --rename-prefix */
    const char *j_rn =
        "{\"id\":\"old-1\",\"title\":\"One\",\"status\":\"open\",\"priority\":2,\"issue_type\":\"task\",\"created_at\":\"2026-01-01T00:00:00Z\",\"updated_at\":\"2026-03-01T00:00:00Z\"}\n"
        "{\"id\":\"old-2\",\"title\":\"Two\",\"status\":\"open\",\"priority\":2,\"issue_type\":\"task\",\"created_at\":\"2026-01-01T00:00:00Z\",\"updated_at\":\"2026-03-01T00:00:00Z\","
        "\"dependencies\":[{\"issue_id\":\"old-2\",\"depends_on_id\":\"old-1\",\"type\":\"blocks\",\"created_at\":\"2026-01-01T00:00:00Z\"}]}\n";
    write_file_all(jp, j_rn, strlen(j_rn));
    reset_ctx(1798336600);
    init_setup(&su, bdir, dbp, jp, "zz");
    CHECK(import_jsonl_to_db(&su, NULL, IMPF_FORCE | IMPF_RENAME_PREFIX, IMPO_DEFAULT, NULL, &res) == 0, "rename-prefix force");
    CHECK(res.n_renames == 2, "rename-prefix count == 2");
    check_sqlite_integrity(dbp, "case1 rename-prefix integrity_check");
    CHECK(query_i64(dbp, "SELECT count(*) FROM issues WHERE id IN ('zz-1','zz-2');") == 2, "renamed issues zz-1 & zz-2");
    CHECK(query_i64(dbp, "SELECT count(*) FROM dependencies WHERE issue_id='zz-2' AND depends_on_id='zz-1';") == 1, "renamed dep zz-2 -> zz-1");
    printf("  [OK] test_fresh_and_merge_and_old passed\n");
}

static void benchmark_5000(const char *dir) {
    char bdir[512], dbp[512], jp[512], mk[600];
    snprintf(bdir, sizeof(bdir), "%s/bench5k/.beads", dir);
    snprintf(dbp, sizeof(dbp), "%s/beads.db", bdir);
    snprintf(jp, sizeof(jp), "%s/issues.jsonl", bdir);
    snprintf(mk, sizeof(mk), "mkdir -p %s", bdir);
    (void)system(mk);

    const int N = 5000;
    size_t cap = (size_t)N * 512;
    char *buf = (char *)malloc(cap);
    size_t len = 0;
    for (int i = 1; i <= N; i++) {
        int n;
        if (i > 1 && (i % 5) == 0) {
            n = snprintf(buf + len, cap - len,
                "{\"id\":\"bm-%d\",\"title\":\"Benchmark issue %d\",\"description\":\"Details for item %d\","
                "\"status\":\"open\",\"priority\":%d,\"issue_type\":\"task\","
                "\"created_at\":\"2026-01-01T00:00:00Z\",\"updated_at\":\"2026-01-02T00:00:00Z\","
                "\"labels\":[\"bench\",\"grp-%d\"],"
                "\"dependencies\":[{\"issue_id\":\"bm-%d\",\"depends_on_id\":\"bm-%d\",\"type\":\"blocks\",\"created_at\":\"2026-01-01T00:00:00Z\"}]}\n",
                i, i, i, i % 5, i % 10, i, i - 1);
        } else {
            n = snprintf(buf + len, cap - len,
                "{\"id\":\"bm-%d\",\"title\":\"Benchmark issue %d\",\"description\":\"Details for item %d\","
                "\"status\":\"open\",\"priority\":%d,\"issue_type\":\"task\","
                "\"created_at\":\"2026-01-01T00:00:00Z\",\"updated_at\":\"2026-01-02T00:00:00Z\","
                "\"labels\":[\"bench\"]}\n",
                i, i, i, i % 5);
        }
        len += (size_t)n;
    }
    write_file_all(jp, buf, len);
    free(buf);

    reset_ctx(1798337000);
    SETUP su;
    init_setup(&su, bdir, dbp, jp, "bm");
    IMPORT_RESULT res;
    double t0 = now_ms();
    int64_t rc = import_jsonl_to_db(&su, NULL, 0, IMPO_DEFAULT, NULL, &res);
    double t1 = now_ms();
    CHECK(rc == 0, "bench5k import_jsonl_to_db == 0");
    CHECK(res.created == (uint64_t)N, "bench5k created == 5000");
    check_sqlite_integrity(dbp, "bench5k integrity_check");
    CHECK(query_i64(dbp, "SELECT count(*) FROM issues;") == N, "bench5k issues == 5000");
    CHECK(query_i64(dbp, "SELECT count(*) FROM dependencies;") == 1000, "bench5k deps == 1000");
    CHECK(query_i64(dbp, "SELECT count(*) FROM blocked_issues_cache;") == 1000, "bench5k blocked == 1000");
    printf("  [BENCH] 5,000 issues + 6,000 labels + 1,000 deps (all 18 tables + 55 indexes + fsync commit): %.1f ms\n", t1 - t0);
}

static void crash_handler(int sig) {
    void *bt[32];
    int n = backtrace(bt, 32);
    fprintf(stderr, "\nCRASH signal %d:\n", sig);
    fflush(stderr);
    backtrace_symbols_fd(bt, n, 2);
    _exit(128 + sig);
}

int64_t br_main(void) {
    signal(SIGSEGV, crash_handler);
    signal(SIGBUS, crash_handler);
    int argc = (int)*(uint64_t *)(g_ctx + CTX_ARGC);
    char **argv = *(char ***)(g_ctx + CTX_ARGV);
    const char *dir = (argc > 1) ? argv[1] : "/tmp/imp_c_test";
    char mk[600];
    snprintf(mk, sizeof(mk), "mkdir -p %s", dir);
    (void)system(mk);

    test_bulk_btrees(dir);
    test_fresh_and_merge_and_old(dir);
    benchmark_5000(dir);

    printf("import.c: %d checks, %d failures\n", g_checks, g_fails);
    fflush(stdout);
    fflush(stderr);
    return g_fails ? 1 : 0;
}
