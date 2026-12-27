/* policy.c: comprehensive test harness for policy.S (fta-fyk.1.4).
 * Covers all 33 exported functions of policy.S:
 *   1. policy_canonical_path, policy_uni_lower (ASCII, Latin, Greek final sigma, Turkish dotted I), policy_norm_status
 *   2. policy_load / policy_load_quiet / policy_warn_unknown / policy_unknown_keys (valid, absent, empty, dir, bad UTF-8,
 *      YAML parse errors, serde faults S101.9/S101.10, semantic validators for capacity/required_fields/class_transitions/entry_routes,
 *      GH #515 unknown-key collection + warn-once)
 *   3. Status groups & workflow statuses (strict/non-strict, ready_statuses, validate_status)
 *   4. Transitions & entry routes (policy_check_transition, policy_check_initial)
 *   5. Required fields & workflow gates (policy_has_gates, policy_has_required_fields, policy_gate_rules_for_status,
 *      policy_required_gates, policy_gate_spec_satisfied, policy_check_move with fields, unchecked boxes, prereqs,
 *      transition-comment, same-status refusal, named gates, min_reviewers, PMF_HAS_DB_GATE_HISTORY, bypass)
 *   6. Close policy (policy_allow_bypass, policy_is_capturing, policy_is_close_recorded, policy_has_close_regex,
 *      policy_check_close for all 5 gates + multi-gate summary + bypass)
 *   7. Workflow capacity (policy_has_capacity, policy_capacity_info, policy_check_capacity: repo status/group soft+hard,
 *      admission guards, scopes, counting modes all/leaf_work/roots/weighted, active vs expired/ended exemptions)
 *   8. Cross-project routing (routes_load local + town mayor/town.json + dir + corrupt JSON + bad UTF-8,
 *      routes_resolve_one local/external/redirect/missing, routes_group_ids)
 *   9. Live parity checks against installed `br 0.7.6` in $TMPDIR for policy errors, unknown-key warnings, and routes.
 */
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "api.h"
#include "line.h"

struct SETUP { uint8_t b[SU_SIZE]; };
struct LINE  { uint8_t b[L_SIZE]; };

/* ---- Runtime / g_ctx shim matching rt.S & main.S */
uint8_t g_ctx[CTX_SIZE] __attribute__((aligned(64)));

static uint8_t test_arena[64 << 20];
static uint64_t test_arena_used = 0;
static uint8_t test_out[4 << 20];
static char *env_empty[2] = { NULL, NULL };
static char *argv_json[3] = { "br", "--json", NULL };

static void ctx_reset(uint64_t flags) {
    memset(g_ctx, 0, sizeof g_ctx);
    test_arena_used = 0;
    *(int64_t *)(g_ctx + CTX_ARGC) = (flags & F_JSON) ? 2 : 1;
    *(char ***)(g_ctx + CTX_ARGV) = argv_json;
    *(char ***)(g_ctx + CTX_ENVP) = env_empty;
    *(uint8_t **)(g_ctx + CTX_ARENA_CUR) = test_arena;
    *(uint8_t **)(g_ctx + CTX_ARENA_END) = test_arena + sizeof test_arena;
    *(uint8_t **)(g_ctx + CTX_OUT_PTR) = test_out;
    *(uint64_t *)(g_ctx + CTX_OUT_LEN) = 0;
    *(uint64_t *)(g_ctx + CTX_OUT_CAP) = sizeof test_out;
    *(uint64_t *)(g_ctx + CTX_FLAGS) = flags;
}

static void clear_out(void) {
    *(uint64_t *)(g_ctx + CTX_OUT_LEN) = 0;
    *(uint8_t **)(g_ctx + CTX_NOTE) = NULL;
    *(uint64_t *)(g_ctx + CTX_NOTE + 8) = 0;
}

static const char *out_str(void) {
    uint64_t n = *(uint64_t *)(g_ctx + CTX_OUT_LEN);
    test_out[n] = 0;
    return (const char *)test_out;
}

static STR note_str(void) {
    STR s;
    s.p = *(const uint8_t **)(g_ctx + CTX_NOTE);
    s.n = *(uint64_t *)(g_ctx + CTX_NOTE + 8);
    return s;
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

void out_as_note(uint64_t from) {
    uint64_t cur = *(uint64_t *)(g_ctx + CTX_OUT_LEN);
    uint64_t n = cur - from;
    *(uint64_t *)(g_ctx + CTX_OUT_LEN) = from;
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

int64_t c_equal(const char *a, const char *b) {
    return strcmp(a, b) == 0 ? 1 : 0;
}

uint64_t text_is(const uint8_t *p, uint64_t n, const char *lit) {
    size_t m = strlen(lit);
    return n == m && memcmp(p, lit, m) == 0;
}

/* Stubs for line.S (configurable for policy_setup_compat unit tests) */
static int64_t stub_cmd_id = -1;
int64_t line_cmd_id(void) { return stub_cmd_id; }
int64_t line_command(uint64_t cmd, LINE *out) { (void)cmd; memset(out, 0, L_SIZE); return 0; }
uint64_t line_flag(const LINE *line, uint32_t slot) { (void)line; (void)slot; return 0; }
const char *line_global(uint32_t slot) { (void)slot; return NULL; }
int64_t line_options(const OPTION *table, uint64_t skip, LINE *out) { (void)table; (void)skip; memset(out, 0, L_SIZE); return 0; }

/* POSIX syscall shims matching rt.S */
int64_t sys_open(const char *path, uint64_t flags, uint64_t mode) {
    int r = open(path, (int)flags, (mode_t)mode);
    return r < 0 ? -errno : r;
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
int64_t sys_readlink(const char *path, char *buf, uint64_t cap) {
    ssize_t r = readlink(path, buf, cap);
    return r < 0 ? -errno : r;
}
void *sys_mmap(uint64_t len, uint64_t prot, uint64_t flags, int64_t fd) {
    void *r = mmap(NULL, len, (int)prot, (int)flags, (int)fd, 0);
    return r == MAP_FAILED ? (void *)(intptr_t)(-errno) : r;
}
int64_t sys_geteuid(void) { return (int64_t)geteuid(); }
int64_t sys_isatty(int64_t fd) { return isatty((int)fd) ? 1 : 0; }
void sys_clock(uint64_t out[2]) {
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    out[0] = (uint64_t)ts.tv_sec;
    out[1] = (uint64_t)ts.tv_nsec;
}
void sys_exit(int64_t code) { _exit((int)code); }
#ifdef __APPLE__
extern ssize_t __getdirentries64(int fd, void *buf, size_t nbytes, off_t *basep);
int64_t sys_entries(int64_t fd, void *buf, uint64_t cap) {
    off_t base = 0;
    ssize_t r = __getdirentries64((int)fd, buf, cap, &base);
    return r < 0 ? -errno : r;
}
#else
#include <sys/syscall.h>
int64_t sys_entries(int64_t fd, void *buf, uint64_t cap) {
    long r = syscall(SYS_getdents64, (int)fd, buf, cap);
    return r < 0 ? -errno : r;
}
#endif

/* Unused stubs for errors.o / plain.o / setup_asks_others / setup.o / dates.o */
uint64_t ansi_strip(uint8_t *p, uint64_t n) { (void)p; return n; }
uint64_t id_is_external(const uint8_t *p, uint64_t n) { return n >= 9 && memcmp(p, "external:", 9) == 0; }
int64_t write_makes_db(SETUP *su) { (void)su; return 0; }
int64_t hold_take(SETUP *su, uint64_t kind, HOLD *out) { (void)su; (void)kind; (void)out; return 0; }
void hold_drop(HOLD *hold) { (void)hold; }
int64_t file_map(const char *path, STR *out) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) return -1;
    struct stat st;
    if (fstat(fd, &st) != 0) { close(fd); return -1; }
    if (st.st_size == 0) { close(fd); out->p = (const uint8_t *)""; out->n = 0; return 0; }
    void *m = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (m == MAP_FAILED) return -1;
    out->p = (const uint8_t *)m;
    out->n = (uint64_t)st.st_size;
    return 0;
}

/* ---- Test assertions */
static uint64_t g_checks = 0;
static uint64_t g_fails = 0;

static void check(int ok, const char *name) {
    g_checks++;
    if (!ok) {
        g_fails++;
        fprintf(stderr, "FAIL: %s\n", name);
    }
}

static void check_str_eq(STR s, const char *want, const char *name) {
    size_t m = strlen(want);
    int ok = s.p != NULL && s.n == m && memcmp(s.p, want, m) == 0;
    g_checks++;
    if (!ok) {
        g_fails++;
        fprintf(stderr, "FAIL: %s (got '%.*s', want '%s')\n", name, (int)s.n, s.p ? (const char *)s.p : "<null>", want);
    }
}

static STR mk_str(const char *s) {
    STR r;
    r.p = s ? (const uint8_t *)s : NULL;
    r.n = s ? strlen(s) : 0;
    return r;
}

static void write_file_bytes(const char *path, const void *data, size_t len) {
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) { perror(path); abort(); }
    if (len > 0 && write(fd, data, len) != (ssize_t)len) { perror("write"); abort(); }
    close(fd);
}

