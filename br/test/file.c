/* file.c: thorough tests for file.S (hold_take, hold_drop, file_put, file_put_mode, history_keep, last_touched, file_canon_dir),
 * comparing files, names, modes, and cross-process flock behavior against the installed `br` 0.7.6 in a fresh $TMPDIR tracker.
 *
 * Build & run on mac-arm64 (from repo root):
 *   bash br/build.sh mac-arm64
 *   clang -O2 -Ibr/include br/test/file.c br/out/mac-arm64/obj/{file,rt,sha256,shablock,kern,text,plain,cmd_show,main}.o ...
 * (Actually we define tiny C test-harness stubs for g_ctx/out/arena or link directly with the assembled objects — we link
 *  directly with the real rt.o (excluding main?), wait: rt.o defines `main`! So we provide a tiny C runtime shim for the
 *  C test binary so C's `main()` runs, calling real POSIX syscalls with exact rt.S semantics, AND we also link the real
 *  assembled file.o, sha256.o, shablock.o, kern.o, text.o, plain.o!) */
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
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
#include <dirent.h>

struct DB_VAL { uint64_t _d[3]; };
#include "api.h"
#include "hold.h"

/* ---- Runtime / g_ctx shim matching rt.S & main.S so C's main() can drive file.o directly */
uint8_t g_ctx[CTX_SIZE] __attribute__((aligned(64)));

static uint8_t test_arena[16 << 20];
static uint64_t test_arena_used = 0;
static uint8_t test_out[1 << 20];
static uint64_t test_out_len = 0;
uint8_t g_notice[16];
void read_release(SETUP *setup) { (void)setup; }
#ifdef __APPLE__
int64_t sys_realpath(const char *path, char *out) {
    return realpath(path, out) ? 0 : -errno;
}
#endif

static void ctx_reset(int argc, char **argv, char **envp, uint64_t flags) {
    memset(g_ctx, 0, sizeof g_ctx);
    test_arena_used = 0;
    test_out_len = 0;
    *(int64_t *)(g_ctx + CTX_ARGC) = argc;
    *(char ***)(g_ctx + CTX_ARGV) = argv;
    *(char ***)(g_ctx + CTX_ENVP) = envp;
    *(uint8_t **)(g_ctx + CTX_ARENA_CUR) = test_arena;
    *(uint8_t **)(g_ctx + CTX_ARENA_END) = test_arena + sizeof test_arena;
    *(uint8_t **)(g_ctx + CTX_OUT_PTR) = test_out;
    *(uint64_t *)(g_ctx + CTX_OUT_LEN) = 0;
    *(uint64_t *)(g_ctx + CTX_OUT_CAP) = sizeof test_out;
    *(uint64_t *)(g_ctx + CTX_FLAGS) = flags;
}

/* write.S's, which this test does without */
static const char *the_actor = "unknown";
int64_t write_actor(SETUP *setup, const LINE *line, STR *out) {
    (void)setup, (void)line;
    out->p = (const uint8_t *)the_actor;
    out->n = strlen(the_actor);
    return 0;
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
    const uint8_t *b = p;
    while (n > 0) {
        ssize_t r = write((int)fd, b, n);
        if (r < 0) {
            if (errno == EINTR) continue;
            return -errno;
        }
        b += r;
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
    if (clock_gettime(CLOCK_REALTIME, &ts) < 0) {
        out[0] = 0;
        out[1] = 0;
        return;
    }
    out[0] = (uint64_t)ts.tv_sec;
    out[1] = (uint64_t)ts.tv_nsec;
}
int64_t sys_rename(const char *a, const char *b) { return rename(a, b) < 0 ? -errno : 0; }
int64_t sys_unlink(const char *p) { return unlink(p) < 0 ? -errno : 0; }
int64_t sys_mkdir(const char *p, uint64_t mode) { return mkdir(p, (mode_t)mode) < 0 ? -errno : 0; }
int64_t sys_chmod(const char *p, uint64_t mode) { return chmod(p, (mode_t)mode) < 0 ? -errno : 0; }
int64_t sys_fsync(int64_t fd) {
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
int64_t sys_random(void *p, uint64_t n) {
    return getentropy(p, (size_t)n) < 0 ? -errno : 0;
}
int64_t file_map(const char *path, STR *out) {
    out->p = NULL;
    out->n = 0;
    int fd = open(path, O_RDONLY | O_NONBLOCK);
    if (fd < 0) return -errno;
    struct stat st;
    if (fstat(fd, &st) < 0) {
        int e = -errno;
        close(fd);
        return e;
    }
    if (st.st_size > 0) {
        void *m = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
        if (m == MAP_FAILED) {
            int e = -errno;
            close(fd);
            return e;
        }
        out->p = (const uint8_t *)m;
        out->n = (uint64_t)st.st_size;
    }
    close(fd);
    return 0;
}

/* Shims for setup/line/db modules not linked in this standalone file.o unit test */
int64_t line_cmd_id(void) { return -1; }
const char *line_global(uint32_t slot) { (void)slot; return NULL; }
int64_t setup_cmd_opens_storage(int64_t cmd_id) { (void)cmd_id; return 1; }
int64_t setup_cmd_is_write(int64_t cmd_id) { (void)cmd_id; return 0; }
int64_t setup_db_place(void) { return 0; }
int64_t setup_no_auto_import(void) { return 0; }
int64_t yaml_is_usable_prefix(const uint8_t *p, uint64_t n) { (void)p; (void)n; return 1; }
int64_t db_open(const char *path, DB *out) { (void)path; (void)out; return -1; }
int64_t root_check(const DB *db, uint32_t root, uint32_t is_index) { (void)db; (void)root; (void)is_index; return -1; }
int64_t tree_walk(const DB *db, uint32_t root, int64_t (*cb)(const void *, void *), void *ctx) {
    (void)db; (void)root; (void)cb; (void)ctx; return -1;
}
int64_t record_decode(const void *row, DB_VAL *vals, uint64_t max_cols, uint64_t *out_ncols) {
    (void)row; (void)vals; (void)max_cols; (void)out_ncols; return -1;
}
int64_t store_ready(DB *db, SETUP *setup) { (void)db; (void)setup; return -1; }

/* ---- Test assertions & helpers */
static int failures = 0;
static int checks = 0;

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

static int write_str(const char *path, const char *s, mode_t mode) {
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, mode);
    if (fd < 0) return -1;
    ssize_t w = write(fd, s, strlen(s));
    close(fd);
    return w == (ssize_t)strlen(s) ? 0 : -1;
}

static char *read_str(const char *path, size_t *len_out) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) return NULL;
    struct stat st;
    fstat(fd, &st);
    char *buf = malloc((size_t)st.st_size + 1);
    ssize_t n = st.st_size ? read(fd, buf, (size_t)st.st_size) : 0;
    close(fd);
    if (n < 0) {
        free(buf);
        return NULL;
    }
    buf[n] = 0;
    if (len_out) *len_out = (size_t)n;
    return buf;
}

static mode_t file_mode(const char *path) {
    struct stat st;
    if (lstat(path, &st) < 0) return (mode_t)-1;
    return st.st_mode & 07777;
}

static int file_exists(const char *path) {
    struct stat st;
    return lstat(path, &st) == 0;
}

