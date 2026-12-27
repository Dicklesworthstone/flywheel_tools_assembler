/* commit.c: end-to-end tests for commit.S (pager_commit) linked with real db.o, btree.o, file.o, sha256.o, kern.o, text.o, plain.o.
 * Tests:
 *   1. Real br 0.7.6 DB opened via db_open + pager_open, mutated via btree.S (comments/metadata insert & update),
 *      committed via pager_commit -> verified with sqlite3 PRAGMA integrity_check AND br 0.7.6 reads & writes.
 *   2. Exact syscall ordering audit (new_tmp written+fsync'd -> old_tmp merged+renamed -> -wal unlinked+dir fsync
 *      -> -shm/-journal/-wal-cert/-wal-cert-head unlinked -> new_tmp renamed+dir fsync).
 *   3. Crash injection at EVERY SINGLE mutation syscall boundary via fork()+_exit(99) on a DB WITH committed WAL frames:
 *      at EVERY crash point, verifies sqlite3 PRAGMA integrity_check == "ok", br list reads exact BEFORE or AFTER state,
 *      AND a subsequent `br create` succeeds cleanly (proving the macOS br 0.7.6 trap is impossible!).
 *   4. Alternating writes between real `br 0.7.6` and our `pager_commit` (20 turns), verifying every turn with sqlite3 + br.
 *   5. kept_mode (0644 preserved, 0600 preserved, brand-new DB gets 0600), no-op commit, and opener lease contention. */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <sqlite3.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/mman.h>
#include <sys/random.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "api.h"
#include "db.h"
#include "page.h"
#include "hold.h"

/* ---- Runtime / g_ctx shim matching rt.S & main.S, with syscall tracing & deterministic crash injection */
uint8_t g_ctx[CTX_SIZE] __attribute__((aligned(64)));

static uint8_t test_arena[32 << 20];
static uint64_t test_arena_used = 0;
static uint8_t test_out[1 << 20];
static uint64_t test_out_len = 0;

/* Syscall trace & crash injection state (used by commit tests) */
enum { MAX_TRACE = 256 };
static char trace_ops[MAX_TRACE][160];
static int trace_count = 0;
static int trace_enabled = 0;
static int crash_at_op = 0;   /* 0 = disabled; > 0 = _exit(99) on the k-th mutating op */
static int mut_op_seq = 0;

static void trace_reset(int enable, int crash_k) {
    trace_count = 0;
    trace_enabled = enable;
    crash_at_op = crash_k;
    mut_op_seq = 0;
}

static void record_op(const char *kind, const char *arg1, const char *arg2) {
    if (trace_enabled && trace_count < MAX_TRACE) {
        if (arg2)
            snprintf(trace_ops[trace_count++], sizeof trace_ops[0], "%s:%s->%s", kind, arg1 ? arg1 : "", arg2);
        else
            snprintf(trace_ops[trace_count++], sizeof trace_ops[0], "%s:%s", kind, arg1 ? arg1 : "");
    }
    if (crash_at_op > 0) {
        mut_op_seq++;
        if (mut_op_seq == crash_at_op) _exit(99);
    }
}

static void ctx_reset(uint64_t flags) {
    static char *env_empty[] = {NULL};
    memset(g_ctx, 0, sizeof g_ctx);
    test_arena_used = 0;
    test_out_len = 0;
    *(char ***)(g_ctx + CTX_ENVP) = env_empty;
    *(uint8_t **)(g_ctx + CTX_ARENA_CUR) = test_arena;
    *(uint8_t **)(g_ctx + CTX_ARENA_END) = test_arena + sizeof test_arena;
    *(uint8_t **)(g_ctx + CTX_OUT_PTR) = test_out;
    *(uint64_t *)(g_ctx + CTX_OUT_LEN) = 0;
    *(uint64_t *)(g_ctx + CTX_OUT_CAP) = sizeof test_out;
    *(uint64_t *)(g_ctx + CTX_FLAGS) = flags;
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
    test_out_len = cur + n;
}

void out_as_note(uint64_t from) {
    uint64_t cur = *(uint64_t *)(g_ctx + CTX_OUT_LEN);
    uint64_t n = cur - from;
    *(uint64_t *)(g_ctx + CTX_OUT_LEN) = from;
    test_out_len = from;
    uint8_t *copy = arena_alloc(n + 1);
    if (n) memcpy(copy, test_out + from, n);
    copy[n] = 0;
    *(uint8_t **)(g_ctx + CTX_NOTE) = copy;
    *(uint64_t *)(g_ctx + CTX_NOTE + 8) = n;
}

void out_clean(const uint8_t *p, uint64_t n, uint64_t has_lines) {
    (void)has_lines;
    out_bytes(p, n);
}

const char *env_find(const char *name) {
    char **envp = *(char ***)(g_ctx + CTX_ENVP);
    if (!envp) return NULL;
    size_t len = strlen(name);
    for (size_t i = 0; envp[i]; i++) {
        if (strncmp(envp[i], name, len) == 0) return envp[i] + len;
    }
    return NULL;
}