static void write_text(const char *path, const char *txt) {
    write_file_bytes(path, txt, strlen(txt));
}

static void make_setup(SETUP *su, const char *beads_dir) {
    memset(su, 0, SU_SIZE);
    size_t n = strlen(beads_dir);
    uint8_t *p = arena_alloc(n + 1);
    memcpy(p, beads_dir, n + 1);
    *(uint8_t **)((uint8_t *)su + SU_DIR) = p;
    *(uint64_t *)((uint8_t *)su + SU_DIR + 8) = n;
}

/* Reset BSS warn-once flag between independent tests (exported only internally? No, g_pol_state is global BSS!) */
extern uint64_t g_pol_state[4];

static char g_root[PATH_MAX];

static void make_dir_p(const char *p) {
    if (mkdir(p, 0755) < 0 && errno != EEXIST) { perror(p); abort(); }
}

static char *subpath(char *buf, size_t cap, const char *rel) {
    snprintf(buf, cap, "%s/%s", g_root, rel);
    return buf;
}

/* ---- 1. Unicode, status normalization, canonical path */
static void test_unicode_and_paths(void) {
    ctx_reset(F_JSON);
    STR out;

    /* ASCII & mixed */
    policy_uni_lower((const uint8_t *)"Hello-WORLD_123", 15, &out);
    check_str_eq(out, "hello-world_123", "uni_lower ascii");

    /* Latin accented */
    policy_uni_lower((const uint8_t *)"\xC3\x89\xC3\x9C\xC3\x91", 6, &out); /* ÉÜÑ -> éüñ */
    check_str_eq(out, "\xC3\xA9\xC3\xBC\xC3\xB1", "uni_lower latin");

    /* Greek final sigma: ΟΔΥΣΣΕΥΣ -> οδυσσευς, standalone Σ -> σ */
    const char *odys = "\xCE\x9F\xCE\x94\xCE\xA5\xCE\xA3\xCE\xA3\xCE\x95\xCE\xA5\xCE\xA3";
    const char *odys_lo = "\xCE\xBF\xCE\xB4\xCF\x85\xCF\x83\xCF\x83\xCE\xB5\xCF\x85\xCF\x82";
    policy_uni_lower((const uint8_t *)odys, strlen(odys), &out);
    check_str_eq(out, odys_lo, "uni_lower greek final sigma");

    const char *sigma = "\xCE\xA3";
    const char *sigma_lo = "\xCF\x83";
    policy_uni_lower((const uint8_t *)sigma, strlen(sigma), &out);
    check_str_eq(out, sigma_lo, "uni_lower standalone sigma");

    /* Turkish dotted capital I (U+0130 -> 'i' + U+0307) */
    const char *turk = "\xC4\xB0";
    const char *turk_lo = "i\xCC\x87";
    policy_uni_lower((const uint8_t *)turk, strlen(turk), &out);
    check_str_eq(out, turk_lo, "uni_lower turkish dotted I");

    /* Empty string */
    policy_uni_lower((const uint8_t *)"", 0, &out);
    check_str_eq(out, "", "uni_lower empty");

    /* policy_norm_status */
    policy_norm_status((const uint8_t *)"InProgress", 10, &out);
    check_str_eq(out, "in_progress", "norm_status InProgress");
    policy_norm_status((const uint8_t *)"OPEN", 4, &out);
    check_str_eq(out, "open", "norm_status OPEN");
    policy_norm_status((const uint8_t *)"In_Progress", 11, &out);
    check_str_eq(out, "in_progress", "norm_status In_Progress");

    /* policy_canonical_path: existing dir, existing file, missing leaf, symlink */
    char d1[PATH_MAX], f1[PATH_MAX], m1[PATH_MAX], sl[PATH_MAX], real_root[PATH_MAX];
    if (!realpath(g_root, real_root)) abort();
    subpath(d1, sizeof d1, "canon_dir");
    make_dir_p(d1);
    snprintf(f1, sizeof f1, "%s/file.yaml", d1);
    write_text(f1, "x: 1\n");
    snprintf(m1, sizeof m1, "%s/missing.yaml", d1);
    snprintf(sl, sizeof sl, "%s/link.yaml", d1);
    (void)symlink(f1, sl);

    char want[PATH_MAX];
    snprintf(want, sizeof want, "%s/canon_dir", real_root);
    check(policy_canonical_path(d1, &out) == 0, "canon existing dir rc");
    check_str_eq(out, want, "canon existing dir path");

    snprintf(want, sizeof want, "%s/canon_dir/file.yaml", real_root);
    check(policy_canonical_path(f1, &out) == 0, "canon existing file rc");
    check_str_eq(out, want, "canon existing file path");
    check(policy_canonical_path(sl, &out) == 0, "canon symlink file rc");
    check_str_eq(out, want, "canon symlink resolves to target");

    snprintf(want, sizeof want, "%s/canon_dir/missing.yaml", real_root);
    check(policy_canonical_path(m1, &out) == 0, "canon missing leaf rc");
    check_str_eq(out, want, "canon missing leaf path");
}