static int count_dir_suffix(const char *dir, const char *suffix) {
    DIR *d = opendir(dir);
    if (!d) return -1;
    int n = 0;
    size_t slen = strlen(suffix);
    struct dirent *e;
    while ((e = readdir(d)) != NULL) {
        size_t len = strlen(e->d_name);
        if (len >= slen && strcmp(e->d_name + len - slen, suffix) == 0) n++;
    }
    closedir(d);
    return n;
}

/* Spawn child holding flock(how) on `path` for `hold_ms`, syncing via a pipe so parent knows lock is held. */
static pid_t spawn_lock_holder(const char *path, int how, int hold_ms) {
    int pfd[2];
    if (pipe(pfd) < 0) abort();
    pid_t pid = fork();
    if (pid == 0) {
        close(pfd[0]);
        int fd = open(path, O_RDWR | O_CREAT, 0666);
        if (fd < 0) _exit(91);
        if (flock(fd, how) < 0) _exit(92);
        char ok = '1';
        (void)write(pfd[1], &ok, 1);
        close(pfd[1]);
        struct timespec ts = {hold_ms / 1000, (hold_ms % 1000) * 1000000L};
        nanosleep(&ts, NULL);
        close(fd);
        _exit(0);
    }
    close(pfd[1]);
    char buf = 0;
    ssize_t r = read(pfd[0], &buf, 1);
    close(pfd[0]);
    if (r != 1 || buf != '1') {
        fprintf(stderr, "spawn_lock_holder failed for %s\n", path);
        abort();
    }
    return pid;
}

static void reap(pid_t pid) {
    int st = 0;
    waitpid(pid, &st, 0);
}

/* ---- 1. Canonicalization tests */
static void test_canon_dir(const char *root) {
    char real_dir[1024], link_dir[1024], sub_dir[1024], expected[PATH_MAX];
    snprintf(real_dir, sizeof real_dir, "%s/canon_real", root);
    snprintf(link_dir, sizeof link_dir, "%s/canon_link", root);
    snprintf(sub_dir, sizeof sub_dir, "%s/canon_real/sub", root);
    mkdir(real_dir, 0755);
    mkdir(sub_dir, 0755);
    symlink(real_dir, link_dir);
    CHECK(realpath(real_dir, expected) != NULL, "realpath");

    /* Through symlink with normal env */
    char *env_empty[] = {NULL};
    char pwd_env[1040];
    snprintf(pwd_env, sizeof pwd_env, "PWD=%s", link_dir);
    char *env_link_pwd[] = {pwd_env, NULL};
    char *env_stale_pwd[] = {"PWD=/tmp", NULL};

    ctx_reset(0, NULL, env_link_pwd, 0);
    STR out = {0};
    CHECK(file_canon_dir(link_dir, &out) == 0, "canon symlink abs");
    CHECK(out.n == strlen(expected) && memcmp(out.p, expected, out.n) == 0,
          "canon symlink abs got=%.*s want=%s", (int)out.n, out.p, expected);

    /* Relative path with chdir and NO PWD (forces .. walk!) */
    char orig_cwd[PATH_MAX];
    CHECK(getcwd(orig_cwd, sizeof orig_cwd) != NULL, "getcwd");
    CHECK(chdir(sub_dir) == 0, "chdir sub");
    ctx_reset(0, NULL, env_empty, 0);
    CHECK(file_canon_dir("..", &out) == 0, "canon rel no PWD");
    CHECK(out.n == strlen(expected) && memcmp(out.p, expected, out.n) == 0,
          "canon rel no PWD got=%.*s want=%s", (int)out.n, out.p, expected);

    /* Relative path with STALE PWD=/tmp (must verify dev/ino and fall back to walk!) */
    ctx_reset(0, NULL, env_stale_pwd, 0);
    CHECK(file_canon_dir("..", &out) == 0, "canon rel stale PWD");
    CHECK(out.n == strlen(expected) && memcmp(out.p, expected, out.n) == 0,
          "canon rel stale PWD got=%.*s want=%s", (int)out.n, out.p, expected);

    /* Symlinked PWD matching real dir */
    CHECK(chdir(link_dir) == 0, "chdir link");
    ctx_reset(0, NULL, env_link_pwd, 0);
    CHECK(file_canon_dir(".", &out) == 0, "canon dot via symlink PWD");
    CHECK(out.n == strlen(expected) && memcmp(out.p, expected, out.n) == 0,
          "canon dot via symlink PWD got=%.*s want=%s", (int)out.n, out.p, expected);

    CHECK(chdir(orig_cwd) == 0, "chdir back");
}

/* ---- 2. file_put & file_put_mode tests */
static void test_file_put(const char *root) {
    char dir[1024], p[1024];
    snprintf(dir, sizeof dir, "%s/fput", root);
    mkdir(dir, 0755);
    snprintf(p, sizeof p, "%s/issues.jsonl", dir);

    char *env_empty[] = {NULL};
    ctx_reset(0, NULL, env_empty, 0);

    const char *v1 = "{\"id\":\"a-1\",\"title\":\"one\"}\n";
    CHECK(file_put(p, (const uint8_t *)v1, strlen(v1)) == 0, "file_put new");
    CHECK(file_mode(p) == 0600, "file_put mode 0600, got %o", file_mode(p));
    size_t n = 0;
    char *got = read_str(p, &n);
    CHECK(got && n == strlen(v1) && strcmp(got, v1) == 0, "file_put v1 content");
    free(got);

    /* Make read-only (0444) and replace via file_put (S13.6: replaces even if mode forbids writing) */
    CHECK(chmod(p, 0444) == 0, "chmod 444");
    const char *v2 = "{\"id\":\"a-1\",\"title\":\"two\"}\n";
    CHECK(file_put(p, (const uint8_t *)v2, strlen(v2)) == 0, "file_put replace 444");
    CHECK(file_mode(p) == 0600, "file_put replaced mode 0600, got %o", file_mode(p));
    got = read_str(p, &n);
    CHECK(got && n == strlen(v2) && strcmp(got, v2) == 0, "file_put v2 content");
    free(got);
    CHECK(count_dir_suffix(dir, ".tmp.") == 0, "no leftover tmp files");

    /* Empty file */
    CHECK(file_put(p, (const uint8_t *)"", 0) == 0, "file_put empty");
    got = read_str(p, &n);
    CHECK(got && n == 0, "file_put empty size 0");
    free(got);

    /* file_put_mode with mode=0 uses umask (0666 & ~022 = 0644) */
    mode_t old_um = umask(0022);
    char p2[1024];
    snprintf(p2, sizeof p2, "%s/beads.db", dir);
    CHECK(file_put_mode(p2, (const uint8_t *)"abc", 3, 0) == 0, "file_put_mode umask");
    CHECK(file_mode(p2) == 0644, "file_put_mode umask expected 644 got %o", file_mode(p2));
    umask(old_um);

    /* Failure on directory target leaves no leftover tmp files */
    char dtarget[1024];
    snprintf(dtarget, sizeof dtarget, "%s/adir", dir);
    mkdir(dtarget, 0755);
    CHECK(file_put(dtarget, (const uint8_t *)"x", 1) < 0, "file_put over dir must fail");
    DIR *dp = opendir(dir);
    int tmps = 0;
    struct dirent *de;
    while (dp && (de = readdir(dp))) {
        if (strstr(de->d_name, ".tmp.")) tmps++;
    }
    if (dp) closedir(dp);
    CHECK(tmps == 0, "no leftover tmp file after failed rename (found %d)", tmps);
}