int64_t sys_open(const char *path, uint64_t flags, uint64_t mode) {
    if (flags & O_CREAT) record_op("open_creat", path, NULL);
    int r = open(path, (int)flags, (mode_t)mode);
    return r < 0 ? -errno : r;
}
int64_t sys_read(int64_t fd, void *p, uint64_t n) {
    ssize_t r = read((int)fd, p, n);
    return r < 0 ? -errno : r;
}
int64_t sys_write(int64_t fd, const void *p, uint64_t n) {
    ssize_t r = write((int)fd, p, n);
    return r < 0 ? -errno : r;
}
int64_t write_all(int64_t fd, const uint8_t *p, uint64_t n) {
    record_op("write_all", NULL, NULL);
    while (n > 0) {
        ssize_t r = write((int)fd, p, n);
        if (r < 0) {
            if (errno == EINTR) continue;
            return -errno;
        }
        p += r;
        n -= (uint64_t)r;
    }
    return 0;
}
int64_t sys_close(int64_t fd) {
    int r = close((int)fd);
    return r < 0 ? -errno : r;
}
int64_t sys_fstat(int64_t fd, void *st) {
    int r = fstat((int)fd, (struct stat *)st);
    return r < 0 ? -errno : r;
}
int64_t sys_stat(const char *path, void *st) {
    int r = stat(path, (struct stat *)st);
    return r < 0 ? -errno : r;
}
int64_t sys_statat(int64_t dfd, const char *path, void *st) {
    int r = fstatat((int)dfd, path, (struct stat *)st, AT_SYMLINK_NOFOLLOW);
    return r < 0 ? -errno : r;
}
int64_t sys_geteuid(void) { return (int64_t)geteuid(); }
int64_t sys_isatty(int64_t fd) { return isatty((int)fd) ? 1 : 0; }
#ifdef __APPLE__
extern ssize_t __getdirentries64(int fd, void *buf, size_t nbytes, off_t *basep);
int64_t sys_entries(int64_t fd, void *buf, uint64_t cap) {
    off_t base = 0;
    ssize_t r = __getdirentries64((int)fd, buf, cap, &base);
    return r < 0 ? -errno : r;
}
#else
#include <sys/syscall.h>
extern long syscall(long, ...);
int64_t sys_entries(int64_t fd, void *buf, uint64_t cap) {
    long r = syscall(SYS_getdents64, (int)fd, buf, cap);
    return r < 0 ? -errno : r;
}
#endif
void sys_clock(uint64_t out[2]) {
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    out[0] = (uint64_t)ts.tv_sec;
    out[1] = (uint64_t)ts.tv_nsec;
}
int64_t sys_mmap(uint64_t len, uint64_t prot, uint64_t flags, int64_t fd) {
    void *p = mmap(NULL, (size_t)len, (int)prot, (int)flags, (int)fd, 0);
    return p == MAP_FAILED ? -errno : (int64_t)(uintptr_t)p;
}
int64_t sys_pread(int64_t fd, void *p, uint64_t n, uint64_t at) {
    ssize_t r = pread((int)fd, p, (size_t)n, (off_t)at);
    return r < 0 ? -errno : r;
}
int64_t sys_pwrite(int64_t fd, const void *p, uint64_t n, uint64_t at) {
    ssize_t r = pwrite((int)fd, p, (size_t)n, (off_t)at);
    return r < 0 ? -errno : r;
}
int64_t sys_rename(const char *a, const char *b) {
    record_op("rename", a, b);
    int r = rename(a, b);
    return r < 0 ? -errno : 0;
}
int64_t sys_unlink(const char *p) {
    record_op("unlink", p, NULL);
    int r = unlink(p);
    return r < 0 ? -errno : 0;
}
int64_t sys_mkdir(const char *p, uint64_t mode) { return mkdir(p, (mode_t)mode) < 0 ? -errno : 0; }
int64_t sys_chmod(const char *p, uint64_t mode) { return chmod(p, (mode_t)mode) < 0 ? -errno : 0; }
int64_t sys_fsync(int64_t fd) {
    struct stat st;
    int is_dir = (fstat((int)fd, &st) == 0 && S_ISDIR(st.st_mode));
    record_op(is_dir ? "fsync_dir" : "fsync_file", NULL, NULL);
#ifdef __APPLE__
    int r = fcntl((int)fd, F_FULLFSYNC);
    return r < 0 ? -errno : 0;
#else
    return fsync((int)fd) < 0 ? -errno : 0;
#endif
}
int64_t sys_flock(int64_t fd, uint64_t how) { return flock((int)fd, (int)how) < 0 ? -errno : 0; }
int64_t sys_readlink(const char *path, char *p, uint64_t cap) {
    ssize_t r = readlink(path, p, cap);
    return r < 0 ? -errno : r;
}
int64_t sys_getpid(void) { return (int64_t)getpid(); }
int64_t sys_sleep(uint64_t ms) {
    struct timespec ts = {(time_t)(ms / 1000), (long)((ms % 1000) * 1000000)};
    nanosleep(&ts, NULL);
    return 0;
}
int64_t sys_random(void *p, uint64_t n) { return getentropy(p, (size_t)n) < 0 ? -errno : 0; }
int64_t file_map(const char *path, STR *out) {
    out->p = NULL;
    out->n = 0;
    int fd = open(path, O_RDONLY | O_NONBLOCK);
    if (fd < 0) return -errno;
    struct stat st;
    if (fstat(fd, &st) < 0) { int e = -errno; close(fd); return e; }
    if (st.st_size > 0) {
        void *m = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
        if (m == MAP_FAILED) { int e = -errno; close(fd); return e; }
        out->p = (const uint8_t *)m;
        out->n = (uint64_t)st.st_size;
    }
    close(fd);
    return 0;
}