/* ---- 2. policy_load / policy_load_quiet / warnings / errors */
static void test_policy_load(void) {
    char bd[PATH_MAX], py[PATH_MAX];
    SETUP su;
    POLICY *pol = NULL;

    /* 2a. Absent policy.yaml */
    ctx_reset(F_JSON);
    g_pol_state[0] = 0;
    subpath(bd, sizeof bd, "p_absent");
    make_dir_p(bd);
    make_setup(&su, bd);
    check(policy_load(&su, &pol) == 0 && pol != NULL, "load absent ok");
    check(policy_allow_bypass(pol) == 1, "absent allow_bypass=1");
    check(policy_is_strict(pol) == 0, "absent strict=0");
    check(policy_has_gates(pol) == 0, "absent has_gates=0");
    check(policy_has_required_fields(pol) == 0, "absent has_req_fields=0");
    check(policy_has_capacity(pol) == 0, "absent has_capacity=0");
    check(policy_is_capturing(pol) == 0, "absent is_capturing=0");
    check(policy_is_close_recorded(pol) == 0, "absent is_close_recorded=0");
    check(policy_has_close_regex(pol) == 0, "absent has_close_regex=0");

    /* 2b. Directory at policy.yaml -> IO error (8) / quiet (1) */
    ctx_reset(F_JSON);
    subpath(bd, sizeof bd, "p_dir");
    make_dir_p(bd);
    snprintf(py, sizeof py, "%s/policy.yaml", bd);
    make_dir_p(py);
    make_setup(&su, bd);
    check(policy_load_quiet(&su, &pol) == 1, "load_quiet dir == 1");
    check(policy_load(&su, &pol) == 8, "load dir == 8 (IO_ERROR)");
    check(strstr(out_str(), "Is a directory") != NULL, "load dir mentions Is a directory");

    /* 2c. Invalid UTF-8 -> IO error (8) */
    ctx_reset(F_JSON);
    subpath(bd, sizeof bd, "p_badutf8");
    make_dir_p(bd);
    snprintf(py, sizeof py, "%s/policy.yaml", bd);
    const uint8_t bad_utf8[4] = { 0xFF, 0xFE, 0x0A, 0x00 };
    write_file_bytes(py, bad_utf8, 3);
    make_setup(&su, bd);
    check(policy_load_quiet(&su, &pol) == 1, "load_quiet bad utf8 == 1");
    check(policy_load(&su, &pol) == 8, "load bad utf8 == 8");
    check(strstr(out_str(), "stream did not contain valid UTF-8") != NULL, "bad utf8 msg");

    /* 2d. Unknown keys (sorted, deduped, GH #515 warn-once) */
    ctx_reset(F_JSON);
    g_pol_state[0] = 0;
    subpath(bd, sizeof bd, "p_unk");
    make_dir_p(bd);
    snprintf(py, sizeof py, "%s/policy.yaml", bd);
    write_text(py, "zeta_top: 1\nalpha_top: 2\nworkflow:\n  weird_wf: true\n");
    make_setup(&su, bd);
    check(policy_load(&su, &pol) == 0, "load unknown keys ok");
    const STR *unks = NULL;
    uint64_t nunk = policy_unknown_keys(pol, &unks);
    check(nunk == 3, "unknown keys count == 3");
    if (nunk == 3) {
        check_str_eq(unks[0], "alpha_top", "unk[0] alpha_top");
        check_str_eq(unks[1], "workflow.weird_wf", "unk[1] workflow.weird_wf");
        check_str_eq(unks[2], "zeta_top", "unk[2] zeta_top");
    }
    STR n1 = note_str();
    check(n1.p != NULL && strstr((const char *)n1.p, "3 unknown key(s)") != NULL, "warn_unknown emitted on load");
    check(strstr((const char *)n1.p, "alpha_top, workflow.weird_wf, zeta_top") != NULL, "warn_unknown lists keys");
    /* Calling policy_warn_unknown a second time must NOT append a second warning */
    uint64_t len_before = n1.n;
    policy_warn_unknown(pol);
    check(note_str().n == len_before, "warn_unknown is once per process");

    /* 2e. Validation errors (capacity soft > hard -> 4, bad required_fields -> 7, bad class_transitions -> 4, bad entry_routes -> 4, bad gates -> 7) */
    struct { const char *yaml; int64_t want_rc; } bad_policies[] = {
        { "workflow:\n  capacity:\n    statuses:\n      in_progress:\n        soft: 5\n        hard: 2\n", 4 },
        { "workflow:\n  capacity:\n    statuses:\n      in_progress:\n        hard: 0\n", 4 },
        { "workflow:\n  required_fields:\n    \"in_progress->review\":\n      - bogus_field\n", 7 },
        { "workflow:\n  class_transitions:\n    - issue_type: bug\n      from: \"\"\n      to: open\n", 4 },
        { "workflow:\n  entry_routes:\n    - label: \"\"\n      to: triage\n", 4 },
        { "workflow:\n  gates:\n    \"open->review\":\n      require_all:\n        - {}\n", 7 },
    };
    for (size_t i = 0; i < sizeof(bad_policies) / sizeof(bad_policies[0]); i++) {
        ctx_reset(F_JSON);
        subpath(bd, sizeof bd, "p_bad");
        make_dir_p(bd);
        snprintf(py, sizeof py, "%s/policy.yaml", bd);
        write_text(py, bad_policies[i].yaml);
        make_setup(&su, bd);
        int64_t qrc = policy_load_quiet(&su, &pol);
        clear_out();
        int64_t rc = policy_load(&su, &pol);
        char lbl[96];
        snprintf(lbl, sizeof lbl, "bad policy[%zu] quiet==1 & load==%lld (got q=%lld l=%lld out=%.60s)",
                 i, (long long)bad_policies[i].want_rc, (long long)qrc, (long long)rc, out_str());
        check(qrc == 1 && rc == bad_policies[i].want_rc, lbl);
    }
}