/* ---- 3. Locks, hashes, modes, contention, and br 0.7.6 interoperability */
static void test_locks_and_br(const char *root) {
    mode_t old_um = umask(0022);
    char t1[1024], b1[1024], cmd[2048];
    snprintf(t1, sizeof t1, "%s/tr_br", root);
    snprintf(b1, sizeof b1, "%s/.beads", t1);
    mkdir(t1, 0755);

    /* Run real br init + br create to capture br's exact lock filenames and modes */
    snprintf(cmd, sizeof cmd, "cd '%s' && br init >/dev/null && br create 'seed' >/dev/null", t1);
    CHECK(system(cmd) == 0, "br init + create in %s", t1);

    /* Find br's exact lock filenames */
    char br_db_lock[256] = {0}, br_jl_lock[256] = {0}, br_op_lock[256] = {0}, br_tr_lock[256] = {0};
    DIR *dp = opendir(b1);
    CHECK(dp != NULL, "opendir .beads");
    struct dirent *de;
    while (dp && (de = readdir(dp))) {
        if (strncmp(de->d_name, ".br-db-write-", 13) == 0) strncpy(br_db_lock, de->d_name, sizeof br_db_lock - 1);
        else if (strncmp(de->d_name, ".br-jsonl-write-", 16) == 0) strncpy(br_jl_lock, de->d_name, sizeof br_jl_lock - 1);
        else if (strncmp(de->d_name, ".br-db-openers-", 15) == 0 && strstr(de->d_name, ".transition.lock"))
            strncpy(br_tr_lock, de->d_name, sizeof br_tr_lock - 1);
        else if (strncmp(de->d_name, ".br-db-openers-", 15) == 0)
            strncpy(br_op_lock, de->d_name, sizeof br_op_lock - 1);
    }
    if (dp) closedir(dp);
    CHECK(br_db_lock[0] && br_jl_lock[0] && br_op_lock[0] && br_tr_lock[0],
          "found all br locks: db=%s jl=%s op=%s tr=%s", br_db_lock, br_jl_lock, br_op_lock, br_tr_lock);

    /* Remove lock files (only in our temp test folder!) and let our hold_take recreate them, then compare names & modes! */
    char lp[1200];
    snprintf(lp, sizeof lp, "%s/.write.lock", b1); unlink(lp);
    snprintf(lp, sizeof lp, "%s/.sync.lock", b1); unlink(lp);
    snprintf(lp, sizeof lp, "%s/%s", b1, br_db_lock); unlink(lp);
    snprintf(lp, sizeof lp, "%s/%s", b1, br_jl_lock); unlink(lp);
    snprintf(lp, sizeof lp, "%s/%s", b1, br_op_lock); unlink(lp);
    snprintf(lp, sizeof lp, "%s/%s", b1, br_tr_lock); unlink(lp);

    char *env_empty[] = {NULL};
    ctx_reset(0, NULL, env_empty, 0);
    uint8_t setup_buf[SU_SIZE];
    make_setup(setup_buf, b1, 1, 1);

    HOLD hold;
    memset(&hold, 0, sizeof hold);
    hold.timeout_ms = 200;
    int64_t rc = hold_take((SETUP *)setup_buf, HOLD_ALL_WRITE | HOLD_SYNC | HOLD_USE_TIMEOUT, &hold);
    CHECK(rc == 0, "hold_take fresh locks rc=%lld", (long long)rc);

    /* Verify exact filenames and modes match br 0.7.6 */
    snprintf(lp, sizeof lp, "%s/.write.lock", b1);
    CHECK(file_exists(lp) && file_mode(lp) == 0644, ".write.lock exists mode 644 (got %o)", file_mode(lp));
    snprintf(lp, sizeof lp, "%s/.sync.lock", b1);
    CHECK(file_exists(lp) && file_mode(lp) == 0644, ".sync.lock exists mode 644");
    snprintf(lp, sizeof lp, "%s/%s", b1, br_db_lock);
    CHECK(file_exists(lp) && file_mode(lp) == 0644, "db lock exact name match: %s", br_db_lock);
    snprintf(lp, sizeof lp, "%s/%s", b1, br_jl_lock);
    CHECK(file_exists(lp) && file_mode(lp) == 0644, "jsonl lock exact name match: %s", br_jl_lock);
    snprintf(lp, sizeof lp, "%s/%s", b1, br_op_lock);
    CHECK(file_exists(lp) && file_mode(lp) == 0644, "openers lock exact name match: %s", br_op_lock);
    snprintf(lp, sizeof lp, "%s/%s", b1, br_tr_lock);
    CHECK(file_exists(lp) && file_mode(lp) == 0644, "transition lock exact name match: %s", br_tr_lock);

    /* REAL TWO-PROCESS INTEROP: while our hold_take holds .write.lock, real br 0.7.6 MUST time out with exit 2! */
    snprintf(cmd, sizeof cmd, "cd '%s' && br --lock-timeout 60 create 'blocked' >/dev/null 2>&1", t1);
    int br_st = system(cmd);
    CHECK(WIFEXITED(br_st) && WEXITSTATUS(br_st) == 2, "br blocked while we hold locks: exit=%d", WEXITSTATUS(br_st));

    /* Drop locks (twice for idempotence) -> br MUST now succeed with exit 0! */
    hold_drop(&hold);
    hold_drop(&hold);
    CHECK(hold.fd_write == -1 && hold.fd_db == -1 && hold.fd_jsonl == -1 && hold.fd_openers == -1 && hold.held == 0,
          "hold_drop resets fds");
    snprintf(cmd, sizeof cmd, "cd '%s' && br --lock-timeout 200 create 'unblocked' >/dev/null 2>&1", t1);
    br_st = system(cmd);
    CHECK(WIFEXITED(br_st) && WEXITSTATUS(br_st) == 0, "br succeeds after hold_drop: exit=%d", WEXITSTATUS(br_st));

    /* Contention on .write.lock (JSON mode + text mode + argv --lock-timeout) */
    char ws_path[1200], db_path[1200], jl_path[1200], op_path[1200];
    snprintf(ws_path, sizeof ws_path, "%s/.write.lock", b1);
    snprintf(db_path, sizeof db_path, "%s/%s", b1, br_db_lock);
    snprintf(jl_path, sizeof jl_path, "%s/%s", b1, br_jl_lock);
    snprintf(op_path, sizeof op_path, "%s/%s", b1, br_op_lock);

    /* 3a: Child holds .write.lock; test JSON error and --lock-timeout=40 from argv */
    pid_t holder = spawn_lock_holder(ws_path, LOCK_EX, 500);
    char *argv_to[] = {"br", "--lock-timeout=40", "--json", "comments", "add", NULL};
    ctx_reset(5, argv_to, env_empty, F_JSON);
    make_setup(setup_buf, b1, 1, 1);
    rc = hold_take((SETUP *)setup_buf, HOLD_ALL_WRITE, &hold);
    CHECK(rc == 2, "contended .write.lock JSON rc=%lld (want 2)", (long long)rc);
    test_out[test_out_len] = 0;
    CHECK(strstr((char *)test_out, "\"code\": \"DATABASE_LOCKED\"") != NULL, "JSON DATABASE_LOCKED");
    CHECK(strstr((char *)test_out, "\"lock_role\": \"workspace write lock\"") != NULL, "JSON role workspace");
    CHECK(strstr((char *)test_out, "\"retryable\": true") != NULL, "JSON retryable true");
    CHECK(strstr((char *)test_out, "\"timeout_ms\": 40") != NULL, "JSON timeout_ms 40");

    /* 3b: Text mode stderr via CTX_NOTE */
    char *argv_to2[] = {"br", "--lock-timeout", "35", "comments", "add", NULL};
    ctx_reset(5, argv_to2, env_empty, F_NO_COLOR);
    make_setup(setup_buf, b1, 1, 1);
    rc = hold_take((SETUP *)setup_buf, HOLD_ALL_WRITE, &hold);
    CHECK(rc == 2, "contended .write.lock text rc=%lld", (long long)rc);
    CHECK(*(uint64_t *)(g_ctx + CTX_OUT_LEN) == 0, "text error writes nothing to stdout");
    const char *note = *(const char **)(g_ctx + CTX_NOTE);
    CHECK(note && strstr(note, "Error: Timed out after 35ms waiting for write lock (workspace write lock) at ") != NULL,
          "text err msg: %s", note ? note : "(null)");
    CHECK(note && strstr(note, "\nHint: Retry after the active writer finishes") != NULL, "text hint");
    reap(holder);

    /* 3c: Child holds .br-db-write-*.lock -> must report database-authority sha256, retryable:false, and release .write.lock! */
    holder = spawn_lock_holder(db_path, LOCK_EX, 500);
    ctx_reset(0, NULL, env_empty, F_JSON);
    make_setup(setup_buf, b1, 1, 1);
    hold.timeout_ms = 50;
    rc = hold_take((SETUP *)setup_buf, HOLD_ALL_WRITE | HOLD_USE_TIMEOUT, &hold);
    CHECK(rc == 2, "contended db lock rc=%lld", (long long)rc);
    test_out[test_out_len] = 0;
    CHECK(strstr((char *)test_out, "\"lock_role\": \"database-family write lock\"") != NULL, "db lock role");
    CHECK(strstr((char *)test_out, "<database-authority sha256=") != NULL, "db lock descriptor");
    CHECK(strstr((char *)test_out, "\"retryable\": false") != NULL, "db lock retryable false");
    CHECK(hold.fd_write == -1 && hold.held == 0, "dropped .write.lock on db lock failure");
    reap(holder);

    /* 3d: Child holds .br-jsonl-write-*.lock -> jsonl-authority descriptor */
    holder = spawn_lock_holder(jl_path, LOCK_EX, 500);
    ctx_reset(0, NULL, env_empty, F_JSON);
    make_setup(setup_buf, b1, 1, 1);
    hold.timeout_ms = 50;
    rc = hold_take((SETUP *)setup_buf, HOLD_ALL_WRITE | HOLD_USE_TIMEOUT, &hold);
    CHECK(rc == 2, "contended jsonl lock rc=%lld", (long long)rc);
    test_out[test_out_len] = 0;
    CHECK(strstr((char *)test_out, "\"lock_role\": \"JSONL-family write lock\"") != NULL, "jsonl lock role");
    CHECK(strstr((char *)test_out, "<jsonl-authority sha256=") != NULL, "jsonl lock descriptor");
    reap(holder);

    /* 3e: Child holds .write.lock briefly (60ms) while we wait up to 500ms -> MUST SUCCEED! */
    holder = spawn_lock_holder(ws_path, LOCK_EX, 60);
    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, b1, 1, 1);
    hold.timeout_ms = 500;
    rc = hold_take((SETUP *)setup_buf, HOLD_TWO | HOLD_USE_TIMEOUT, &hold);
    CHECK(rc == 0, "wait-then-acquire .write.lock rc=%lld", (long long)rc);
    /* Test HOLD_ADD to add JSONL + OPENERS_EX onto HOLD_TWO */
    rc = hold_take((SETUP *)setup_buf, HOLD_ADD | HOLD_JSONL | HOLD_OPENERS_EX, &hold);
    CHECK(rc == 0, "HOLD_ADD jsonl+openers_ex rc=%lld", (long long)rc);
    CHECK((hold.held & HOLD_ALL_WRITE) == HOLD_ALL_WRITE, "all 4 locks held: %llx", (unsigned long long)hold.held);
    hold_drop(&hold);
    reap(holder);

    /* 3f: Shared reader on .br-db-openers allows another HOLD_OPENERS_SH, blocks HOLD_OPENERS_EX! */
    holder = spawn_lock_holder(op_path, LOCK_SH, 500);
    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, b1, 1, 1);
    hold.timeout_ms = 60;
    rc = hold_take((SETUP *)setup_buf, HOLD_OPENERS_SH | HOLD_USE_TIMEOUT, &hold);
    CHECK(rc == 0, "HOLD_OPENERS_SH compatible with LOCK_SH rc=%lld", (long long)rc);
    /* Upgrade via HOLD_ADD | HOLD_OPENERS_EX while peer still holds LOCK_SH -> must fail with 7 */
    rc = hold_take((SETUP *)setup_buf, HOLD_ADD | HOLD_OPENERS_EX, &hold);
    CHECK(rc == 7, "HOLD_OPENERS_EX blocked by reader rc=%lld (want 7)", (long long)rc);
    reap(holder);

    /* Self-upgrade from HOLD_OPENERS_SH -> HOLD_OPENERS_EX when no peer holds it -> must NOT self-deadlock! */
    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, b1, 1, 1);
    hold.timeout_ms = 100;
    rc = hold_take((SETUP *)setup_buf, HOLD_OPENERS_SH | HOLD_USE_TIMEOUT, &hold);
    CHECK(rc == 0, "HOLD_OPENERS_SH alone rc=%lld", (long long)rc);
    rc = hold_take((SETUP *)setup_buf, HOLD_ADD | HOLD_OPENERS_EX, &hold);
    CHECK(rc == 0, "upgrade SH->EX without self-deadlock rc=%lld", (long long)rc);
    hold_drop(&hold);

    /* 3g: Unsafe locks (symlink, directory, mode 444) and .sync.lock dangling symlink (S13.7.2) */
    char t2[1024], b2[1024], p_ws[1200], p_sync[1200], p_other[1200];
    snprintf(t2, sizeof t2, "%s/tr_unsafe", root);
    snprintf(b2, sizeof b2, "%s/.beads", t2);
    mkdir(t2, 0755);
    mkdir(b2, 0755);
    snprintf(p_ws, sizeof p_ws, "%s/.write.lock", b2);
    snprintf(p_other, sizeof p_other, "%s/other", b2);
    write_str(p_other, "", 0644);
    symlink("other", p_ws);
    ctx_reset(0, NULL, env_empty, F_JSON);
    make_setup(setup_buf, b2, 1, 0);
    hold.timeout_ms = 50;
    rc = hold_take((SETUP *)setup_buf, HOLD_THREE | HOLD_USE_TIMEOUT, &hold);
    CHECK(rc == 7, "symlink .write.lock -> rc=%lld (want 7)", (long long)rc);
    test_out[test_out_len] = 0;
    CHECK(strstr((char *)test_out, "Refusing unsafe workspace write lock path") != NULL, "unsafe msg: %s", (char *)test_out);
    CHECK(count_dir_suffix(b2, ".lock") == 1, "no db/jsonl lock created after unsafe .write.lock");
    unlink(p_ws);

    /* Mode 444 .write.lock -> rc=7 Permission denied */
    write_str(p_ws, "", 0444);
    ctx_reset(0, NULL, env_empty, F_JSON);
    make_setup(setup_buf, b2, 1, 0);
    hold.timeout_ms = 50;
    rc = hold_take((SETUP *)setup_buf, HOLD_TWO | HOLD_USE_TIMEOUT, &hold);
    CHECK(rc == 7, "mode 444 .write.lock -> rc=%lld (want 7)", (long long)rc);
    test_out[test_out_len] = 0;
    CHECK(strstr((char *)test_out, "Permission denied (os error 13)") != NULL, "perm denied msg: %s", (char *)test_out);
    chmod(p_ws, 0644);

    /* .sync.lock as dangling symlink -> allowed per S13.7.2! */
    snprintf(p_sync, sizeof p_sync, "%s/.sync.lock", b2);
    symlink("sync_target", p_sync);
    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, b2, 1, 0);
    hold.timeout_ms = 50;
    rc = hold_take((SETUP *)setup_buf, HOLD_SYNC | HOLD_USE_TIMEOUT, &hold);
    CHECK(rc == 0, "dangling symlink .sync.lock succeeds rc=%lld", (long long)rc);
    hold_drop(&hold);

    /* .transition.lock as directory: tolerated beside existing DB (SU_HAS_DB=1), refused when making new DB (SU_HAS_DB=0, SU_HAS_JSONL=1) */
    char tr_path[1200];
    snprintf(tr_path, sizeof tr_path, "%s/%s", b1, br_tr_lock);
    unlink(tr_path);
    mkdir(tr_path, 0755);
    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, b1, 1, 1); /* existing DB */
    hold.timeout_ms = 50;
    rc = hold_take((SETUP *)setup_buf, HOLD_OPENERS_EX | HOLD_USE_TIMEOUT, &hold);
    CHECK(rc == 0, "transition dir tolerated beside existing DB rc=%lld", (long long)rc);
    hold_drop(&hold);

    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, b1, 1, 0); /* making new DB from jsonl */
    hold.timeout_ms = 50;
    rc = hold_take((SETUP *)setup_buf, HOLD_OPENERS_EX | HOLD_USE_TIMEOUT, &hold);
    CHECK(rc == 7, "transition dir refused when making new DB rc=%lld", (long long)rc);

    umask(old_um);
}