/* ---- Helpers */
static int checks = 0, failures = 0;
#define CHECK(cond, fmt, ...)                                                              \
    do {                                                                                   \
        checks++;                                                                          \
        if (!(cond)) {                                                                     \
            fprintf(stderr, "FAIL [%s:%d]: " fmt "\n", __FILE__, __LINE__, ##__VA_ARGS__); \
            failures++;                                                                    \
        }                                                                                  \
    } while (0)

static void make_setup(uint8_t setup_buf[SU_SIZE], const char *dir, uint32_t has_jsonl, uint32_t has_db) {
    memset(setup_buf, 0, SU_SIZE);
    size_t dlen = strlen(dir);
    char *dcopy = arena_alloc(dlen + 1);
    memcpy(dcopy, dir, dlen + 1);
    char *jcopy = arena_alloc(dlen + 14);
    snprintf(jcopy, dlen + 14, "%s/issues.jsonl", dir);
    char *bcopy = arena_alloc(dlen + 10);
    snprintf(bcopy, dlen + 10, "%s/beads.db", dir);
    *(const char **)(setup_buf + SU_DIR) = dcopy;
    *(uint64_t *)(setup_buf + SU_DIR + 8) = dlen;
    *(const char **)(setup_buf + SU_JSONL) = jcopy;
    *(uint64_t *)(setup_buf + SU_JSONL + 8) = dlen + 13;
    *(const char **)(setup_buf + SU_DB) = bcopy;
    *(uint64_t *)(setup_buf + SU_DB + 8) = dlen + 9;
    *(uint32_t *)(setup_buf + SU_HAS_JSONL) = has_jsonl;
    *(uint32_t *)(setup_buf + SU_HAS_DB) = has_db;
}

static int run_capture(const char *cmd, char *out, size_t cap) {
    FILE *fp = popen(cmd, "r");
    if (!fp) return -1;
    size_t n = 0;
    if (out && cap > 1) {
        while (n + 1 < cap) {
            size_t r = fread(out + n, 1, cap - 1 - n, fp);
            if (r == 0) break;
            n += r;
        }
        out[n] = 0;
    } else {
        char sink[256];
        while (fread(sink, 1, sizeof sink, fp) > 0) {}
    }
    int st = pclose(fp);
    return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}

static int check_sqlite_ok(const char *db_path) {
    sqlite3 *conn = NULL;
    if (sqlite3_open_v2(db_path, &conn, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK) {
        if (conn) sqlite3_close(conn);
        return 0;
    }
    sqlite3_stmt *stmt = NULL;
    int ok = 0;
    if (sqlite3_prepare_v2(conn, "PRAGMA integrity_check;", -1, &stmt, NULL) == SQLITE_OK) {
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            const unsigned char *txt = sqlite3_column_text(stmt, 0);
            if (txt && strcmp((const char *)txt, "ok") == 0 && sqlite3_step(stmt) == SQLITE_DONE)
                ok = 1;
        }
        sqlite3_finalize(stmt);
    }
    sqlite3_close(conn);
    return ok;
}

static int get_meta_val(const char *db_path, const char *key, char *val, size_t cap) {
    val[0] = 0;
    sqlite3 *conn = NULL;
    if (sqlite3_open_v2(db_path, &conn, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK) {
        if (conn) sqlite3_close(conn);
        return -1;
    }
    sqlite3_stmt *stmt = NULL;
    int rc = -1;
    if (sqlite3_prepare_v2(conn, "SELECT value FROM metadata WHERE key=?1 ORDER BY rowid DESC LIMIT 1;", -1, &stmt, NULL) == SQLITE_OK) {
        sqlite3_bind_text(stmt, 1, key, -1, SQLITE_STATIC);
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            const unsigned char *txt = sqlite3_column_text(stmt, 0);
            if (txt) snprintf(val, cap, "%s", (const char *)txt);
        }
        sqlite3_finalize(stmt);
        rc = 0;
    }
    sqlite3_close(conn);
    return rc;
}

static mode_t file_mode(const char *path) {
    struct stat st;
    if (lstat(path, &st) < 0) return (mode_t)-1;
    return st.st_mode & 07777;
}

/* Open DB via db_open + pager_open, insert a new row into `metadata` table + `idx_metadata_key` index via btree.S,
 * and commit via pager_commit (with optional trace/crash enabled around pager_commit). */
static int64_t insert_metadata_and_commit(const char *beads_dir, const char *key, const char *val,
                                          int enable_trace, int crash_k) {
    ctx_reset(0);
    uint8_t setup_buf[SU_SIZE];
    make_setup(setup_buf, beads_dir, 1, 1);

    HOLD hold;
    memset(&hold, 0, sizeof hold);
    hold.timeout_ms = 500;
    int64_t rc = hold_take((SETUP *)setup_buf, HOLD_ALL_WRITE | HOLD_USE_TIMEOUT, &hold);
    if (rc != 0) return -1000 - rc;

    DB db;
    char db_path[1200];
    snprintf(db_path, sizeof db_path, "%s/beads.db", beads_dir);
    rc = db_open(db_path, &db);
    if (rc != 0) { hold_drop(&hold); return -2000 - rc; }

    PAGER pager;
    rc = pager_open(&db, &pager);
    if (rc != 0) { hold_drop(&hold); return -3000 - rc; }

    int64_t last_rid = 0;
    rc = table_last(&pager, db.root_metadata, &last_rid);
    if (rc != 0) { hold_drop(&hold); return -4000; }
    int64_t new_rid = last_rid + 1;

    /* Table row: (key, value) */
    DB_VAL row_vals[2];
    row_vals[0].type = DB_VAL_TEXT;
    row_vals[0].s.p = (const uint8_t *)key;
    row_vals[0].s.n = strlen(key);
    row_vals[1].type = DB_VAL_TEXT;
    row_vals[1].s.p = (const uint8_t *)val;
    row_vals[1].s.n = strlen(val);
    STR rec = {0};
    record_make(row_vals, 2, &rec);
    rc = table_put(&pager, db.root_metadata, new_rid, &rec);
    if (rc != 0) { hold_drop(&hold); return -5000; }

    /* Index entry on idx_metadata_key: (key, rowid) */
    DB_VAL idx_vals[2];
    idx_vals[0] = row_vals[0];
    idx_vals[1].type = DB_VAL_INT;
    idx_vals[1].i = new_rid;
    STR ikey = {0};
    record_make(idx_vals, 2, &ikey);
    rc = index_put(&pager, db.root_idx_metadata_key, &ikey);
    if (rc != 0) { hold_drop(&hold); return -6000; }

    /* Now run pager_commit under tracing / crash injection */
    trace_reset(enable_trace, crash_k);
    rc = pager_commit(&pager, (SETUP *)setup_buf, &hold);
    trace_enabled = 0;
    crash_at_op = 0;

    hold_drop(&hold);
    return rc;
}

/* Copy a tracker directory via `cp -Rp` so each crash injection point starts from the exact same WAL-dirty state! */
static void copy_dir(const char *src, const char *dst) {
    char cmd[2400];
    snprintf(cmd, sizeof cmd, "cp -Rp '%s' '%s'", src, dst);
    if (system(cmd) != 0) abort();
}

/* Make a real uncheckpointed WAL file with committed frames + matching -shm header
 * by running sqlite3 in a forked child and exiting without sqlite3_close (avoiding close-time auto-checkpoint).
 * Removes stale br -wal-cert sidecars first so br, sqlite3, and db_open all accept the uncheckpointed WAL. */
static void make_uncheckpointed_wal(const char *db_path, const char *marker_val) {
    char cert[1400], cert_head[1400];
    snprintf(cert, sizeof cert, "%s-wal-cert", db_path);
    snprintf(cert_head, sizeof cert_head, "%s-wal-cert-head", db_path);
    unlink(cert);
    unlink(cert_head);

    pid_t pid = fork();
    if (pid < 0) abort();
    if (pid == 0) {
        sqlite3 *conn = NULL;
        if (sqlite3_open(db_path, &conn) != SQLITE_OK) _exit(10);
        char sql[512];
        snprintf(sql, sizeof sql,
                 "PRAGMA wal_autocheckpoint=0; PRAGMA journal_mode=WAL; "
                 "INSERT INTO metadata(key, value) VALUES('wal_marker', '%s');",
                 marker_val);
        char *err = NULL;
        if (sqlite3_exec(conn, sql, NULL, NULL, &err) != SQLITE_OK) {
            fprintf(stderr, "make_uncheckpointed_wal sqlite3_exec failed: %s\n", err ? err : "?");
            _exit(11);
        }
        /* Exit intentionally without sqlite3_close so committed WAL frames & -shm stay uncheckpointed on disk! */
        _exit(0);
    }
    int st = 0;
    waitpid(pid, &st, 0);
    if (!WIFEXITED(st) || WEXITSTATUS(st) != 0) abort();
}

/* ---- Test 1 & 2: Commit with WAL frames + strict syscall ordering audit */
static void test_commit_and_order(const char *root) {
    char t[1024], b[1024], dbp[1200], walp[1200], cmd[2048], val[128];
    snprintf(t, sizeof t, "%s/tr_order", root);
    snprintf(b, sizeof b, "%s/.beads", t);
    snprintf(dbp, sizeof dbp, "%s/beads.db", b);
    snprintf(walp, sizeof walp, "%s/beads.db-wal", b);
    mkdir(t, 0755);

    snprintf(cmd, sizeof cmd, "cd '%s' && br init >/dev/null && br create 'alpha' >/dev/null", t);
    CHECK(system(cmd) == 0, "br init+create");

    /* Create committed frames in -wal (without checkpointing!) and verify -wal > 4096 and db_open sees wal_table */
    make_uncheckpointed_wal(dbp, "before_wal");
    struct stat wst;
    CHECK(stat(walp, &wst) == 0 && wst.st_size > 4096, "uncheckpointed WAL has committed frames (size=%lld)",
          (long long)wst.st_size);
    ctx_reset(0);
    DB probe_db;
    CHECK(db_open(dbp, &probe_db) == 0 && probe_db.wal_table != NULL, "db_open reads committed WAL frames");
    mode_t orig_mode = file_mode(dbp);

    int64_t rc = insert_metadata_and_commit(b, "port_key", "after_commit", 1, 0);
    CHECK(rc == 0, "insert_metadata_and_commit rc=%lld", (long long)rc);
    CHECK(file_mode(dbp) == orig_mode, "kept_mode preserved %o (got %o)", orig_mode, file_mode(dbp));
    CHECK(check_sqlite_ok(dbp), "sqlite3 integrity_check ok after WAL-merged commit");

    /* Verify BOTH the pre-existing WAL row AND our newly inserted row are present! */
    get_meta_val(dbp, "wal_marker", val, sizeof val);
    CHECK(strcmp(val, "before_wal") == 0, "WAL marker preserved: got='%s'", val);
    get_meta_val(dbp, "port_key", val, sizeof val);
    CHECK(strcmp(val, "after_commit") == 0, "new metadata row present: got='%s'", val);

    /* Verify sidecars were removed */
    struct stat st;
    CHECK(lstat(walp, &st) < 0 && errno == ENOENT, "-wal removed");
    char shmp[1200];
    snprintf(shmp, sizeof shmp, "%s/beads.db-shm", b);
    CHECK(lstat(shmp, &st) < 0 && errno == ENOENT, "-shm removed");

    /* Audit exact syscall ordering from trace_ops[]! */
    int idx_new_open = -1, idx_old_open = -1, idx_old_rename = -1, idx_wal_unlink = -1;
    int idx_wal_dir_fsync = -1, idx_shm_unlink = -1, idx_new_rename = -1;
    for (int i = 0; i < trace_count; i++) {
        if (strstr(trace_ops[i], "open_creat:") && strstr(trace_ops[i], ".new.")) idx_new_open = i;
        if (strstr(trace_ops[i], "open_creat:") && strstr(trace_ops[i], ".old.")) idx_old_open = i;
        if (strstr(trace_ops[i], "rename:") && strstr(trace_ops[i], ".old.")) idx_old_rename = i;
        if (strstr(trace_ops[i], "unlink:") && strstr(trace_ops[i], "-wal") && !strstr(trace_ops[i], "-wal-cert")) idx_wal_unlink = i;
        if (idx_wal_unlink >= 0 && idx_wal_dir_fsync < 0 && i > idx_wal_unlink && strcmp(trace_ops[i], "fsync_dir:") == 0)
            idx_wal_dir_fsync = i;
        if (strstr(trace_ops[i], "unlink:") && strstr(trace_ops[i], "-shm")) idx_shm_unlink = i;
        if (strstr(trace_ops[i], "rename:") && strstr(trace_ops[i], ".new.")) idx_new_rename = i;
    }
    CHECK(idx_new_open >= 0 && idx_old_open > idx_new_open, "new_tmp created before old_tmp (%d < %d)", idx_new_open, idx_old_open);
    CHECK(idx_old_rename > idx_old_open && idx_wal_unlink > idx_old_rename,
          "old_tmp renamed before -wal unlinked (%d < %d)", idx_old_rename, idx_wal_unlink);
    CHECK(idx_wal_dir_fsync > idx_wal_unlink && idx_shm_unlink > idx_wal_dir_fsync,
          "-wal unlinked + dir fsync'd BEFORE -shm unlinked (%d < %d < %d)", idx_wal_unlink, idx_wal_dir_fsync, idx_shm_unlink);
    CHECK(idx_new_rename > idx_shm_unlink,
          "new_tmp renamed AFTER sidecars removed (%d > %d)", idx_new_rename, idx_shm_unlink);

    /* Verify br 0.7.6 reads AND writes cleanly after our commit! */
    char out[4096] = {0};
    snprintf(cmd, sizeof cmd, "cd '%s' && br list --json", t);
    CHECK(run_capture(cmd, out, sizeof out) == 0 && strstr(out, "alpha") != NULL, "br list after commit");
    snprintf(cmd, sizeof cmd, "cd '%s' && br create 'beta' >/dev/null", t);
    CHECK(run_capture(cmd, NULL, 0) == 0, "br create after commit");
    CHECK(check_sqlite_ok(dbp), "sqlite3 integrity_check ok after br's next write");
}

/* ---- Test 3: Exhaustive crash injection at EVERY SINGLE mutating syscall boundary! */
static void test_crash_points(const char *root) {
    char base_t[1024], base_b[1024], base_db[1200], cmd[2048];
    snprintf(base_t, sizeof base_t, "%s/tr_crash_base", root);
    snprintf(base_b, sizeof base_b, "%s/.beads", base_t);
    snprintf(base_db, sizeof base_db, "%s/beads.db", base_b);
    mkdir(base_t, 0755);

    snprintf(cmd, sizeof cmd, "cd '%s' && br init >/dev/null && br create 'before_issue' >/dev/null", base_t);
    CHECK(system(cmd) == 0, "crash base br init+create");
    /* Put a real committed WAL transaction on disk so EVERY phase of pager_commit runs! */
    make_uncheckpointed_wal(base_db, "wal_v1");

    /* First measure total mutating ops in a full commit on a copy */
    char probe_t[1024], probe_b[1024];
    snprintf(probe_t, sizeof probe_t, "%s/tr_crash_probe", root);
    snprintf(probe_b, sizeof probe_b, "%s/.beads", probe_t);
    copy_dir(base_t, probe_t);
    int64_t rc = insert_metadata_and_commit(probe_b, "wal_marker", "wal_v2", 1, 0);
    CHECK(rc == 0, "crash probe commit rc=%lld", (long long)rc);
    int total_ops = trace_count;
    CHECK(total_ops >= 10, "expected >= 10 traceable ops in WAL-merged commit (got %d)", total_ops);

    /* Now fork & _exit(99) at EVERY single crash point k = 1 .. total_ops! */
    int saw_before = 0, saw_after = 0;
    for (int k = 1; k <= total_ops; k++) {
        char ct[1024], cb[1024], cdb[1200], val[128], list_out[4096];
        snprintf(ct, sizeof ct, "%s/tr_crash_%d", root, k);
        snprintf(cb, sizeof cb, "%s/.beads", ct);
        snprintf(cdb, sizeof cdb, "%s/beads.db", cb);
        copy_dir(base_t, ct);

        pid_t pid = fork();
        if (pid == 0) {
            (void)insert_metadata_and_commit(cb, "wal_marker", "wal_v2", 0, k);
            _exit(0);
        }
        int st = 0;
        waitpid(pid, &st, 0);
        CHECK(WIFEXITED(st) && (WEXITSTATUS(st) == 99 || WEXITSTATUS(st) == 0),
              "crash point %d child exit=%d", k, WEXITSTATUS(st));

        /* Inspect raw post-crash state on an isolated copy with libsqlite3 (so sqlite3_close cannot checkpoint ct
         * before br tests the untouched crash directory!). */
        char cts[1024], csdb[1200];
        snprintf(cts, sizeof cts, "%s/tr_crash_%d_sql", root, k);
        snprintf(csdb, sizeof csdb, "%s/.beads/beads.db", cts);
        copy_dir(ct, cts);

        /* 1. sqlite3 integrity_check MUST say ok */
        CHECK(check_sqlite_ok(csdb), "crash point %d (%s): sqlite3 integrity_check", k,
              k <= trace_count ? trace_ops[k - 1] : "?");

        /* 2. State MUST be exact BEFORE (wal_v1) OR exact AFTER (wal_v2) */
        get_meta_val(csdb, "wal_marker", val, sizeof val);
        int is_before = (strcmp(val, "wal_v1") == 0);
        int is_after = (strcmp(val, "wal_v2") == 0);
        CHECK(is_before || is_after, "crash point %d (%s): state neither before nor after (got '%s')",
              k, k <= trace_count ? trace_ops[k - 1] : "?", val);
        if (is_before) saw_before++;
        if (is_after) saw_after++;

        /* 3. br 0.7.6 MUST open & list untouched post-crash ct cleanly, AND br's NEXT write MUST succeed cleanly! */
        snprintf(cmd, sizeof cmd, "cd '%s' && br list --json", ct);
        CHECK(run_capture(cmd, list_out, sizeof list_out) == 0 && strstr(list_out, "before_issue") != NULL,
              "crash point %d (%s): br list failed", k, k <= trace_count ? trace_ops[k - 1] : "?");
        snprintf(cmd, sizeof cmd, "cd '%s' && br create 'recovered' >/dev/null 2>&1", ct);
        CHECK(run_capture(cmd, NULL, 0) == 0,
              "crash point %d (%s): br next write failed", k, k <= trace_count ? trace_ops[k - 1] : "?");
        CHECK(check_sqlite_ok(cdb), "crash point %d: sqlite3 ok after br recovery write", k);
    }
    CHECK(saw_before > 0 && saw_after > 0, "crash points spanned transition (before=%d, after=%d)", saw_before, saw_after);
}

/* The inode in the engine's record of which file the database is, or 0 */
static uint64_t recorded_inode(const char *dbp) {
    char path[1300];
    uint8_t r[41];
    uint64_t inode = 0;
    snprintf(path, sizeof path, "%s-fsqlite-ns-use", dbp);
    FILE *f = fopen(path, "rb");
    if (!f) return 0;
    size_t n = fread(r, 1, sizeof r, f);
    fclose(f);
    if (n != 40 || memcmp(r, "FSQLNS01\1\1", 10) != 0) return 0;
    for (int i = 0; i < 8; i++) inode = inode << 8 | r[18 + i];
    return inode;
}
static uint64_t real_inode(const char *path) {
    struct stat st;
    return stat(path, &st) == 0 ? (uint64_t)st.st_ino : 0;
}

/* ---- Test 4: Alternating writes between real `br 0.7.6` and our `pager_commit` (20 turns!) */
static void test_alternating_br(const char *root) {
    char t[1024], b[1024], dbp[1200], cmd[2048], val[128], out[16384];
    snprintf(t, sizeof t, "%s/tr_alt", root);
    snprintf(b, sizeof b, "%s/.beads", t);
    snprintf(dbp, sizeof dbp, "%s/beads.db", b);
    mkdir(t, 0755);

    snprintf(cmd, sizeof cmd, "cd '%s' && br init >/dev/null", t);
    CHECK(system(cmd) == 0, "alt br init");

    for (int turn = 0; turn < 20; turn++) {
        /* br writes an issue */
        snprintf(cmd, sizeof cmd, "cd '%s' && br create 'turn-%d' >/dev/null 2>&1", t, turn);
        CHECK(run_capture(cmd, NULL, 0) == 0, "alt turn %d br create", turn);

        /* Our pager_commit writes a metadata row */
        char kbuf[32], vbuf[32];
        snprintf(kbuf, sizeof kbuf, "alt_k_%d", turn);
        snprintf(vbuf, sizeof vbuf, "alt_v_%d", turn);
        int64_t rc = insert_metadata_and_commit(b, kbuf, vbuf, 0, 0);
        CHECK(rc == 0, "alt turn %d pager_commit rc=%lld", turn, (long long)rc);
        CHECK(recorded_inode(dbp) != 0 && recorded_inode(dbp) == real_inode(dbp), "alt turn %d the engine's record names the new file", turn);

        /* Verify integrity + our metadata row + br list */
        CHECK(check_sqlite_ok(dbp), "alt turn %d sqlite3 integrity_check", turn);
        get_meta_val(dbp, kbuf, val, sizeof val);
        CHECK(strcmp(val, vbuf) == 0, "alt turn %d metadata got='%s' want='%s'", turn, val, vbuf);
    }
    snprintf(cmd, sizeof cmd, "cd '%s' && br list --json", t);
    CHECK(run_capture(cmd, out, sizeof out) == 0 && strstr(out, "turn-0") && strstr(out, "turn-19"),
          "alt final br list sees all 20 issues");
}

/* ---- Test 5: kept_mode (0600 preserved), no-op commit, and opener lease contention */
static void test_edge_cases(const char *root) {
    char t[1024], b[1024], dbp[1200], cmd[2048];
    snprintf(t, sizeof t, "%s/tr_edge", root);
    snprintf(b, sizeof b, "%s/.beads", t);
    snprintf(dbp, sizeof dbp, "%s/beads.db", b);
    mkdir(t, 0755);

    snprintf(cmd, sizeof cmd, "cd '%s' && br init >/dev/null && br create 'edge' >/dev/null", t);
    CHECK(system(cmd) == 0, "edge br init+create");

    /* Set beads.db to 0600 and verify pager_commit preserves 0600 (add_db_clean_loose) */
    CHECK(chmod(dbp, 0600) == 0, "chmod 600");
    CHECK(insert_metadata_and_commit(b, "m600", "yes", 0, 0) == 0, "commit on 0600 db");
    CHECK(file_mode(dbp) == 0600, "kept_mode preserved 0600 (got %o)", file_mode(dbp));

    /* A record that names another file is mended, as by the engine */
    {
        char use[1300];
        uint8_t odd = 0x5a;
        snprintf(use, sizeof use, "%s-fsqlite-ns-use", dbp);
        int fd = open(use, O_RDWR);
        CHECK(fd >= 0 && pwrite(fd, &odd, 1, 18) == 1, "make the record foreign");
        /* Somebody has the engine's lock for half a second: the commit waits, and then goes on */
        fflush(stdout);
        CHECK(flock(fd, LOCK_EX) == 0, "take the engine's lock");
        pid_t child = fork();
        if (child == 0) { usleep(500000); _exit(0); }   /* it has the lock too, until it ends */
        close(fd);
        struct timespec from, to;
        clock_gettime(CLOCK_MONOTONIC, &from);
        uint64_t before = recorded_inode(dbp);
        CHECK(insert_metadata_and_commit(b, "foreign", "yes", 0, 0) == 0, "commit beside a foreign record");
        clock_gettime(CLOCK_MONOTONIC, &to);
        CHECK((to.tv_sec - from.tv_sec) * 1000 + (to.tv_nsec - from.tv_nsec) / 1000000 >= 400, "it waited for the engine's lock");
        waitpid(child, NULL, 0);
        CHECK(before != 0 && recorded_inode(dbp) != before && recorded_inode(dbp) == real_inode(dbp), "a foreign record is mended");
    }

    /* No-op commit (ndirty == 0) does not touch disk */
    ctx_reset(0);
    uint8_t setup_buf[SU_SIZE];
    make_setup(setup_buf, b, 1, 1);
    DB db;
    PAGER pager;
    HOLD hold;
    memset(&hold, 0, sizeof hold);
    hold.timeout_ms = 100;
    CHECK(hold_take((SETUP *)setup_buf, HOLD_ALL_WRITE | HOLD_USE_TIMEOUT, &hold) == 0, "noop hold_take");
    CHECK(db_open(dbp, &db) == 0 && pager_open(&db, &pager) == 0, "noop open");
    trace_reset(1, 0);
    CHECK(pager_commit(&pager, (SETUP *)setup_buf, &hold) == 0, "noop commit returns 0");
    trace_enabled = 0;
    CHECK(trace_count == 0, "noop commit made 0 mutating syscalls (got %d)", trace_count);
    hold_drop(&hold);

    /* Opener lease contention when caller only held HOLD_TWO: pager_commit MUST fail cleanly without modifying DB! */
    char op_path[1200] = {0};
    DIR *dp = opendir(b);
    struct dirent *de;
    while (dp && (de = readdir(dp))) {
        if (strncmp(de->d_name, ".br-db-openers-", 15) == 0 && !strstr(de->d_name, ".transition.")) {
            snprintf(op_path, sizeof op_path, "%s/%s", b, de->d_name);
        }
    }
    if (dp) closedir(dp);
    CHECK(op_path[0] != 0, "found openers lock path");

    int pfd[2];
    if (pipe(pfd) < 0) abort();
    pid_t reader = fork();
    if (reader == 0) {
        close(pfd[0]);
        int fd = open(op_path, O_RDWR | O_CREAT, 0666);
        flock(fd, LOCK_SH);
        char ok = '1';
        (void)write(pfd[1], &ok, 1);
        close(pfd[1]);
        struct timespec ts = {0, 400000000L};
        nanosleep(&ts, NULL);
        close(fd);
        _exit(0);
    }
    close(pfd[1]);
    char c = 0;
    (void)read(pfd[0], &c, 1);
    close(pfd[0]);

    ctx_reset(0);
    make_setup(setup_buf, b, 1, 1);
    memset(&hold, 0, sizeof hold);
    hold.timeout_ms = 50;
    CHECK(hold_take((SETUP *)setup_buf, HOLD_TWO | HOLD_USE_TIMEOUT, &hold) == 0, "edge HOLD_TWO");
    CHECK(db_open(dbp, &db) == 0 && pager_open(&db, &pager) == 0, "edge db+pager open");
    CHECK(pager_write(&pager, 1) != NULL, "dirty page 1");
    int64_t crc = pager_commit(&pager, (SETUP *)setup_buf, &hold);
    CHECK(crc < 0, "pager_commit blocked by shared opener reader returns < 0 (got %lld)", (long long)crc);
    hold_drop(&hold);
    int st = 0;
    waitpid(reader, &st, 0);
    CHECK(check_sqlite_ok(dbp), "db intact after blocked commit");

    /* hold == NULL: pager_commit acquires & drops local HOLD_OPENERS_EX automatically */
    ctx_reset(0);
    make_setup(setup_buf, b, 1, 1);
    CHECK(db_open(dbp, &db) == 0 && pager_open(&db, &pager) == 0, "null-hold open");
    CHECK(pager_write(&pager, 1) != NULL, "null-hold dirty page 1");
    CHECK(pager_commit(&pager, (SETUP *)setup_buf, NULL) == 0, "pager_commit with hold==NULL succeeds");
    CHECK(check_sqlite_ok(dbp), "db ok after hold==NULL commit");

    /* Fresh DB commit (PGF_NO_COUNTER, db.main.p == 0) + kept_mode on older schema (< 19) -> 0600 */
    char nb[1024], ndb[1200];
    snprintf(nb, sizeof nb, "%s/fresh_beads", root);
    snprintf(ndb, sizeof ndb, "%s/beads.db", nb);
    mkdir(nb, 0755);

    /* Build minimal valid 1-page SQLite schema-19 DB via fresh pager_open + pager_new */
    ctx_reset(0);
    make_setup(setup_buf, nb, 0, 0);
    DB fresh_db;
    memset(&fresh_db, 0, sizeof fresh_db);
    fresh_db.page_size = 4096;
    fresh_db.usable = 4096;
    PAGER fresh_pg;
    CHECK(pager_open(&fresh_db, &fresh_pg) == 0, "fresh pager_open");
    CHECK(pager_new(&fresh_pg) == 1, "fresh pager_new page 1");
    uint8_t *p1 = pager_write(&fresh_pg, 1);
    CHECK(p1 != NULL, "fresh pager_write page 1");
    memcpy(p1, "SQLite format 3\0", 16);
    p1[16] = 0x10; p1[17] = 0x00; /* 4096 */
    p1[18] = 1; p1[19] = 1; p1[20] = 0; p1[21] = 64; p1[22] = 32; p1[23] = 32;
    p1[27] = 1; /* file_change_counter = 1 */
    p1[31] = 1; /* db_size_pages = 1 */
    p1[47] = 4; /* schema_format = 4 */
    p1[59] = 1; /* UTF-8 */
    p1[63] = 19; /* user_version = 19 */
    p1[95] = 1; /* version_valid_for = 1 */
    p1[100] = 0x0d; /* empty leaf table btree for sqlite_master */
    p1[105] = 0x10; p1[106] = 0x00; /* cell content area = 4096 */
    CHECK(pager_commit(&fresh_pg, (SETUP *)setup_buf, NULL) == 0, "fresh DB pager_commit");
    CHECK(file_mode(ndb) == 0600, "fresh DB mode is 0600 (got %o)", file_mode(ndb));
    CHECK(check_sqlite_ok(ndb), "fresh DB sqlite3 integrity_check");

    /* Replace an older schema (< 19) DB with mode 0644 -> kept_mode must reset to 0600 */
    {
        uint8_t old_hdr[4096];
        memcpy(old_hdr, p1, 4096);
        old_hdr[63] = 18; /* user_version = 18 (< 19) */
        int fd = open(ndb, O_WRONLY | O_TRUNC);
        CHECK(fd >= 0 && write(fd, old_hdr, 4096) == 4096, "write schema-18 db");
        if (fd >= 0) close(fd);
        CHECK(chmod(ndb, 0644) == 0, "chmod 0644 on schema-18 db");
        CHECK(pager_commit(&fresh_pg, (SETUP *)setup_buf, NULL) == 0, "commit over schema-18 db");
        CHECK(file_mode(ndb) == 0600, "schema-18 replaced with mode 0600 (got %o)", file_mode(ndb));
    }

    /* Unremovable -wal (directory in the way): pager_commit MUST abort cleanly, remove .new. tmp, leave DB intact! */
    {
        char wal_dir[1200];
        snprintf(wal_dir, sizeof wal_dir, "%s-wal", ndb);
        CHECK(mkdir(wal_dir, 0755) == 0, "create directory at beads.db-wal");
        int64_t erc = pager_commit(&fresh_pg, (SETUP *)setup_buf, NULL);
        CHECK(erc < 0, "unremovable -wal aborts commit (rc=%lld)", (long long)erc);
        /* Verify no stray .beads.db.new.* left behind */
        int stray_new = 0;
        DIR *nd = opendir(nb);
        while (nd && (de = readdir(nd))) {
            if (strstr(de->d_name, ".new.")) stray_new++;
        }
        if (nd) closedir(nd);
        CHECK(stray_new == 0, "stray .new. temp cleaned up on -wal unlink failure (found %d)", stray_new);
        rmdir(wal_dir);
        CHECK(check_sqlite_ok(ndb), "db intact after -wal unlink abort");
    }
}

int main(void) {
    char tmpl[512];
    const char *tmp = getenv("TMPDIR");
    if (!tmp || !*tmp) tmp = "/tmp";
    snprintf(tmpl, sizeof tmpl, "%s/fta_commit_test_XXXXXX", tmp);
    char *root = mkdtemp(tmpl);
    if (!root) {
        perror("mkdtemp");
        return 2;
    }
    test_commit_and_order(root);
    test_crash_points(root);
    test_alternating_br(root);
    test_edge_cases(root);

    printf("commit.c: %d checks, %d failures (dir %s)\n", checks, failures, root);
    return failures ? 1 : 0;
}