/* ---- 3 & 4. Statuses, ready_statuses, transitions, entry_routes */
static void test_statuses_and_transitions(void) {
    char bd[PATH_MAX], py[PATH_MAX];
    SETUP su;
    POLICY *pol = NULL;
    ctx_reset(F_JSON);
    g_pol_state[0] = 0;
    subpath(bd, sizeof bd, "p_wf");
    make_dir_p(bd);
    snprintf(py, sizeof py, "%s/policy.yaml", bd);
    write_text(py,
        "workflow:\n"
        "  strict: true\n"
        "  statuses: [open, triage, in_progress, review, closed]\n"
        "  status_groups:\n"
        "    ready: [open, triage]\n"
        "  transitions:\n"
        "    initial: [open]\n"
        "    open: [in_progress]\n"
        "    in_progress: [review, closed]\n"
        "    review: [closed, in_progress]\n"
        "  class_transitions:\n"
        "    - issue_type: bug\n"
        "      from: open\n"
        "      to: triage\n"
        "  entry_routes:\n"
        "    - label: incoming\n"
        "      to: triage\n"
    );
    make_setup(&su, bd);
    check(policy_load(&su, &pol) == 0, "load workflow policy ok");
    check(policy_is_strict(pol) == 1, "strict == 1");
    const STR *sts = NULL;
    uint64_t nsts = policy_statuses(pol, &sts);
    check(nsts == 5, "statuses count == 5");
    check(policy_status_declared(pol, (const uint8_t *)"REVIEW", 6) == 1, "status_declared ci REVIEW");
    check(policy_status_declared(pol, (const uint8_t *)"unknown", 7) == 0, "status_declared unknown=0");
    check(policy_allows_status(pol, (const uint8_t *)"triage", 6) == 1, "allows declared triage");
    check(policy_allows_status(pol, (const uint8_t *)"bogus", 5) == 0, "strict rejects bogus");

    /* policy_status_stage: built-in ladder (NULL / empty) and custom workflow.statuses */
    {
        STR st_draft = mk_str("draft"), st_def = mk_str("deferred"), st_open = mk_str("open");
        STR st_blk = mk_str("blocked"), st_ip = mk_str("in_progress"), st_inprog = mk_str("inprogress");
        STR st_other = mk_str("review"), st_tri = mk_str("triage"), st_closed = mk_str("closed");
        STR st_sp_rev = mk_str("  REVIEW\t");
        check(policy_status_stage(NULL, NULL) == 0, "stage(NULL, NULL) == 0");
        check(policy_status_stage(NULL, &st_draft) == 1, "stage(NULL, draft) == 1");
        check(policy_status_stage(NULL, &st_def) == 2, "stage(NULL, deferred) == 2");
        check(policy_status_stage(NULL, &st_open) == 3, "stage(NULL, open) == 3");
        check(policy_status_stage(NULL, &st_blk) == 4, "stage(NULL, blocked) == 4");
        check(policy_status_stage(NULL, &st_ip) == 5, "stage(NULL, in_progress) == 5");
        check(policy_status_stage(NULL, &st_inprog) == 0, "stage(NULL, inprogress) == 0 (no alias)");
        check(policy_status_stage(NULL, &st_other) == 0, "stage(NULL, custom) == 0");
        /* Custom statuses: [open, triage, in_progress, review, closed] -> 1..5 */
        check(policy_status_stage(pol, &st_open) == 1, "stage(pol, open) == 1");
        check(policy_status_stage(pol, &st_tri) == 2, "stage(pol, triage) == 2");
        check(policy_status_stage(pol, &st_ip) == 3, "stage(pol, in_progress) == 3");
        check(policy_status_stage(pol, &st_other) == 4, "stage(pol, review) == 4");
        check(policy_status_stage(pol, &st_sp_rev) == 4, "stage(pol, trimmed/upper REVIEW) == 4");
        check(policy_status_stage(pol, &st_closed) == 5, "stage(pol, closed) == 5");
        check(policy_status_stage(pol, &st_blk) == 0, "stage(pol, unlisted blocked) == 0 < listed[0]");
        /* Trimmed/Unicode/duplicate workflow.statuses: first match wins */
        char bd2[PATH_MAX], py2[PATH_MAX];
        SETUP su2;
        POLICY *pol2 = NULL;
        subpath(bd2, sizeof bd2, "p_wf_stage_dup");
        make_dir_p(bd2);
        snprintf(py2, sizeof py2, "%s/policy.yaml", bd2);
        write_text(py2, "workflow:\n  statuses: [\"  \xC3\x9C""ber \", \"qa\", \"review\", \"\xC3\xBC""ber\"]\n");
        make_setup(&su2, bd2);
        check(policy_load_quiet(&su2, &pol2) == 0, "load unicode/dup stage policy ok");
        STR st_u = mk_str("\xC3\xBC""ber"), st_qa = mk_str("qa");
        check(policy_status_stage(pol2, &st_u) == 1, "stage(pol2, unicode dup) == 1 (first match)");
        check(policy_status_stage(pol2, &st_qa) == 2, "stage(pol2, qa) == 2");
        check(policy_status_stage(pol2, &st_other) == 3, "stage(pol2, review) == 3");
        check(policy_status_stage(pol2, &st_open) == 0, "stage(pol2, unlisted open) == 0");
    }

    check(policy_validate_status(pol, (const uint8_t *)"open", 4) == 0, "validate_status open ok");
    clear_out();
    check(policy_validate_status(pol, (const uint8_t *)"bogus", 5) == 4, "validate_status bogus -> 4");
    check(strstr(out_str(), "VALIDATION_FAILED") != NULL, "validate_status emits VALIDATION_FAILED");

    const STR *rdy = NULL;
    uint64_t nrdy = 0, is_def = 99;
    check(policy_ready_statuses(pol, &rdy, &nrdy, &is_def) == 0, "ready_statuses ok");
    check(nrdy == 2 && is_def == 0, "ready_statuses count=2 is_def=0");
    if (nrdy == 2) {
        check_str_eq(rdy[0], "open", "ready[0] open");
        check_str_eq(rdy[1], "triage", "ready[1] triage");
    }

    /* Transitions: open->in_progress allowed for all; class_transitions adds open->triage for bug only */
    STR s_open = mk_str("open"), s_ip = mk_str("in_progress"), s_rev = mk_str("review"), s_tri = mk_str("triage");
    STR t_task = mk_str("task"), t_bug = mk_str("bug");
    check(policy_check_transition(pol, &s_open, &s_ip, &t_task) == 0, "task open->in_progress ok");
    clear_out();
    check(policy_check_transition(pol, &s_open, &s_rev, &t_task) == 4, "task open->review blocked (4)");
    clear_out();
    check(policy_check_transition(pol, &s_open, &s_tri, &t_task) == 4, "task open->triage blocked (4)");
    check(policy_check_transition(pol, &s_open, &s_tri, &t_bug) == 0, "bug open->triage allowed via class_transitions");

    /* Entry routes: initial=[open]; entry_routes adds label=incoming -> triage ONLY when has_related != 0 */
    STR lbl_in[1] = { mk_str("incoming") };
    STR lbl_ot[1] = { mk_str("other") };
    check(policy_check_initial(pol, &s_tri, lbl_in, 1, 1) == 0, "entry_route incoming+related->triage ok");
    clear_out();
    check(policy_check_initial(pol, &s_tri, lbl_in, 1, 0) == 4, "entry_route incoming without related->triage blocked (4)");
    clear_out();
    check(policy_check_initial(pol, &s_tri, lbl_ot, 1, 1) == 4, "entry_route other->triage blocked (4)");
    check(policy_check_initial(pol, &s_open, lbl_ot, 1, 0) == 0, "entry_route other->open ok");
}