/* ---- 4. history_keep tests */
static void test_history_keep(const char *root) {
    mode_t old_um = umask(0022);
    char t[1024], b[1024], h[1024], p[1200];
    snprintf(t, sizeof t, "%s/tr_hist", root);
    snprintf(b, sizeof b, "%s/.beads", t);
    snprintf(h, sizeof h, "%s/.br_history", b);
    mkdir(t, 0755);
    mkdir(b, 0755);

    char *env_empty[] = {NULL};
    uint8_t setup_buf[SU_SIZE];
    const char *line1 = "{\"id\":\"a-1\",\"title\":\"A-1\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\"}\n";
    STR old1 = {(const uint8_t *)line1, strlen(line1)};
    /* 2026-09-21T14:13:20.000000000Z == 1790000000 */
    DATE d0 = {1790000000LL, 0, 0};

    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, b, 1, 0);
    CHECK(history_keep((SETUP *)setup_buf, &old1, &d0) == 0, "history_keep first");

    snprintf(p, sizeof p, "%s/issues.20260921_141320_000000000.jsonl", h);
    CHECK(file_exists(p) && file_mode(p) == 0644, "copy exists mode 644 (got %o)", file_mode(p));
    size_t n = 0;
    char *got = read_str(p, &n);
    CHECK(got && n == old1.n && memcmp(got, old1.p, n) == 0, "copy bytes exact");
    free(got);

    snprintf(p, sizeof p, "%s/issues.20260921_141320_000000000.jsonl.meta.json", h);
    CHECK(file_exists(p) && file_mode(p) == 0644, "meta exists mode 644");
    got = read_str(p, &n);
    const char *want_meta =
        "{\"target\":{\"kind\":\"relative\",\"path\":\"issues.jsonl\"},\"protected\":false,"
        "\"raw_sha256\":\"ea22f6de22c8914a51e6a95d84a0cfcd8545923b63827e0cd35554fc9a9da38b\"}";
    CHECK(got && strcmp(got, want_meta) == 0, "meta JSON exact:\n  got =%s\n  want=%s", got ? got : "(null)", want_meta);
    free(got);

    /* Dedup: 10s later with identical content -> NO new copy */
    DATE d_same = {1790000010LL, 0, 0};
    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, b, 1, 0);
    CHECK(history_keep((SETUP *)setup_buf, &old1, &d_same) == 0, "history_keep dedup");
    CHECK(count_dir_suffix(h, ".jsonl") == 1, "dedup kept 1 copy");

    /* Throttle under 5s: 4.999999999s later with different content -> throttled! */
    const char *line2 = "{\"id\":\"a-1\",\"title\":\"A-2\"}\n";
    STR old2 = {(const uint8_t *)line2, strlen(line2)};
    DATE d_under = {1790000004LL, 999999999U, 0};
    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, b, 1, 0);
    CHECK(history_keep((SETUP *)setup_buf, &old2, &d_under) == 0, "history_keep throttle under");
    CHECK(count_dir_suffix(h, ".jsonl") == 1, "throttled at 4.999999999s");

    /* Future by 1ns (-1ns -> trunc(-1/1e9) == 0 < 5) -> throttled (add_history_clock_later)! */
    DATE d_neg1ns = {1789999999LL, 999999999U, 0};
    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, b, 1, 0);
    CHECK(history_keep((SETUP *)setup_buf, &old2, &d_neg1ns) == 0, "history_keep -1ns");
    CHECK(count_dir_suffix(h, ".jsonl") == 1, "throttled at -1ns");

    /* Exact 5s later -> NOT throttled! */
    DATE d_5s = {1790000005LL, 0, 0};
    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, b, 1, 0);
    CHECK(history_keep((SETUP *)setup_buf, &old2, &d_5s) == 0, "history_keep at 5s");
    CHECK(count_dir_suffix(h, ".jsonl") == 2, "created copy at exact 5s");

    /* BR_HISTORY_MIN_INTERVAL_SECS=0 allows 1s later */
    const char *line3 = "{\"id\":\"a-1\",\"title\":\"A-3\"}\n";
    STR old3 = {(const uint8_t *)line3, strlen(line3)};
    DATE d_6s = {1790000006LL, 0, 0};
    char *env_min0[] = {"BR_HISTORY_MIN_INTERVAL_SECS=0", NULL};
    ctx_reset(0, NULL, env_min0, 0);
    make_setup(setup_buf, b, 1, 0);
    CHECK(history_keep((SETUP *)setup_buf, &old3, &d_6s) == 0, "history_keep min=0");
    CHECK(count_dir_suffix(h, ".jsonl") == 3, "min=0 created 3rd copy");

    /* Collision with protected copy at exact timestamp -> creates .1.jsonl */
    DATE d_col = {1790000100LL, 0, 0};
    snprintf(p, sizeof p, "%s/issues.20260921_141500_000000000.jsonl", h);
    write_str(p, "old\n", 0644);
    snprintf(p, sizeof p, "%s/issues.20260921_141500_000000000.jsonl.meta.json", h);
    write_str(p, "{\"target\":{\"kind\":\"relative\",\"path\":\"issues.jsonl\"},\"protected\":true,\"raw_sha256\":\"00\"}", 0644);
    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, b, 1, 0);
    CHECK(history_keep((SETUP *)setup_buf, &old1, &d_col) == 0, "history_keep collision");
    snprintf(p, sizeof p, "%s/issues.20260921_141500_000000000.1.jsonl", h);
    CHECK(file_exists(p), "collision created .1.jsonl");

    /* 30-day pruning (exact 30d kept, 30d + 1ns pruned) + budget pruning */
    char t30[1024], b30[1024], h30[1024];
    snprintf(t30, sizeof t30, "%s/tr_h30", root);
    snprintf(b30, sizeof b30, "%s/.beads", t30);
    snprintf(h30, sizeof h30, "%s/.br_history", b30);
    mkdir(t30, 0755);
    mkdir(b30, 0755);
    mkdir(h30, 0755);
    /* now = 2026-09-21 14:13:20.500000000; cutoff = 2026-08-22 14:13:20.500000000 */
    char p_keep[1200], p_drop[1200], p_prot[1200];
    snprintf(p_keep, sizeof p_keep, "%s/issues.20260822_141320_500000000.jsonl", h30);
    snprintf(p_drop, sizeof p_drop, "%s/issues.20260822_141320_499999999.jsonl", h30);
    snprintf(p_prot, sizeof p_prot, "%s/issues.20260701_000000_000000000.jsonl", h30);
    write_str(p_keep, "k\n", 0644);
    write_str(p_drop, "d\n", 0644);
    write_str(p_prot, "p\n", 0644);
    snprintf(p, sizeof p, "%s.meta.json", p_prot);
    write_str(p, "{\"target\":{\"kind\":\"relative\",\"path\":\"issues.jsonl\"},\"protected\":true,\"raw_sha256\":\"aa\"}", 0644);
    DATE d_half = {1790000000LL, 500000000U, 0};
    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, b30, 1, 0);
    CHECK(history_keep((SETUP *)setup_buf, &old1, &d_half) == 0, "history_keep 30d");
    CHECK(file_exists(p_keep), "exact 30d copy kept");
    CHECK(!file_exists(p_drop), "30d+1ns copy pruned");
    CHECK(file_exists(p_prot), "protected very old copy kept");

    /* BR_HISTORY_MAX_BYTES=60 prunes older sidecar copy while keeping recent legacy (no sidecar) and newest */
    char p_leg[1200], p_oldv[1200], p_oldvm[1200];
    snprintf(p_leg, sizeof p_leg, "%s/issues.20260919_000000_000000000.jsonl", h30);
    write_str(p_leg, "legacy_old_data_more_than_60_bytes_012345678901234567890123456789\n", 0644);
    snprintf(p_oldv, sizeof p_oldv, "%s/issues.20260920_000000_000000000.jsonl", h30);
    snprintf(p_oldvm, sizeof p_oldvm, "%s.meta.json", p_oldv);
    write_str(p_oldv, "old\n", 0644);
    write_str(p_oldvm, "{\"target\":{\"kind\":\"relative\",\"path\":\"issues.jsonl\"},\"protected\":false,\"raw_sha256\":\"bb\"}", 0644);
    char *env_b60[] = {"BR_HISTORY_MAX_BYTES=60", NULL};
    DATE d_later = {1790000020LL, 0, 0};
    ctx_reset(0, NULL, env_b60, 0);
    make_setup(setup_buf, b30, 1, 0);
    CHECK(history_keep((SETUP *)setup_buf, &old2, &d_later) == 0, "history_keep budget=60");
    CHECK(!file_exists(p_oldv) && !file_exists(p_oldvm), "budget pruned old verified copy + meta");
    CHECK(file_exists(p_leg), "budget did not touch legacy copy without sidecar");

    /* Max 100 copies pruning */
    char t100[1024], b100[1024], h100[1024];
    snprintf(t100, sizeof t100, "%s/tr_h100", root);
    snprintf(b100, sizeof b100, "%s/.beads", t100);
    snprintf(h100, sizeof h100, "%s/.br_history", b100);
    mkdir(t100, 0755);
    mkdir(b100, 0755);
    mkdir(h100, 0755);
    for (int i = 0; i < 103; i++) {
        snprintf(p, sizeof p, "%s/issues.20260901_%02d%02d00_000000000.jsonl", h100, i / 60, i % 60);
        write_str(p, "old\n", 0644);
    }
    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, b100, 1, 0);
    CHECK(history_keep((SETUP *)setup_buf, &old1, &d0) == 0, "history_keep 100");
    CHECK(count_dir_suffix(h100, ".jsonl") == 100, "pruned to exactly 100 copies (got %d)", count_dir_suffix(h100, ".jsonl"));

    /* Disabled via config.yaml sync.history_enabled: false and symlink .br_history refusal */
    char toff[1024], boff[1024], hoff[1024], cfg[1200];
    snprintf(toff, sizeof toff, "%s/tr_hoff", root);
    snprintf(boff, sizeof boff, "%s/.beads", toff);
    snprintf(hoff, sizeof hoff, "%s/.br_history", boff);
    snprintf(cfg, sizeof cfg, "%s/config.yaml", boff);
    mkdir(toff, 0755);
    mkdir(boff, 0755);
    write_str(cfg, "issue_prefix: zz\nsync:\n  history_enabled: false\n", 0644);
    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, boff, 1, 0);
    CHECK(history_keep((SETUP *)setup_buf, &old1, &d0) == 0, "history disabled returns 0");
    CHECK(!file_exists(hoff), "history disabled creates no .br_history");

    unlink(cfg);
    symlink("nowhere", hoff);
    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, boff, 1, 0);
    CHECK(history_keep((SETUP *)setup_buf, &old1, &d0) < 0, "symlink .br_history returns < 0");

    umask(old_um);
}

