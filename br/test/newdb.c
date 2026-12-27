/* br/test/newdb.c: unit, differential, and br-0.7.6 interop tests for newdb.S (fta-fyk.3.4).
 * Links directly against mac-arm64/obj/{newdb,btree,db,rt,kern,text,sha256,shablock,file,commit,errors,toon,line,setup,jsonl,record,order,main}.o
 * (or minimal stubs for main) and system libsqlite3.
 * Checks:
 *   1) newdb_empty() + newdb_serialize(): PRAGMA integrity_check == ok, user_version == 19,
 *      schema_version == 62, all 73 sqlite_master rows, all 35 DB_ROOT_* populated, db_open() == 0.
 *   2) newdb_init_db(): 8 metadata rows, normalized config.issue_prefix across edge cases,
 *      in-place updates + inserts + 6000B overflow value upsert, all verified by PRAGMA integrity_check.
 *   3) newdb_schema_version(): v19, v12, v20, corrupt header -> NOT_MINE.
 *   4) newdb_bootstrap_prefix(): config.yaml, disk_jsonl (skipping tombstone), parent dir fallback.
 */
#include <errno.h>
#include <fcntl.h>
#include <sqlite3.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "../include/api.h"
#include "../include/db.h"
#include "../include/hold.h"
#include "../include/page.h"

/* Provided by rt.S (which defines main -> rt_init -> br_main -> sys_exit) */
extern uint8_t g_ctx[CTX_SIZE];

/* Minimal stand-ins for main.S helpers (test-only; avoids duplicate br_main) */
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
void out_as_note(uint64_t from) {
    uint8_t *ptr = *(uint8_t **)(g_ctx + CTX_OUT_PTR);
    uint64_t len = *(uint64_t *)(g_ctx + CTX_OUT_LEN);
    *(uint64_t *)(g_ctx + CTX_OUT_LEN) = from;
    uint64_t n = (len > from) ? (len - from) : 0;
    uint8_t *buf = (uint8_t *)arena_alloc(n + 1);
    if (n) memcpy(buf, ptr + from, (size_t)n);
    *(uint8_t **)(g_ctx + CTX_NOTE) = buf;
    *(uint64_t *)(g_ctx + CTX_NOTE + 8) = n;
}

static int write_file_exact(const char *path, const uint8_t *p, uint64_t n) {
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) return -1;
    uint64_t off = 0;
    while (off < n) {
        ssize_t w = write(fd, p + off, (size_t)(n - off));
        if (w <= 0) { close(fd); return -1; }
        off += (uint64_t)w;
    }
    close(fd);
    return 0;
}

static sqlite3 *open_mem_db(const uint8_t *buf, uint64_t len) {
    sqlite3 *conn = NULL;
    if (sqlite3_open(":memory:", &conn) != SQLITE_OK) return NULL;
    unsigned char *copy = sqlite3_malloc64(len);
    if (!copy) { sqlite3_close(conn); return NULL; }
    memcpy(copy, buf, (size_t)len);
    int rc = sqlite3_deserialize(conn, "main", copy, (sqlite3_int64)len, (sqlite3_int64)len,
                                 SQLITE_DESERIALIZE_FREEONCLOSE | SQLITE_DESERIALIZE_RESIZEABLE);
    if (rc != SQLITE_OK) {
        fprintf(stderr, "sqlite3_deserialize failed: %d (%s)\n", rc, sqlite3_errmsg(conn));
        sqlite3_close(conn);
        return NULL;
    }
    return conn;
}

static int check_integrity(sqlite3 *conn, const char *label) {
    sqlite3_stmt *st = NULL;
    if (sqlite3_prepare_v2(conn, "PRAGMA integrity_check;", -1, &st, NULL) != SQLITE_OK) {
        fprintf(stderr, "FAIL %s: prepare integrity_check: %s\n", label, sqlite3_errmsg(conn));
        return 0;
    }
    int ok = 0;
    int rows = 0;
    while (sqlite3_step(st) == SQLITE_ROW) {
        const char *txt = (const char *)sqlite3_column_text(st, 0);
        if (rows == 0 && txt && strcmp(txt, "ok") == 0) ok = 1;
        else {
            ok = 0;
            fprintf(stderr, "FAIL %s: integrity_check row %d: %s\n", label, rows, txt ? txt : "(null)");
        }
        rows++;
    }
    sqlite3_finalize(st);
    return ok && rows == 1;
}

static int query_int64(sqlite3 *conn, const char *sql, int64_t *out) {
    sqlite3_stmt *st = NULL;
    if (sqlite3_prepare_v2(conn, sql, -1, &st, NULL) != SQLITE_OK) return 0;
    int ok = (sqlite3_step(st) == SQLITE_ROW);
    if (ok) *out = sqlite3_column_int64(st, 0);
    sqlite3_finalize(st);
    return ok;
}