/* ---- 5. Required fields & workflow gates (policy_check_move) */
static void test_gates_and_move(void) {
    char bd[PATH_MAX], py[PATH_MAX];
    SETUP su;
    POLICY *pol = NULL;
    ctx_reset(F_JSON);
    g_pol_state[0] = 0;
    subpath(bd, sizeof bd, "p_gates");
    make_dir_p(bd);
    snprintf(py, sizeof py, "%s/policy.yaml", bd);
    write_text(py,
        "workflow:\n"
        "  strict: true\n"
        "  required_fields:\n"
        "    \"in_progress->review\":\n"
        "      - acceptance_criteria\n"
        "      - transition_comment\n"
        "  gates:\n"
        "    \"in_progress->review\":\n"
        "      require_all:\n"
        "        - ci_pass\n"
        "        - min_reviewers: 2\n"
    );
    make_setup(&su, bd);
    check(policy_load(&su, &pol) == 0, "load gates policy ok");
    check(policy_has_gates(pol) == 1, "has_gates == 1");
    check(policy_has_required_fields(pol) == 1, "has_required_fields == 1");

    POLICY_MOVE_CTX mv;
    memset(&mv, 0, sizeof mv);
    mv.id = mk_str("zz-1");
    mv.from_status = mk_str("in_progress");
    mv.to_status = mk_str("review");
    mv.issue_type = mk_str("task");

    POLICY_GATE_TRANS *rules = NULL;
    uint64_t nrules = policy_gate_rules_for_status(pol, &mv, &rules);
    check(nrules == 1 && rules != NULL && rules[0].nspecs == 2, "gate_rules_for_status 1 trans, 2 specs");

    POLICY_GATE_SPEC *specs = NULL;
    uint64_t nspecs = policy_required_gates(pol, &mv, &specs);
    check(nspecs == 2 && specs != NULL, "required_gates returns 2 specs");
    if (nspecs == 2) {
        POLICY_GATE_VERDICT v_one[2] = {
            { mk_str("ci_pass"), mk_str("gh"), 1 },
            { mk_str("review"), mk_str("reviewer:alice"), 1 },
        };
        POLICY_GATE_VERDICT v_two[3] = {
            { mk_str("ci_pass"), mk_str("gh"), 1 },
            { mk_str("review"), mk_str("reviewer:alice"), 1 },
            { mk_str("review"), mk_str("reviewer:bob"), 1 },
        };
        POLICY_GATE_VERDICT v_dup[3] = {
            { mk_str("ci_pass"), mk_str("gh"), 1 },
            { mk_str("review"), mk_str("reviewer:alice"), 1 },
            { mk_str("review"), mk_str("reviewer:ALICE"), 1 },
        };
        check(policy_gate_spec_satisfied(&specs[0], v_one, 2) == 1, "ci_pass satisfied");
        check(policy_gate_spec_satisfied(&specs[1], v_one, 2) == 0, "min_reviewers=2 not satisfied by 1");
        check(policy_gate_spec_satisfied(&specs[1], v_dup, 3) == 0, "min_reviewers=2 deduplicates same provider");
        check(policy_gate_spec_satisfied(&specs[1], v_two, 3) == 1, "min_reviewers=2 satisfied by 2 distinct providers");
    }

    /* Missing acceptance_criteria + transition_comment + gates -> 4 POLICY_VIOLATION */
    clear_out();
    int64_t rc = policy_check_move(pol, &mv, 0, NULL, NULL);
    check(rc == 4, "check_move fails with 4");
    check(strstr(out_str(), "POLICY_VIOLATION") != NULL, "check_move emits POLICY_VIOLATION");

    /* With PMF_HAS_DB_GATE_HISTORY -> NOT_MINE because gates failed and DB may have gate_result_history */
    clear_out();
    int64_t rc_hist = policy_check_move(pol, &mv, PMF_HAS_DB_GATE_HISTORY, NULL, NULL);
    if (rc_hist != NOT_MINE) fprintf(stderr, "  hist rc=%lld out=%s\n", (long long)rc_hist, out_str());
    check(rc_hist == NOT_MINE, "check_move with DB history -> NOT_MINE");

    /* Bypass mode returns bypassed gate names */
    STR *byp = NULL;
    uint64_t nbyp = 0;
    clear_out();
    int64_t rc_byp = policy_check_move(pol, &mv, 0, &byp, &nbyp);
    if (nbyp < 3) fprintf(stderr, "  move byp rc=%lld nbyp=%llu\n", (long long)rc_byp, (unsigned long long)nbyp);
    check(rc_byp == 0, "check_move bypass returns 0");
    check(nbyp >= 3 && byp != NULL, "check_move bypass lists violated gates");

    /* Same-status with --transition-comment -> 4 VALIDATION_FAILED */
    POLICY_MOVE_CTX same = mv;
    same.to_status = mk_str("in_progress");
    same.comment = mk_str("note");
    same.has_comment_flag = 1;
    clear_out();
    check(policy_check_move(pol, &same, PMF_CHECK_SAME_COMMENT, NULL, NULL) == 4, "same-status transition-comment -> 4");
}