/* ---- 5. last_touched tests */
static void test_last_touched(const char *root) {
    char t[1024], b[1024], lt[1200], target[1200];
    snprintf(t, sizeof t, "%s/tr_lt", root);
    snprintf(b, sizeof b, "%s/.beads", t);
    snprintf(lt, sizeof lt, "%s/last-touched", b);
    snprintf(target, sizeof target, "%s/other", b);
    mkdir(t, 0755);
    mkdir(b, 0755);

    uint8_t setup_buf[SU_SIZE];
    char *env_empty[] = {NULL};

    /* Default -> unknown, mode 0600 */
    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, b, 1, 0);
    CHECK(last_touched((SETUP *)setup_buf, (const uint8_t *)"a-1", 3) == 0, "last_touched unknown");
    CHECK(file_mode(lt) == 0600, "last-touched mode 600 (got %o)", file_mode(lt));
    char *got = read_str(lt, NULL);
    CHECK(got && strcmp(got, "a-1\nunknown\n") == 0, "lt unknown got=%s", got ? got : "(null)");
    free(got);

    /* The second line is what write_actor says. Who that is (--actor, the variables, the configuration) is write.S's and setup.S's, and
     * tested by the cases of `comments add` and `update` with those (br/test/native.py) */
    the_actor = "alice";
    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, b, 1, 0);
    last_touched((SETUP *)setup_buf, (const uint8_t *)"a-2", 3);
    got = read_str(lt, NULL);
    CHECK(got && strcmp(got, "a-2\nalice\n") == 0, "lt actor got=%s", got ? got : "(null)");
    free(got);

    /* Actor with newline omitted */
    the_actor = "line1\nline2";
    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, b, 1, 0);
    last_touched((SETUP *)setup_buf, (const uint8_t *)"a-7", 3);
    got = read_str(lt, NULL);
    CHECK(got && strcmp(got, "a-7\n") == 0, "lt newline actor omitted got=%s", got ? got : "(null)");
    free(got);

    /* Symlink at last-touched written through (S13.6) */
    unlink(lt);
    write_str(target, "before", 0644);
    symlink("other", lt);
    the_actor = "unknown";
    ctx_reset(0, NULL, env_empty, 0);
    make_setup(setup_buf, b, 1, 0);
    last_touched((SETUP *)setup_buf, (const uint8_t *)"a-8", 3);
    struct stat lst;
    CHECK(lstat(lt, &lst) == 0 && S_ISLNK(lst.st_mode), "last-touched stays symlink");
    got = read_str(target, NULL);
    CHECK(got && strcmp(got, "a-8\nunknown\n") == 0, "last-touched wrote through symlink got=%s", got ? got : "(null)");
    free(got);
}