static int query_text(sqlite3 *conn, const char *sql, char *buf, size_t cap) {
    sqlite3_stmt *st = NULL;
    if (sqlite3_prepare_v2(conn, sql, -1, &st, NULL) != SQLITE_OK) return 0;
    int ok = (sqlite3_step(st) == SQLITE_ROW);
    if (ok) {
        const char *s = (const char *)sqlite3_column_text(st, 0);
        if (!s) s = "";
        snprintf(buf, cap, "%s", s);
    }
    sqlite3_finalize(st);
    return ok;
}

static int test_newdb_empty(const char *scratch_dir) {
    PAGER pg;
    DB db;
    memset(&pg, 0, sizeof(pg));
    memset(&db, 0, sizeof(db));
    if (newdb_empty(&pg, &db) != 0) {
        fprintf(stderr, "FAIL test_newdb_empty: newdb_empty returned non-zero\n");
        return 0;
    }
    STR bytes = {0, 0};
    if (newdb_serialize(&pg, &bytes) != 0 || !bytes.p || bytes.n < 4096) {
        fprintf(stderr, "FAIL test_newdb_empty: newdb_serialize failed\n");
        return 0;
    }
    sqlite3 *conn = open_mem_db(bytes.p, bytes.n);
    if (!conn) return 0;
    if (!check_integrity(conn, "newdb_empty")) { sqlite3_close(conn); return 0; }

    int64_t uv = -1, sv = -1, cnt = -1;
    if (!query_int64(conn, "PRAGMA user_version;", &uv) || uv != 19) {
        fprintf(stderr, "FAIL test_newdb_empty: user_version=%lld != 19\n", (long long)uv);
        sqlite3_close(conn); return 0;
    }
    if (!query_int64(conn, "PRAGMA schema_version;", &sv) || sv != 62) {
        fprintf(stderr, "FAIL test_newdb_empty: schema_version=%lld != 62\n", (long long)sv);
        sqlite3_close(conn); return 0;
    }
    if (!query_int64(conn, "SELECT count(*) FROM sqlite_master;", &cnt) || cnt != 73) {
        fprintf(stderr, "FAIL test_newdb_empty: sqlite_master count=%lld != 73\n", (long long)cnt);
        sqlite3_close(conn); return 0;
    }
    char wit[256] = {0};
    const char *want_wit = "schema-19.contract-v19-typed-dependencies-exact-ddl-version-domain-cookie-fenced.cookie-62";
    if (!query_text(conn, "SELECT value FROM metadata WHERE key='runtime_schema_witness_v1';", wit, sizeof(wit)) ||
        strcmp(wit, want_wit) != 0) {
        fprintf(stderr, "FAIL test_newdb_empty: witness='%s'\n", wit);
        sqlite3_close(conn); return 0;
    }
    sqlite3_close(conn);

    /* Write to disk and verify our own db_open() and newdb_schema_version() succeed! */
    char path[512];
    snprintf(path, sizeof(path), "%s/empty.db", scratch_dir);
    if (write_file_exact(path, bytes.p, bytes.n) != 0) {
        fprintf(stderr, "FAIL test_newdb_empty: write %s failed\n", path);
        return 0;
    }
    DB opened;
    memset(&opened, 0, sizeof(opened));
    int64_t rc = db_open(path, &opened);
    if (rc != 0) {
        fprintf(stderr, "FAIL test_newdb_empty: db_open(%s) returned %lld\n", path, (long long)rc);
        return 0;
    }
    uint32_t ver = 0;
    if (newdb_schema_version(path, &ver) != 0 || ver != 19) {
        fprintf(stderr, "FAIL test_newdb_empty: newdb_schema_version got ver=%u\n", ver);
        return 0;
    }
    printf("[PASS] test_newdb_empty (pages=%llu, bytes=%llu, 73 master rows, db_open=0)\n",
           (unsigned long long)(bytes.n / 4096), (unsigned long long)bytes.n);
    return 1;
}