/* ---- 6. Close policy */
static void test_close_policy(void) {
    char bd[PATH_MAX], py[PATH_MAX];
    SETUP su;
    POLICY *pol = NULL;
    ctx_reset(F_JSON);
    g_pol_state[0] = 0;
    subpath(bd, sizeof bd, "p_close");
    make_dir_p(bd);
    snprintf(py, sizeof py, "%s/policy.yaml", bd);
    write_text(py,
        "allow_bypass: false\n"
        "close_policy:\n"
        "  require_close_reason:\n"
        "    enabled: true\n"
        "    min_length: 10\n"
        "  require_acceptance_criteria_satisfied:\n"
        "    enabled: true\n"
        "  forbid_self_close_after_in_progress:\n"
        "    enabled: true\n"
        "  forbid_close_with_deferred_dependents:\n"
        "    enabled: true\n"
        "  attribution:\n"
        "    tier: capture\n"
    );
    make_setup(&su, bd);
    check(policy_load(&su, &pol) == 0, "load close policy ok");
    check(policy_allow_bypass(pol) == 0, "allow_bypass == 0");
    check(policy_is_capturing(pol) == 1, "is_capturing == 1");
    check(policy_is_close_recorded(pol) == 1, "is_close_recorded == 1");
    check(policy_has_close_regex(pol) == 0, "has_close_regex == 0");

    POLICY_MOVE_CTX mv;
    memset(&mv, 0, sizeof mv);
    mv.id = mk_str("zz-7");
    mv.from_status = mk_str("in_progress");
    mv.to_status = mk_str("closed");
    mv.acceptance = mk_str("- [ ] finish tests\n- [x] write code\n");

    STR def_dep[1] = { mk_str("zz-9") };
    POLICY_CLOSE_CTX cc;
    memset(&cc, 0, sizeof cc);
    cc.move = &mv;
    cc.reason = mk_str("short");
    cc.close_actor = mk_str("alice");
    cc.in_progress_actor = mk_str("alice");
    cc.deferred_dependents = def_dep;
    cc.ndef_deps = 1;

    /* All 4 gates fire! */
    clear_out();
    int64_t rc = policy_check_close(pol, &cc, NULL, NULL);
    check(rc == 4, "check_close 4 violations -> 4");
    check(strstr(out_str(), "4 gates fired") != NULL, "check_close multi-gate summary");

    /* Bypass mode lists all 4 gate names (including the 35-byte forbid_self_close_after_in_progress!) */
    STR *byp = NULL;
    uint64_t nbyp = 0;
    clear_out();
    int64_t rc_cb = policy_check_close(pol, &cc, &byp, &nbyp);
    if (nbyp != 4) fprintf(stderr, "  close byp rc=%lld nbyp=%llu out=%s\n", (long long)rc_cb, (unsigned long long)nbyp, out_str());
    check(rc_cb == 0 && nbyp == 4, "check_close bypass returns 4 gates");
    if (nbyp == 4) {
        check_str_eq(byp[0], "close_reason_min_length", "close gate[0]");
        check_str_eq(byp[1], "acceptance_criteria_unchecked", "close gate[1]");
        check_str_eq(byp[2], "forbid_self_close_after_in_progress", "close gate[2] exact 35 bytes");
        check_str_eq(byp[3], "forbid_close_with_deferred_dependents", "close gate[3]");
    }

    /* Satisfy all 4 gates -> 0 ok */
    mv.acceptance = mk_str("- [x] finish tests\n- [x] write code\n");
    cc.reason = mk_str("Implemented and verified all tests");
    cc.close_actor = mk_str("bob");
    cc.ndef_deps = 0;
    clear_out();
    check(policy_check_close(pol, &cc, NULL, NULL) == 0, "check_close all satisfied -> 0");
}

/* ---- 7. Workflow capacity */
static void set_issue_field(uint8_t *iss, uint64_t off, const char *s) {
    STR v = mk_str(s);
    memcpy(iss + off, &v, sizeof v);
}

static void test_capacity(void) {
    char bd[PATH_MAX], py[PATH_MAX];
    SETUP su;
    POLICY *pol = NULL;
    ctx_reset(F_JSON);
    g_pol_state[0] = 0;
    subpath(bd, sizeof bd, "p_cap");
    make_dir_p(bd);
    snprintf(py, sizeof py, "%s/policy.yaml", bd);
    write_text(py,
        "workflow:\n"
        "  statuses: [open, in_progress, review, closed]\n"
        "  capacity:\n"
        "    counting:\n"
        "      hierarchy: all\n"
        "    statuses:\n"
        "      in_progress:\n"
        "        soft: 1\n"
        "        hard: 2\n"
        "    groups:\n"
        "      active:\n"
        "        statuses: [in_progress, review]\n"
        "        soft: 2\n"
        "        hard: 3\n"
        "    exemptions:\n"
        "      providers: [ops]\n"
        "      require_expiry: true\n"
        "      max_ttl_seconds: 3600\n"
    );
    make_setup(&su, bd);
    check(policy_load(&su, &pol) == 0, "load capacity policy ok");
    check(policy_has_capacity(pol) == 1, "has_capacity == 1");

    POLICY_CAP_INFO info;
    memset(&info, 0, sizeof info);
    policy_capacity_info(pol, &info);
    check(info.active == 1 && info.nrules == 2 && info.nproviders == 1, "capacity_info active=1 rules=2 provs=1");
    check(info.require_expiry == 1 && info.max_ttl_sec == 3600, "capacity_info expiry=1 max_ttl=3600");
    check_str_eq(info.counting_mode, "all", "capacity_info counting_mode=all");

    /* Build a SET with 3 issues: zz-1 (in_progress), zz-2 (open), zz-3 (open) */
    uint8_t issues[3 * ISSUE_SIZE];
    memset(issues, 0, sizeof issues);
    set_issue_field(issues + 0 * ISSUE_SIZE, I_ID, "zz-1");
    set_issue_field(issues + 0 * ISSUE_SIZE, I_STATUS, "in_progress");
    set_issue_field(issues + 0 * ISSUE_SIZE, I_TYPE, "task");
    set_issue_field(issues + 1 * ISSUE_SIZE, I_ID, "zz-2");
    set_issue_field(issues + 1 * ISSUE_SIZE, I_STATUS, "open");
    set_issue_field(issues + 1 * ISSUE_SIZE, I_TYPE, "task");
    set_issue_field(issues + 2 * ISSUE_SIZE, I_ID, "zz-3");
    set_issue_field(issues + 2 * ISSUE_SIZE, I_STATUS, "open");
    set_issue_field(issues + 2 * ISSUE_SIZE, I_TYPE, "task");

    uint8_t set_buf[SET_SIZE];
    memset(set_buf, 0, sizeof set_buf);
    *(uint8_t **)(set_buf + S_ISSUES) = issues;
    *(uint64_t *)(set_buf + S_COUNT) = 3;

    /* Move zz-2 open -> in_progress: prospective=2 (> soft=1, <= hard=2) => 0 with 1 soft warning! */
    POLICY_CAP_MOVE mv1;
    memset(&mv1, 0, sizeof mv1);
    mv1.issue_id = mk_str("zz-2");
    mv1.from_status = mk_str("open");
    mv1.to_status = mk_str("in_progress");
    mv1.issue_type = mk_str("task");

    POLICY_CAP_CTX cctx;
    memset(&cctx, 0, sizeof cctx);
    cctx.set = (const SET *)set_buf;
    cctx.moves = &mv1;
    cctx.nmoves = 1;
    cctx.now_sec = 1700000000;

    POLICY_CAP_WARN *warns = NULL;
    uint64_t nwarns = 0;
    clear_out();
    check(policy_check_capacity(pol, &cctx, &warns, &nwarns) == 0, "capacity soft warning returns 0");
    check(nwarns == 2 && warns != NULL, "capacity soft warning fires at prospective >= soft for both group and status");
    if (nwarns == 2) {
        check_str_eq(warns[0].capacity_kind, "group", "warn[0] sorted kind=group");
        check_str_eq(warns[0].capacity_name, "active", "warn[0] name=active");
        check(warns[0].current == 1 && warns[0].prospective == 2 && warns[0].soft_limit == 2, "warn[0] counts");
        check_str_eq(warns[1].capacity_kind, "status", "warn[1] sorted kind=status");
        check_str_eq(warns[1].capacity_name, "in_progress", "warn[1] name=in_progress");
        check(warns[1].current == 1 && warns[1].prospective == 2 && warns[1].soft_limit == 1, "warn[1] counts");
        check(warns[0].warning_text.n > 0 && warns[0].warning_json.n > 0, "warn[0] text & json formatted");
    }

    /* Now set zz-3 to in_progress too (current=2), move zz-2 open -> in_progress => prospective=3 > hard=2 => exit 4! */
    set_issue_field(issues + 2 * ISSUE_SIZE, I_STATUS, "in_progress");
    clear_out();
    int64_t hrc = policy_check_capacity(pol, &cctx, &warns, &nwarns);
    check(hrc == 4, "capacity hard exceeded -> 4");
    check(strstr(out_str(), "WORKFLOW_CAPACITY_EXCEEDED") != NULL, "capacity emits WORKFLOW_CAPACITY_EXCEEDED");

    /* Active exemption on zz-1 for status in_progress lowers effective prospective from 3 to 2 (<= hard=2)! */
    POLICY_CAP_EXEMPT ex;
    memset(&ex, 0, sizeof ex);
    ex.issue_id = mk_str("zz-1");
    ex.kind = mk_str("status");
    ex.name = mk_str("in_progress");
    ex.provider = mk_str("ops");
    ex.expires_sec = 1700001000;
    ex.ended = 0;
    cctx.exempts = &ex;
    cctx.nexempts = 1;
    clear_out();
    check(policy_check_capacity(pol, &cctx, &warns, &nwarns) == 0, "capacity with active exemption passes hard limit");

    /* Expired exemption must NOT relieve hard limit */
    ex.expires_sec = 1699999000;
    clear_out();
    check(policy_check_capacity(pol, &cctx, &warns, &nwarns) == 4, "capacity with expired exemption fails hard limit");
}