int main(void) {
    char tmpl[512];
    const char *tmp = getenv("TMPDIR");
    if (!tmp || !*tmp) tmp = "/tmp";
    snprintf(tmpl, sizeof tmpl, "%s/fta_file_test_XXXXXX", tmp);
    char *root = mkdtemp(tmpl);
    if (!root) {
        perror("mkdtemp");
        return 2;
    }
    test_canon_dir(root);
    test_file_put(root);
    test_locks_and_br(root);
    test_history_keep(root);
    test_last_touched(root);

    /* ---- 6. Wave 1 opener/transition lock precedence & WAL checkpoint skipped error */
    {
        char tw[1024], bw[1024], trp[1200], opp[1200], otherp[1200];
        snprintf(tw, sizeof tw, "%s/tr_w1", root);
        snprintf(bw, sizeof bw, "%s/.beads", tw);
        mkdir(tw, 0755);
        mkdir(bw, 0755);
        snprintf(otherp, sizeof otherp, "%s/other", bw);
        write_str(otherp, "x", 0644);
        /* Discover exact opener/transition lock names by running hold_take once */
        uint8_t setup_buf[SU_SIZE];
        uint8_t hold_buf[H_SIZE];
        char *env_empty[] = {NULL};
        ctx_reset(0, NULL, env_empty, F_JSON);
        make_setup(setup_buf, bw, 1, 0);
        CHECK(hold_take((SETUP *)setup_buf, HOLD_OPENERS_EX, (HOLD *)hold_buf) == 0, "w1 seed openers");
        hold_drop((HOLD *)hold_buf);
        char op_name[256] = {0}, tr_name[256] = {0};
        DIR *dp = opendir(bw);
        struct dirent *de;
        while (dp && (de = readdir(dp))) {
            if (strncmp(de->d_name, ".br-db-openers-", 15) == 0 && strstr(de->d_name, ".transition.lock"))
                strncpy(tr_name, de->d_name, sizeof tr_name - 1);
            else if (strncmp(de->d_name, ".br-db-openers-", 15) == 0)
                strncpy(op_name, de->d_name, sizeof op_name - 1);
        }
        if (dp) closedir(dp);
        CHECK(op_name[0] && tr_name[0], "w1 discovered op=%s tr=%s", op_name, tr_name);
        snprintf(opp, sizeof opp, "%s/%s", bw, op_name);
        snprintf(trp, sizeof trp, "%s/%s", bw, tr_name);

        /* Case A: broken openers symlink must fail on openers WITHOUT creating .transition.lock */
        unlink(opp);
        unlink(trp);
        symlink("other", opp);
        ctx_reset(0, NULL, env_empty, F_JSON);
        make_setup(setup_buf, bw, 1, 0);
        int64_t rc = hold_take((SETUP *)setup_buf, HOLD_OPENERS_EX, (HOLD *)hold_buf);
        CHECK(rc == 7, "w1 broken openers returns 7 (got %lld)", (long long)rc);
        CHECK(!file_exists(trp), "w1 broken openers must NOT create .transition.lock");
        test_out[test_out_len] = 0;
        CHECK(strstr((const char *)test_out, "Refusing unsafe database opener lease path") != NULL,
              "w1 broken openers message: %s", (const char *)test_out);

        /* Case B: broken .transition.lock symlink must emit WAL_CHECKPOINT_SKIPPED_MSG WITHOUT creating openers */
        unlink(opp);
        unlink(trp);
        symlink("other", trp);
        ctx_reset(0, NULL, env_empty, F_JSON);
        make_setup(setup_buf, bw, 1, 0);
        rc = hold_take((SETUP *)setup_buf, HOLD_OPENERS_EX, (HOLD *)hold_buf);
        CHECK(rc == 7, "w1 broken transition returns 7 (got %lld)", (long long)rc);
        CHECK(!file_exists(opp), "w1 broken transition must NOT create openers lock");
        test_out[test_out_len] = 0;
        CHECK(strstr((const char *)test_out, "WAL checkpoint skipped: another br process has the database open") != NULL,
              "w1 transition message: %s", (const char *)test_out);
        unlink(trp);
    }

    /* ---- 7. Workspace write waiter queue (.beads/.write-waiters.lock/) */
    {
        char tw[1024], bw[1024], wlp[1200], qp[1200], pbuf[1400], tgt[1200];
        uint8_t setup_buf[SU_SIZE];
        uint8_t hold_buf[H_SIZE];
        char *env_empty[] = {NULL};
        struct stat st;

        /* 7a. Uncontended: .write-waiters.lock/ must NOT be created */
        snprintf(tw, sizeof tw, "%s/wq_uncont", root);
        snprintf(bw, sizeof bw, "%s/.beads", tw);
        mkdir(tw, 0755); mkdir(bw, 0755);
        snprintf(qp, sizeof qp, "%s/.write-waiters.lock", bw);
        ctx_reset(0, NULL, env_empty, F_JSON);
        make_setup(setup_buf, bw, 1, 0);
        CHECK(hold_take((SETUP *)setup_buf, HOLD_WRITE, (HOLD *)hold_buf) == 0, "wq 7a uncontended succeeds");
        hold_drop((HOLD *)hold_buf);
        CHECK(lstat(qp, &st) != 0 && errno == ENOENT, "wq 7a uncontended must NOT create .write-waiters.lock");

        /* 7b. Contended --lock-timeout 0: fails 2 WITHOUT creating .write-waiters.lock/ */
        snprintf(wlp, sizeof wlp, "%s/.write.lock", bw);
        int hfd = open(wlp, O_RDWR | O_CREAT, 0644);
        CHECK(hfd >= 0 && flock(hfd, LOCK_EX) == 0, "wq 7b hold .write.lock");
        char *argv_to0[] = {"br", "create", "--lock-timeout", "0", NULL};
        ctx_reset(4, argv_to0, env_empty, F_JSON);
        make_setup(setup_buf, bw, 1, 0);
        int64_t rc = hold_take((SETUP *)setup_buf, HOLD_WRITE, (HOLD *)hold_buf);
        CHECK(rc == 2, "wq 7b timeout 0 returns 2 (got %lld)", (long long)rc);
        CHECK(lstat(qp, &st) != 0 && errno == ENOENT, "wq 7b timeout 0 must NOT create .write-waiters.lock");

        /* 7c. Contended --lock-timeout 120: creates .write-waiters.lock/ (0700), leaves it empty after timeout */
        char *argv_to120[] = {"br", "create", "--lock-timeout", "120", NULL};
        ctx_reset(4, argv_to120, env_empty, F_JSON);
        make_setup(setup_buf, bw, 1, 0);
        rc = hold_take((SETUP *)setup_buf, HOLD_WRITE, (HOLD *)hold_buf);
        CHECK(rc == 2, "wq 7c timeout 120 returns 2 (got %lld)", (long long)rc);
        CHECK(lstat(qp, &st) == 0 && S_ISDIR(st.st_mode) && (st.st_mode & 0777) == 0700,
              "wq 7c .write-waiters.lock dir mode 0700");
        int nent = 0;
        DIR *dp = opendir(qp);
        struct dirent *de;
        while (dp && (de = readdir(dp))) {
            if (strcmp(de->d_name, ".") != 0 && strcmp(de->d_name, "..") != 0) nent++;
        }
        if (dp) closedir(dp);
        CHECK(nent == 0, "wq 7c .write-waiters.lock empty after timeout (nent=%d)", nent);
        flock(hfd, LOCK_UN); close(hfd);

        /* 7d. Contended wait that succeeds (child holds .write.lock 150ms then releases) */
        pid_t cpid = fork();
        if (cpid == 0) {
            int cfd = open(wlp, O_RDWR | O_CREAT, 0644);
            if (cfd >= 0) { flock(cfd, LOCK_EX); usleep(150000); flock(cfd, LOCK_UN); close(cfd); }
            _exit(0);
        }
        usleep(30000);
        char *argv_to2000[] = {"br", "create", "--lock-timeout", "2000", NULL};
        ctx_reset(4, argv_to2000, env_empty, F_JSON);
        make_setup(setup_buf, bw, 1, 0);
        rc = hold_take((SETUP *)setup_buf, HOLD_WRITE, (HOLD *)hold_buf);
        CHECK(rc == 0, "wq 7d contended wait succeeds (rc=%lld)", (long long)rc);
        if (rc == 0) hold_drop((HOLD *)hold_buf);
        int wst = 0; waitpid(cpid, &wst, 0);
        nent = 0;
        dp = opendir(qp);
        while (dp && (de = readdir(dp))) {
            if (strcmp(de->d_name, ".") != 0 && strcmp(de->d_name, "..") != 0) nent++;
        }
        if (dp) closedir(dp);
        CHECK(nent == 0, "wq 7d .write-waiters.lock empty after success (nent=%d)", nent);

        /* 7e. Abandoned waiter ignored & preserved; live waiter blocks free .write.lock */
        snprintf(pbuf, sizeof pbuf, "%s/00000000000000000001-0123456789abcdef.waiter", qp);
        write_str(pbuf, "dead", 0600);
        ctx_reset(0, NULL, env_empty, F_JSON);
        make_setup(setup_buf, bw, 1, 0);
        rc = hold_take((SETUP *)setup_buf, HOLD_WRITE, (HOLD *)hold_buf);
        CHECK(rc == 0, "wq 7e abandoned waiter does not block");
        if (rc == 0) hold_drop((HOLD *)hold_buf);
        CHECK(file_exists(pbuf), "wq 7e abandoned waiter file preserved");

        int lfd = open(pbuf, O_RDWR);
        CHECK(lfd >= 0 && flock(lfd, LOCK_EX) == 0, "wq 7e lock live waiter");
        char *argv_to80[] = {"br", "create", "--lock-timeout", "80", NULL};
        ctx_reset(4, argv_to80, env_empty, F_JSON);
        make_setup(setup_buf, bw, 1, 0);
        rc = hold_take((SETUP *)setup_buf, HOLD_WRITE, (HOLD *)hold_buf);
        CHECK(rc == 2, "wq 7e live waiter blocks free .write.lock (rc=%lld)", (long long)rc);
        flock(lfd, LOCK_UN); close(lfd);
        unlink(pbuf);

        /* 7f. Broken queue errors: unexpected entry, symlink entry, file queue, symlink queue */
        snprintf(pbuf, sizeof pbuf, "%s/junk", qp);
        write_str(pbuf, "x", 0600);
        ctx_reset(0, NULL, env_empty, F_JSON);
        make_setup(setup_buf, bw, 1, 0);
        rc = hold_take((SETUP *)setup_buf, HOLD_WRITE, (HOLD *)hold_buf);
        test_out[test_out_len] = 0;
        CHECK(rc == 7 && strstr((const char *)test_out, "unexpected waiter entry") != NULL,
              "wq 7f unexpected entry rc=%lld out=%s", (long long)rc, (const char *)test_out);
        unlink(pbuf);

        snprintf(tgt, sizeof tgt, "%s/ext_f", tw);
        write_str(tgt, "x", 0600);
        snprintf(pbuf, sizeof pbuf, "%s/00000000000000000001-0123456789abcdef.waiter", qp);
        symlink(tgt, pbuf);
        ctx_reset(0, NULL, env_empty, F_JSON);
        make_setup(setup_buf, bw, 1, 0);
        rc = hold_take((SETUP *)setup_buf, HOLD_WRITE, (HOLD *)hold_buf);
        test_out[test_out_len] = 0;
        CHECK(rc == 7 && strstr((const char *)test_out, "must not be a symlink") != NULL,
              "wq 7f symlink entry rc=%lld out=%s", (long long)rc, (const char *)test_out);
        unlink(pbuf);
        rmdir(qp);

        write_str(qp, "notadir", 0644);
        ctx_reset(0, NULL, env_empty, F_JSON);
        make_setup(setup_buf, bw, 1, 0);
        rc = hold_take((SETUP *)setup_buf, HOLD_WRITE, (HOLD *)hold_buf);
        test_out[test_out_len] = 0;
        CHECK(rc == 7 && strstr((const char *)test_out, "expected a directory, not a symlink or special file") != NULL,
              "wq 7f file queue rc=%lld out=%s", (long long)rc, (const char *)test_out);
        unlink(qp);
    }

    printf("file.c: %d checks, %d failures (dir %s)\n", checks, failures, root);
    return failures ? 1 : 0;
}