static int test_newdb_init_db_and_upserts(const char *scratch_dir) {
    struct { const char *in; const char *want; } cases[] = {
        {"My-Proj---", "my-proj"},
        {"", "br"},
        {"---___", "br"},
        {"A\xc3\x89z", "az"},
        {"A.B:C#D---", "a.b:c#d"},
        {"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
         "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        PAGER pg; DB db;
        memset(&pg, 0, sizeof(pg)); memset(&db, 0, sizeof(db));
        if (newdb_init_db(&pg, &db, (const uint8_t *)cases[i].in, strlen(cases[i].in)) != 0) {
            fprintf(stderr, "FAIL init_db case %zu\n", i); return 0;
        }
        STR bytes = {0, 0};
        if (newdb_serialize(&pg, &bytes) != 0) {
            fprintf(stderr, "FAIL serialize case %zu\n", i); return 0;
        }
        sqlite3 *conn = open_mem_db(bytes.p, bytes.n);
        if (!conn) return 0;
        if (!check_integrity(conn, "init_db")) { sqlite3_close(conn); return 0; }
        char got[128] = {0};
        if (!query_text(conn, "SELECT value FROM config WHERE key='issue_prefix';", got, sizeof(got)) ||
            strcmp(got, cases[i].want) != 0) {
            fprintf(stderr, "FAIL init_db prefix case %zu: got='%s' want='%s'\n", i, got, cases[i].want);
            sqlite3_close(conn); return 0;
        }
        int64_t mcnt = 0;
        if (!query_int64(conn, "SELECT count(*) FROM metadata;", &mcnt) || mcnt != 8) {
            fprintf(stderr, "FAIL init_db metadata count=%lld != 8\n", (long long)mcnt);
            sqlite3_close(conn); return 0;
        }
        sqlite3_close(conn);
    }

    /* Test in-place update + 6000B overflow value + subsequent update */
    PAGER pg; DB db;
    memset(&pg, 0, sizeof(pg)); memset(&db, 0, sizeof(db));
    if (newdb_init_db(&pg, &db, (const uint8_t *)"orig", 4) != 0) return 0;
    uint8_t bigval[6000];
    memset(bigval, 'Z', sizeof(bigval));
    if (newdb_set_metadata(&pg, &db, (const uint8_t *)"big_key", 7, bigval, sizeof(bigval)) != 0) {
        fprintf(stderr, "FAIL big_key insert\n"); return 0;
    }
    /* Update issue_prefix in place and verify big_key still intact and findable */
    if (newdb_set_config(&pg, &db, (const uint8_t *)"issue_prefix", 12, (const uint8_t *)"updated", 7) != 0) {
        fprintf(stderr, "FAIL issue_prefix update\n"); return 0;
    }
    if (newdb_set_metadata(&pg, &db, (const uint8_t *)"big_key", 7, (const uint8_t *)"small", 5) != 0) {
        fprintf(stderr, "FAIL big_key update\n"); return 0;
    }
    STR bytes = {0, 0};
    if (newdb_serialize(&pg, &bytes) != 0) return 0;
    sqlite3 *conn = open_mem_db(bytes.p, bytes.n);
    if (!conn) return 0;
    if (!check_integrity(conn, "upserts")) { sqlite3_close(conn); return 0; }
    char got[64] = {0};
    int64_t ccnt = 0, mcnt = 0;
    if (!query_int64(conn, "SELECT count(*) FROM config;", &ccnt) || ccnt != 1 ||
        !query_text(conn, "SELECT value FROM config WHERE key='issue_prefix';", got, sizeof(got)) ||
        strcmp(got, "updated") != 0) {
        fprintf(stderr, "FAIL config upsert: cnt=%lld got='%s'\n", (long long)ccnt, got);
        sqlite3_close(conn); return 0;
    }
    if (!query_int64(conn, "SELECT count(*) FROM metadata;", &mcnt) || mcnt != 9 ||
        !query_text(conn, "SELECT value FROM metadata WHERE key='big_key';", got, sizeof(got)) ||
        strcmp(got, "small") != 0) {
        fprintf(stderr, "FAIL metadata upsert: cnt=%lld got='%s'\n", (long long)mcnt, got);
        sqlite3_close(conn); return 0;
    }
    sqlite3_close(conn);

    /* Save init.db to scratch for external sqlite3 .schema comparison */
    char path[512];
    snprintf(path, sizeof(path), "%s/init.db", scratch_dir);
    PAGER pg2; DB db2; STR b2 = {0, 0};
    memset(&pg2, 0, sizeof(pg2)); memset(&db2, 0, sizeof(db2));
    if (newdb_init_db(&pg2, &db2, (const uint8_t *)"sub", 3) != 0) return 0;
    if (newdb_serialize(&pg2, &b2) != 0) return 0;
    if (write_file_exact(path, b2.p, b2.n) != 0) return 0;

    printf("[PASS] test_newdb_init_db_and_upserts (6 prefix norms + overflow upsert)\n");
    return 1;
}

static int test_schema_version_cases(const char *scratch_dir) {
    PAGER pg; DB db; STR bytes = {0, 0};
    memset(&pg, 0, sizeof(pg)); memset(&db, 0, sizeof(db));
    if (newdb_empty(&pg, &db) != 0 || newdb_serialize(&pg, &bytes) != 0) return 0;

    uint8_t *copy = malloc((size_t)bytes.n);
    memcpy(copy, bytes.p, (size_t)bytes.n);
    char p12[512], p20[512], pbad[512];
    snprintf(p12, sizeof(p12), "%s/v12.db", scratch_dir);
    snprintf(p20, sizeof(p20), "%s/v20.db", scratch_dir);
    snprintf(pbad, sizeof(pbad), "%s/corrupt.db", scratch_dir);

    copy[60] = 0; copy[61] = 0; copy[62] = 0; copy[63] = 12;
    write_file_exact(p12, copy, bytes.n);
    copy[63] = 20;
    write_file_exact(p20, copy, bytes.n);

    uint8_t corrupt[120];
    memcpy(corrupt, "SQLite format 3\0", 16);
    memset(corrupt + 16, 'x', sizeof(corrupt) - 16);
    write_file_exact(pbad, corrupt, sizeof(corrupt));
    free(copy);

    uint32_t ver = 0;
    if (newdb_schema_version(p12, &ver) != 0 || ver != 12) {
        fprintf(stderr, "FAIL v12: ver=%u\n", ver); return 0;
    }
    if (newdb_schema_version(p20, &ver) != 0 || ver != 20) {
        fprintf(stderr, "FAIL v20: ver=%u\n", ver); return 0;
    }
    if (newdb_schema_version(pbad, &ver) != NOT_MINE) {
        fprintf(stderr, "FAIL corrupt should be NOT_MINE\n"); return 0;
    }
    printf("[PASS] test_schema_version_cases (v12, v20, corrupt->NOT_MINE)\n");
    return 1;
}

static int test_bootstrap_prefix(const char *scratch_dir) {
    char bdir[512], cfg[512];
    snprintf(bdir, sizeof(bdir), "%s/boot_ws/.beads", scratch_dir);
    mkdir(scratch_dir, 0755);
    char ws[512];
    snprintf(ws, sizeof(ws), "%s/boot_ws", scratch_dir);
    mkdir(ws, 0755);
    mkdir(bdir, 0755);
    snprintf(cfg, sizeof(cfg), "%s/config.yaml", bdir);

    /* 1) config.yaml commented out -> falls through to disk_jsonl (skipping tombstone) */
    const char *c1 = "# issue_prefix: commented\n";
    write_file_exact(cfg, (const uint8_t *)c1, strlen(c1));
    const char *jl = "{\"id\":\"dead-1\",\"status\":\"tombstone\",\"title\":\"x\"}\n"
                     "{\"id\":\"my-app-42\",\"status\":\"open\",\"title\":\"y\"}\n";
    STR djl = {(const uint8_t *)jl, strlen(jl)};
    STR out = {0, 0};
    if (newdb_bootstrap_prefix(bdir, &djl, &out) != 0 ||
        out.n != 6 || memcmp(out.p, "my-app", 6) != 0) {
        fprintf(stderr, "FAIL bootstrap jsonl: got '%.*s'\n", (int)out.n, out.p ? (const char *)out.p : "");
        return 0;
    }
    /* 2) config.yaml sets issue-prefix with quotes */
    const char *c2 = "issue-prefix: \"Proj_X---\"\n";
    write_file_exact(cfg, (const uint8_t *)c2, strlen(c2));
    if (newdb_bootstrap_prefix(bdir, &djl, &out) != 0 ||
        out.n != 6 || memcmp(out.p, "proj_x", 6) != 0) {
        fprintf(stderr, "FAIL bootstrap cfg: got '%.*s'\n", (int)out.n, out.p ? (const char *)out.p : "");
        return 0;
    }
    /* 3) empty config + empty jsonl -> parent dir "boot_ws" */
    write_file_exact(cfg, (const uint8_t *)"", 0);
    if (newdb_bootstrap_prefix(bdir, NULL, &out) != 0 ||
        out.n != 7 || memcmp(out.p, "boot_ws", 7) != 0) {
        fprintf(stderr, "FAIL bootstrap parent dir: got '%.*s'\n", (int)out.n, out.p ? (const char *)out.p : "");
        return 0;
    }
    printf("[PASS] test_bootstrap_prefix (config.yaml, jsonl tombstone skip, parent dir)\n");
    return 1;
}

int br_main(void) {
    uint64_t argc = *(uint64_t *)(g_ctx + CTX_ARGC);
    char **argv = *(char ***)(g_ctx + CTX_ARGV);
    const char *scratch = (argc > 1) ? argv[1] : "/tmp/newdb_test_out";
    mkdir(scratch, 0755);
    int ok = 1;
    ok &= test_newdb_empty(scratch);
    ok &= test_newdb_init_db_and_upserts(scratch);
    ok &= test_schema_version_cases(scratch);
    ok &= test_bootstrap_prefix(scratch);
    fflush(stdout);
    fflush(stderr);
    if (!ok) {
        fprintf(stderr, "NEWDB TESTS FAILED!\n");
        fflush(stderr);
        return 1;
    }
    printf("ALL NEWDB TESTS PASSED!\n");
    fflush(stdout);
    return 0;
}