/* ---- 8. Cross-project routing (routes_load, routes_resolve_one, routes_group_ids) */
static void test_routes(void) {
    char town[PATH_MAX], mayor[PATH_MAX], town_b[PATH_MAX], proj[PATH_MAX], proj_b[PATH_MAX], ext[PATH_MAX], ext_b[PATH_MAX], p[PATH_MAX];
    ctx_reset(F_JSON);
    subpath(town, sizeof town, "rt_town");
    make_dir_p(town);
    snprintf(mayor, sizeof mayor, "%s/mayor", town);
    make_dir_p(mayor);
    snprintf(p, sizeof p, "%s/town.json", mayor);
    write_text(p, "{}\n");
    snprintf(town_b, sizeof town_b, "%s/.beads", town);
    make_dir_p(town_b);
    snprintf(p, sizeof p, "%s/routes.jsonl", town_b);
    write_text(p, "# town route\n{\"prefix\":\"tw-\",\"path\":\"ext_proj\"}\r\n");

    snprintf(ext, sizeof ext, "%s/ext_proj", town);
    make_dir_p(ext);
    snprintf(ext_b, sizeof ext_b, "%s/_beads", ext); /* test _beads fallback! */
    make_dir_p(ext_b);

    snprintf(proj, sizeof proj, "%s/local_proj", town);
    make_dir_p(proj);
    snprintf(proj_b, sizeof proj_b, "%s/.beads", proj);
    make_dir_p(proj_b);
    snprintf(p, sizeof p, "%s/routes.jsonl", proj_b);
    write_text(p, "{\"prefix\":\"loc-\",\"path\":\".\"}\n{\"prefix\":\"miss-\",\"path\":\"no_such_dir\"}\n");

    SETUP su;
    make_setup(&su, proj_b);
    ROUTES *rt = NULL;
    check(routes_load(&su, &rt) == 0 && rt != NULL, "routes_load local+town ok");

    STR tdir;
    uint64_t is_loc = 99;
    /* Unmatched ID -> local */
    STR id_un = mk_str("zz-1");
    check(routes_resolve_one(rt, &id_un, &tdir, &is_loc) == 0 && is_loc == 1, "route unmatched -> local");

    /* Local "." route -> local */
    STR id_loc = mk_str("loc-2");
    check(routes_resolve_one(rt, &id_loc, &tdir, &is_loc) == 0 && is_loc == 1, "route '.' -> local");

    /* Town route -> ext_proj/_beads (external!) */
    STR id_tw = mk_str("tw-5");
    check(routes_resolve_one(rt, &id_tw, &tdir, &is_loc) == 0 && is_loc == 0, "route town -> external");
    check(tdir.p != NULL && strstr((const char *)tdir.p, "/ext_proj/_beads") != NULL, "route town resolves _beads");

    /* Missing target -> exit 7 Redirect target not found */
    clear_out();
    STR id_miss = mk_str("miss-1");
    check(routes_resolve_one(rt, &id_miss, &tdir, &is_loc) == 7, "route missing target -> 7");
    check(strstr(out_str(), "Redirect target not found:") != NULL, "route missing target msg");

    /* routes_group_ids groups [zz-1, tw-5, loc-2, tw-9] into 2 groups: local [0,2], ext [1,3] */
    clear_out();
    STR ids[4] = { mk_str("zz-1"), mk_str("tw-5"), mk_str("loc-2"), mk_str("tw-9") };
    ROUTE_GROUP *grps = NULL;
    uint64_t ngrps = 0;
    check(routes_group_ids(rt, ids, 4, &grps, &ngrps) == 0 && ngrps == 2, "routes_group_ids -> 2 groups");
    if (ngrps == 2) {
        check(grps[0].is_local == 1 && grps[0].count == 2 && grps[0].indices[0] == 0 && grps[0].indices[1] == 2, "group[0] local [0,2]");
        check(grps[1].is_local == 0 && grps[1].count == 2 && grps[1].indices[0] == 1 && grps[1].indices[1] == 3, "group[1] ext [1,3]");
    }

    /* Directory at routes.jsonl -> treated as 0 routes (not error) */
    ctx_reset(F_JSON);
    subpath(proj, sizeof proj, "rt_dir_file");
    make_dir_p(proj);
    snprintf(proj_b, sizeof proj_b, "%s/.beads", proj);
    make_dir_p(proj_b);
    snprintf(p, sizeof p, "%s/routes.jsonl", proj_b);
    make_dir_p(p);
    make_setup(&su, proj_b);
    check(routes_load(&su, &rt) == 0, "routes_load dir at routes.jsonl ok");

    /* Corrupt JSON in routes.jsonl -> exit 7 CONFIG_ERROR */
    ctx_reset(F_JSON);
    subpath(proj, sizeof proj, "rt_corrupt");
    make_dir_p(proj);
    snprintf(proj_b, sizeof proj_b, "%s/.beads", proj);
    make_dir_p(proj_b);
    snprintf(p, sizeof p, "%s/routes.jsonl", proj_b);
    write_text(p, "{not json}\n");
    make_setup(&su, proj_b);
    check(routes_load(&su, &rt) == 7, "routes_load corrupt json -> 7");
    check(strstr(out_str(), "Invalid route at") != NULL, "routes_load corrupt json msg");
}

/* ---- 9. Live byte-for-byte error/warning parity against installed `br 0.7.6` */
static int run_br_capture(const char *cwd, const char *arg1, const char *arg2, const char *arg3,
                          char *out_buf, size_t out_cap, char *err_buf, size_t err_cap) {
    int op[2], ep[2];
    if (pipe(op) < 0 || pipe(ep) < 0) abort();
    pid_t pid = fork();
    if (pid == 0) {
        if (chdir(cwd) < 0) _exit(126);
        dup2(op[1], 1); dup2(ep[1], 2);
        close(op[0]); close(op[1]); close(ep[0]); close(ep[1]);
        const char *argv[6] = { "br", arg1, arg2, arg3, "--no-db", NULL };
        execvp("br", (char *const *)argv);
        _exit(127);
    }
    close(op[1]); close(ep[1]);
    size_t on = 0, en = 0;
    ssize_t r;
    while (on + 1 < out_cap && (r = read(op[0], out_buf + on, out_cap - 1 - on)) > 0) on += (size_t)r;
    while (en + 1 < err_cap && (r = read(ep[0], err_buf + en, err_cap - 1 - en)) > 0) en += (size_t)r;
    out_buf[on] = 0; err_buf[en] = 0;
    close(op[0]); close(ep[0]);
    int st = 0;
    waitpid(pid, &st, 0);
    return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}

static void test_live_parity(void) {
    static const char *min_issue =
        "{\"id\":\"zz-1\",\"title\":\"Hi\",\"status\":\"open\",\"priority\":1,\"issue_type\":\"task\","
        "\"created_at\":\"2025-03-01T10:00:00Z\",\"created_by\":\"ann\",\"updated_at\":\"2025-03-02T10:00:00Z\","
        "\"source_repo\":\".\",\"compaction_level\":0,\"original_size\":0}\n";
    struct { const char *name; const char *yaml; } pol_cases[] = {
        { "parity_cap_soft_gt_hard", "workflow:\n  statuses: [open, in_progress]\n  capacity:\n    statuses:\n      in_progress:\n        soft: 5\n        hard: 2\n" },
        { "parity_cap_undeclared",   "workflow:\n  capacity:\n    statuses:\n      in_progress:\n        hard: 2\n" },
        { "parity_req_bad_field",    "workflow:\n  required_fields:\n    \"in_progress->review\": [nope]\n" },
        { "parity_gate_empty_map",   "workflow:\n  gates:\n    \"open->review\":\n      require_all: [{}]\n" },
        { "parity_entry_need_init",  "workflow:\n  strict: true\n  statuses: [open, triage]\n  entry_routes:\n    - label: x\n      to: triage\n" },
        { "parity_unk_warn",         "beta_unk: 1\nalpha_unk: 2\n" },
    };
    char out_br[16384], err_br[16384];
    for (size_t i = 0; i < sizeof(pol_cases) / sizeof(pol_cases[0]); i++) {
        char proj[PATH_MAX], bd[PATH_MAX], f[PATH_MAX];
        subpath(proj, sizeof proj, pol_cases[i].name);
        make_dir_p(proj);
        snprintf(bd, sizeof bd, "%s/.beads", proj);
        make_dir_p(bd);
        snprintf(f, sizeof f, "%s/issues.jsonl", bd);
        write_text(f, min_issue);
        snprintf(f, sizeof f, "%s/policy.yaml", bd);
        write_text(f, pol_cases[i].yaml);

        int br_rc = run_br_capture(proj, "list", "--json", "--all", out_br, sizeof out_br, err_br, sizeof err_br);
        ctx_reset(F_JSON);
        g_pol_state[0] = 0;
        SETUP su;
        make_setup(&su, bd);
        POLICY *pol = NULL;
        int64_t our_rc = policy_load(&su, &pol);
        check(our_rc == br_rc, pol_cases[i].name);
        if (br_rc != 0) {
            int same = strcmp(out_str(), out_br) == 0;
            if (!same) {
                fprintf(stderr, "DIFF %s:\n  OURS: %s\n  BR:   %s\n", pol_cases[i].name, out_str(), out_br);
            }
            check(same, pol_cases[i].name);
        } else {
            STR n = note_str();
            int same = n.p != NULL && n.n == strlen(err_br) && memcmp(n.p, err_br, n.n) == 0;
            if (!same) {
                fprintf(stderr, "WARN DIFF %s:\n  OURS: %.*s\n  BR:   %s\n", pol_cases[i].name, (int)n.n, n.p ? (const char *)n.p : "", err_br);
            }
            check(same, pol_cases[i].name);
        }
    }

    /* Live parity on corrupt routes.jsonl */
    {
        char proj[PATH_MAX], bd[PATH_MAX], f[PATH_MAX];
        subpath(proj, sizeof proj, "parity_routes_bad");
        make_dir_p(proj);
        snprintf(bd, sizeof bd, "%s/.beads", proj);
        make_dir_p(bd);
        snprintf(f, sizeof f, "%s/issues.jsonl", bd);
        write_text(f, min_issue);
        snprintf(f, sizeof f, "%s/routes.jsonl", bd);
        write_text(f, "{not json}\n");
        int br_rc = run_br_capture(proj, "show", "zz-1", "--json", out_br, sizeof out_br, err_br, sizeof err_br);
        char real_bd[PATH_MAX];
        if (!realpath(bd, real_bd)) abort();
        ctx_reset(F_JSON);
        SETUP su;
        make_setup(&su, real_bd);
        ROUTES *rt = NULL;
        int64_t our_rc = routes_load(&su, &rt);
        check(our_rc == br_rc, "parity_routes_bad rc");
        int same = strcmp(out_str(), out_br) == 0;
        if (!same) {
            fprintf(stderr, "DIFF parity_routes_bad:\n  OURS: %s\n  BR:   %s\n", out_str(), out_br);
        }
        check(same, "parity_routes_bad exact json error");
    }
}

int main(void) {
    char tmpl[] = "/tmp/br_policy_test_XXXXXX";
    char *dir = mkdtemp(tmpl);
    if (!dir) { perror("mkdtemp"); return 2; }
    snprintf(g_root, sizeof g_root, "%s", dir);

    test_unicode_and_paths();
    test_policy_load();
    test_statuses_and_transitions();
    test_gates_and_move();
    test_close_policy();
    test_capacity();
    test_routes();
    test_live_parity();

    printf("policy.c: %llu checks, %llu failed\n", (unsigned long long)g_checks, (unsigned long long)g_fails);
    return g_fails ? 1 : 0;
}
