/* br/test/export.c: tests for export.S (export_line, export_file) with guard pages and tracker round-trip checks.
 * Usage:
 *   export_test [--bench] [TRACKER.jsonl ...]
 * Without arguments, runs all unit tests (fields, escapes, dates, closed_at, sorting, export_file modes, error rejections, guard pages).
 * With TRACKER.jsonl paths, reads each line through jsonl_read -> export_line and reports exact byte matches,
 * idempotence (2nd pass), differences (categorized), and export_file in-place round-trips.
 * With --bench, runs a 10,000-issue single-change export_file benchmark.
 */
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include "../include/api.h"

/* Runtime stand-in matching rt.S's g_ctx layout */
uint8_t g_ctx[CTX_SIZE] __attribute__((aligned(64)));
static uint8_t *g_arena;
static uint64_t g_arena_cur;
static uint64_t g_arena_cap;

static void rt_setup(void) {
    g_arena_cap = 256ULL * 1024 * 1024;
    g_arena = mmap(NULL, g_arena_cap, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (g_arena == MAP_FAILED) { perror("mmap arena"); exit(2); }
    g_arena_cur = 0;

    uint64_t out_cap = 32ULL * 1024 * 1024;
    uint8_t *out_buf = mmap(NULL, out_cap, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (out_buf == MAP_FAILED) { perror("mmap out"); exit(2); }
    *(uint8_t **)(g_ctx + CTX_OUT_PTR) = out_buf;
    *(uint64_t *)(g_ctx + CTX_OUT_LEN) = 0;
    *(uint64_t *)(g_ctx + CTX_OUT_CAP) = out_cap;
}

static void arena_reset(void) { g_arena_cur = 0; }
static uint8_t *out_ptr(void) { return *(uint8_t **)(g_ctx + CTX_OUT_PTR); }
static uint64_t out_len(void) { return *(uint64_t *)(g_ctx + CTX_OUT_LEN); }
static void out_reset(void) { *(uint64_t *)(g_ctx + CTX_OUT_LEN) = 0; }

void *arena_alloc(uint64_t size) {
    uint64_t n = (size + 15ULL) & ~15ULL;
    if (g_arena_cur + n > g_arena_cap) {
        fprintf(stderr, "test arena exhausted\n");
        abort();
    }
    void *p = g_arena + g_arena_cur;
    memset(p, 0, n);
    g_arena_cur += n;
    return p;
}

void out_bytes(const void *p, uint64_t n) {
    uint8_t *base = *(uint8_t **)(g_ctx + CTX_OUT_PTR);
    uint64_t len = *(uint64_t *)(g_ctx + CTX_OUT_LEN);
    uint64_t cap = *(uint64_t *)(g_ctx + CTX_OUT_CAP);
    if (len + n > cap) {
        fprintf(stderr, "test out exhausted\n");
        abort();
    }
    if (n) memcpy(base + len, p, n);
    *(uint64_t *)(g_ctx + CTX_OUT_LEN) = len + n;
}

/* Raw byte accessors for ISSUE, DEP, COMMENT, SET */
static inline void set_str(uint8_t *base, uint64_t off, const char *s) {
    STR v = { (const uint8_t *)s, s ? (uint64_t)strlen(s) : 0 };
    memcpy(base + off, &v, sizeof(v));
}
static inline void set_u32(uint8_t *base, uint64_t off, uint32_t v) { memcpy(base + off, &v, 4); }
static inline void set_i64(uint8_t *base, uint64_t off, int64_t v) { memcpy(base + off, &v, 8); }
static inline void set_u64(uint8_t *base, uint64_t off, uint64_t v) { memcpy(base + off, &v, 8); }
static inline void set_ptr(uint8_t *base, uint64_t off, const void *p) { memcpy(base + off, &p, 8); }

static uint8_t *guard_copy(const uint8_t *src, uint64_t n, uint8_t **map_base, size_t *map_len) {
    size_t ps = (size_t)sysconf(_SC_PAGESIZE);
    size_t data_pages = (n + ps - 1) / ps;
    if (data_pages == 0) data_pages = 1;
    size_t total = (data_pages + 1) * ps;
    uint8_t *m = mmap(NULL, total, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (m == MAP_FAILED) { perror("mmap guard"); exit(2); }
    uint8_t *edge = m + data_pages * ps;
    if (mprotect(edge, ps, PROT_NONE) != 0) { perror("mprotect"); exit(2); }
    uint8_t *dst = edge - n;
    if (n) memcpy(dst, src, n);
    *map_base = m;
    *map_len = total;
    return dst;
}

static int g_fails = 0;
static int g_checks = 0;

static void check_eq(const char *name, const uint8_t *got, uint64_t got_n, const char *want) {
    g_checks++;
    uint64_t want_n = (uint64_t)strlen(want);
    if (got_n != want_n || (want_n && memcmp(got, want, want_n) != 0)) {
        g_fails++;
        fprintf(stderr, "FAIL %s:\n  want (%llu): %.*s\n  got  (%llu): %.*s\n",
                name,
                (unsigned long long)want_n, (int)want_n, want,
                (unsigned long long)got_n, (int)got_n, (const char *)got);
    }
}

static void check_rc(const char *name, int64_t got, int64_t want) {
    g_checks++;
    if (got != want) {
        g_fails++;
        fprintf(stderr, "FAIL %s: want rc=%lld, got rc=%lld\n", name, (long long)want, (long long)got);
    }
}

static void make_minimal_issue(uint8_t *iss, const char *id, const char *title) {
    memset(iss, 0, ISSUE_SIZE);
    set_str(iss, I_ID, id);
    set_str(iss, I_TITLE, title);
    set_str(iss, I_STATUS, "open");
    set_u32(iss, I_PRIORITY, 2);
    set_str(iss, I_TYPE, "task");
    set_str(iss, I_CREATED_AT, "2026-01-02T03:04:05Z");
    set_str(iss, I_UPDATED_AT, "2026-01-02T03:04:05Z");
}

static void test_export_line_unit(void) {
    uint8_t iss[ISSUE_SIZE];

    /* 1. Minimal issue */
    arena_reset(); out_reset();
    make_minimal_issue(iss, "a-1", "A-1");
    check_rc("minimal rc", export_line((const ISSUE *)iss), 0);
    check_eq("minimal", out_ptr(), out_len(),
             "{\"id\":\"a-1\",\"title\":\"A-1\",\"status\":\"open\",\"priority\":2,\"issue_type\":\"task\","
             "\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\","
             "\"source_repo\":\".\",\"compaction_level\":0,\"original_size\":0}");

    /* 2. Full issue with ALL fields, verifying source_repo_path is OMITTED, I_RAW unescaping, dates normalized */
    arena_reset(); out_reset();
    memset(iss, 0, ISSUE_SIZE);
    set_str(iss, I_ID, "a-1");
    set_str(iss, I_TITLE, "First \\\"q\\\" \xc3\xa9");
    set_str(iss, I_DESCRIPTION, "d\\n\\u0001x");
    set_str(iss, I_DESIGN, "de");
    set_str(iss, I_ACCEPTANCE, "- [ ] one\n- [x] two \n");
    set_str(iss, I_PREREQUISITES, "pre");
    set_str(iss, I_NOTES, "n");
    set_str(iss, I_STATUS, "closed");
    set_u32(iss, I_PRIORITY, 1);
    set_str(iss, I_TYPE, "bug");
    set_str(iss, I_ASSIGNEE, "bob");
    set_str(iss, I_OWNER, "o");
    set_i64(iss, I_MINUTES, 30);
    set_u32(iss, I_BITS, IB_MINUTES | IB_PINNED | IB_TERMINAL);
    set_str(iss, I_CREATED_AT, "2026-01-02T03:04:05+00:00");
    set_str(iss, I_CREATED_BY, "me");
    set_str(iss, I_UPDATED_AT, "2026-09-21 14:13:20");
    set_str(iss, I_CLOSED_AT, "2026-02-03T04:04:05+01:00");
    set_str(iss, I_CLOSE_REASON, "why");
    set_str(iss, I_CLOSED_BY_SESSION, "s");
    set_str(iss, I_DUE_AT, "2026-03-01T00:00:00.5Z");
    set_str(iss, I_DEFER_UNTIL, "2026-03-02T00:00:00.000Z");
    set_str(iss, I_EXTERNAL_REF, "X-1");
    set_str(iss, I_SOURCE_SYSTEM, "ss");
    set_str(iss, I_SOURCE_REPO, "r");
    set_str(iss, I_SOURCE_REPO_PATH, "/must/not/be/exported");
    set_str(iss, I_AGENT_CONTEXT, "{}");
    set_str(iss, I_DELETED_AT, "2026-01-02T03:04:05Z");
    set_str(iss, I_DELETED_BY, "db");
    set_str(iss, I_DELETE_REASON, "dr");
    set_str(iss, I_ORIGINAL_TYPE, "ot");
    set_i64(iss, I_COMPACTION, 2);
    set_str(iss, I_COMPACTED_AT, "2026-01-02T03:04:05Z");
    set_str(iss, I_COMPACTED_AT_COMMIT, "c");
    set_i64(iss, I_ORIGINAL_SIZE, 5);
    set_str(iss, I_SENDER, "se");
    /* Mark I_TITLE (idx 1) and I_DESCRIPTION (idx 2) as raw JSON-escaped */
    set_u64(iss, I_RAW, (1ULL << 1) | (1ULL << 2));

    STR lbls[3] = {
        { (const uint8_t *)"z", 1 },
        { (const uint8_t *)"b", 1 },
        { (const uint8_t *)"z", 1 },
    };
    set_ptr(iss, I_LABELS, lbls);
    set_u32(iss, I_NLABELS, 3);

    uint8_t deps[3 * DEP_SIZE];
    memset(deps, 0, sizeof(deps));
    /* dep 0: a-3 related, null created_by/metadata/thread -> defaults import / {} / "" */
    set_str(deps + 0 * DEP_SIZE, D_ISSUE_ID, "a-1");
    set_str(deps + 0 * DEP_SIZE, D_TARGET, "a-3");
    set_str(deps + 0 * DEP_SIZE, D_TYPE, "related");
    set_str(deps + 0 * DEP_SIZE, D_CREATED_AT, "2026-01-02T03:04:05Z");
    /* dep 1: a-2 parent-child, explicit empty created_by "" and blank metadata "  \xc2\xa0 " -> "", "{}", " t " */
    set_str(deps + 1 * DEP_SIZE, D_ISSUE_ID, "a-1");
    set_str(deps + 1 * DEP_SIZE, D_TARGET, "a-2");
    set_str(deps + 1 * DEP_SIZE, D_TYPE, "parent-child");
    set_str(deps + 1 * DEP_SIZE, D_CREATED_AT, "2026-01-02T03:04:05Z");
    set_str(deps + 1 * DEP_SIZE, D_CREATED_BY, "");
    set_str(deps + 1 * DEP_SIZE, D_METADATA, "  \xc2\xa0 ");
    set_str(deps + 1 * DEP_SIZE, D_THREAD, " t ");
    /* dep 2: a-2 blocks, non-blank metadata */
    set_str(deps + 2 * DEP_SIZE, D_ISSUE_ID, "a-1");
    set_str(deps + 2 * DEP_SIZE, D_TARGET, "a-2");
    set_str(deps + 2 * DEP_SIZE, D_TYPE, "blocks");
    set_str(deps + 2 * DEP_SIZE, D_CREATED_AT, "2026-01-02T03:04:05Z");
    set_str(deps + 2 * DEP_SIZE, D_CREATED_BY, "u");
    set_str(deps + 2 * DEP_SIZE, D_METADATA, " {\"a\":1} ");
    set_str(deps + 2 * DEP_SIZE, D_THREAD, "");
    set_ptr(iss, I_DEPS, deps);
    set_u32(iss, I_NDEPS, 3);

    uint8_t cmts[3 * COMMENT_SIZE];
    memset(cmts, 0, sizeof(cmts));
    /* unsorted comments: id 5 late, id 2 early, id 4 same date as 5 but author "a" < "me" */
    set_i64(cmts + 0 * COMMENT_SIZE, C_NUMBER, 5);
    set_str(cmts + 0 * COMMENT_SIZE, C_ISSUE_ID, "a-1");
    set_str(cmts + 0 * COMMENT_SIZE, C_AUTHOR, "me");
    set_str(cmts + 0 * COMMENT_SIZE, C_TEXT, "late");
    set_str(cmts + 0 * COMMENT_SIZE, C_CREATED_AT, "2026-01-05 00:00:00");

    set_i64(cmts + 1 * COMMENT_SIZE, C_NUMBER, 2);
    set_str(cmts + 1 * COMMENT_SIZE, C_ISSUE_ID, "a-1");
    set_str(cmts + 1 * COMMENT_SIZE, C_AUTHOR, "me");
    set_str(cmts + 1 * COMMENT_SIZE, C_TEXT, "early");
    set_str(cmts + 1 * COMMENT_SIZE, C_CREATED_AT, "2026-01-01T00:00:00Z");

    set_i64(cmts + 2 * COMMENT_SIZE, C_NUMBER, 4);
    set_str(cmts + 2 * COMMENT_SIZE, C_ISSUE_ID, "a-1");
    set_str(cmts + 2 * COMMENT_SIZE, C_AUTHOR, "a");
    set_str(cmts + 2 * COMMENT_SIZE, C_TEXT, "hi");
    set_str(cmts + 2 * COMMENT_SIZE, C_CREATED_AT, "2026-01-05T00:00:00Z");

    set_ptr(iss, I_COMMENTS, cmts);
    set_u32(iss, I_NCOMMENTS, 3);

    check_rc("full rc", export_line((const ISSUE *)iss), 0);
    check_eq("full", out_ptr(), out_len(),
             "{\"id\":\"a-1\",\"title\":\"First \\\"q\\\" \xc3\xa9\",\"description\":\"d\\n\\u0001x\","
             "\"design\":\"de\",\"acceptance_criteria\":\"- [ ] one\\n- [x] two \\n\",\"prerequisites\":\"pre\","
             "\"notes\":\"n\",\"status\":\"closed\",\"priority\":1,\"issue_type\":\"bug\","
             "\"assignee\":\"bob\",\"owner\":\"o\",\"estimated_minutes\":30,"
             "\"created_at\":\"2026-01-02T03:04:05Z\",\"created_by\":\"me\",\"updated_at\":\"2026-09-21T14:13:20Z\","
             "\"closed_at\":\"2026-02-03T03:04:05Z\",\"close_reason\":\"why\",\"closed_by_session\":\"s\","
             "\"due_at\":\"2026-03-01T00:00:00.500Z\",\"defer_until\":\"2026-03-02T00:00:00Z\","
             "\"external_ref\":\"X-1\",\"source_system\":\"ss\",\"source_repo\":\"r\",\"agent_context\":\"{}\","
             "\"deleted_at\":\"2026-01-02T03:04:05Z\",\"deleted_by\":\"db\",\"delete_reason\":\"dr\","
             "\"original_type\":\"ot\",\"compaction_level\":2,\"compacted_at\":\"2026-01-02T03:04:05Z\","
             "\"compacted_at_commit\":\"c\",\"original_size\":5,\"sender\":\"se\",\"pinned\":true,"
             "\"labels\":[\"b\",\"z\"],"
             "\"dependencies\":["
               "{\"issue_id\":\"a-1\",\"depends_on_id\":\"a-2\",\"type\":\"blocks\",\"created_at\":\"2026-01-02T03:04:05Z\",\"created_by\":\"u\",\"metadata\":\" {\\\"a\\\":1} \",\"thread_id\":\"\"},"
               "{\"issue_id\":\"a-1\",\"depends_on_id\":\"a-2\",\"type\":\"parent-child\",\"created_at\":\"2026-01-02T03:04:05Z\",\"created_by\":\"\",\"metadata\":\"{}\",\"thread_id\":\" t \"},"
               "{\"issue_id\":\"a-1\",\"depends_on_id\":\"a-3\",\"type\":\"related\",\"created_at\":\"2026-01-02T03:04:05Z\",\"created_by\":\"import\",\"metadata\":\"{}\",\"thread_id\":\"\"}"
             "],"
             "\"comments\":["
               "{\"id\":2,\"issue_id\":\"a-1\",\"author\":\"me\",\"text\":\"early\",\"created_at\":\"2026-01-01T00:00:00Z\"},"
               "{\"id\":4,\"issue_id\":\"a-1\",\"author\":\"a\",\"text\":\"hi\",\"created_at\":\"2026-01-05T00:00:00Z\"},"
               "{\"id\":5,\"issue_id\":\"a-1\",\"author\":\"me\",\"text\":\"late\",\"created_at\":\"2026-01-05T00:00:00Z\"}"
             "]}");

    /* 3. Flags & empty compacted_at_commit & estimated_minutes=0 */
    arena_reset(); out_reset();
    make_minimal_issue(iss, "a-1", "A-1");
    set_u32(iss, I_BITS, IB_MINUTES | IB_TEMPLATE);
    set_i64(iss, I_MINUTES, 0);
    set_str(iss, I_COMPACTED_AT_COMMIT, "");
    check_rc("flags rc", export_line((const ISSUE *)iss), 0);
    check_eq("flags", out_ptr(), out_len(),
             "{\"id\":\"a-1\",\"title\":\"A-1\",\"status\":\"open\",\"priority\":2,\"issue_type\":\"task\","
             "\"estimated_minutes\":0,\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\","
             "\"source_repo\":\".\",\"compaction_level\":0,\"compacted_at_commit\":\"\",\"original_size\":0,\"is_template\":true}");

    /* 3b. Empty custom status "" and empty custom issue_type "" (br allows Custom("")) */
    arena_reset(); out_reset();
    make_minimal_issue(iss, "a-1", "Empty");
    set_str(iss, I_STATUS, "");
    set_str(iss, I_TYPE, "");
    check_rc("empty custom status/type rc", export_line((const ISSUE *)iss), 0);
    check_eq("empty custom status/type", out_ptr(), out_len(),
             "{\"id\":\"a-1\",\"title\":\"Empty\",\"status\":\"\",\"priority\":2,\"issue_type\":\"\","
             "\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\","
             "\"source_repo\":\".\",\"compaction_level\":0,\"original_size\":0}");

    /* 4. closed_at edge cases */
    /* 4a: open issue with stray closed_at -> omitted */
    arena_reset(); out_reset();
    make_minimal_issue(iss, "a-1", "A-1");
    set_str(iss, I_CLOSED_AT, "2026-01-03T00:00:00Z");
    check_rc("open stray closed_at rc", export_line((const ISSUE *)iss), 0);
    check_eq("open stray closed_at", out_ptr(), out_len(),
             "{\"id\":\"a-1\",\"title\":\"A-1\",\"status\":\"open\",\"priority\":2,\"issue_type\":\"task\","
             "\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\","
             "\"source_repo\":\".\",\"compaction_level\":0,\"original_size\":0}");

    /* 4b: closed issue without closed_at -> uses updated_at */
    arena_reset(); out_reset();
    make_minimal_issue(iss, "a-1", "A-1");
    set_str(iss, I_STATUS, "closed");
    set_str(iss, I_UPDATED_AT, "2026-05-06T07:08:09Z");
    check_rc("closed fallback rc", export_line((const ISSUE *)iss), 0);
    check_eq("closed fallback", out_ptr(), out_len(),
             "{\"id\":\"a-1\",\"title\":\"A-1\",\"status\":\"closed\",\"priority\":2,\"issue_type\":\"task\","
             "\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-05-06T07:08:09Z\","
             "\"closed_at\":\"2026-05-06T07:08:09Z\",\"source_repo\":\".\",\"compaction_level\":0,\"original_size\":0}");

    /* 4c: soft-deleted tombstone (I_LINE == 0, no closed_at) -> closed_at omitted (matches dbmade_delete_soft_json) */
    arena_reset(); out_reset();
    make_minimal_issue(iss, "a-1", "A-1");
    set_str(iss, I_STATUS, "tombstone");
    set_str(iss, I_DELETED_AT, "2026-09-21T14:13:20Z");
    set_str(iss, I_DELETED_BY, "unknown");
    set_str(iss, I_DELETE_REASON, "delete");
    set_str(iss, I_ORIGINAL_TYPE, "task");
    set_str(iss, I_UPDATED_AT, "2026-09-21T14:13:20Z");
    set_u32(iss, I_LINE, 0);
    check_rc("tomb delete rc", export_line((const ISSUE *)iss), 0);
    check_eq("tomb delete", out_ptr(), out_len(),
             "{\"id\":\"a-1\",\"title\":\"A-1\",\"status\":\"tombstone\",\"priority\":2,\"issue_type\":\"task\","
             "\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-09-21T14:13:20Z\","
             "\"source_repo\":\".\",\"deleted_at\":\"2026-09-21T14:13:20Z\",\"deleted_by\":\"unknown\","
             "\"delete_reason\":\"delete\",\"original_type\":\"task\",\"compaction_level\":0,\"original_size\":0}");

    /* 4d: imported tombstone (I_LINE > 0, no closed_at) -> closed_at = updated_at */
    arena_reset(); out_reset();
    set_u32(iss, I_LINE, 1);
    check_rc("tomb jsonl rc", export_line((const ISSUE *)iss), 0);
    check_eq("tomb jsonl", out_ptr(), out_len(),
             "{\"id\":\"a-1\",\"title\":\"A-1\",\"status\":\"tombstone\",\"priority\":2,\"issue_type\":\"task\","
             "\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-09-21T14:13:20Z\","
             "\"closed_at\":\"2026-09-21T14:13:20Z\",\"source_repo\":\".\",\"deleted_at\":\"2026-09-21T14:13:20Z\","
             "\"deleted_by\":\"unknown\",\"delete_reason\":\"delete\",\"original_type\":\"task\","
             "\"compaction_level\":0,\"original_size\":0}");

    /* 5. Wisp rejection leaves out_len unchanged */
    arena_reset(); out_reset();
    out_bytes("keep", 4);
    make_minimal_issue(iss, "a-wisp-1", "Wisp");
    check_rc("wisp id rc", export_line((const ISSUE *)iss), NOT_MINE);
    check_eq("wisp id clean out", out_ptr(), out_len(), "keep");

    make_minimal_issue(iss, "a-1", "Eph");
    set_u32(iss, I_BITS, IB_WISP);
    check_rc("wisp bit rc", export_line((const ISSUE *)iss), NOT_MINE);
    check_eq("wisp bit clean out", out_ptr(), out_len(), "keep");

    /* 6. Bad date rolls back out_len cleanly */
    make_minimal_issue(iss, "a-1", "BadDate");
    set_str(iss, I_DUE_AT, "not-a-date");
    check_rc("bad date rc", export_line((const ISSUE *)iss), NOT_MINE);
    check_eq("bad date clean out", out_ptr(), out_len(), "keep");
}

static void test_export_file_unit(void) {
    uint8_t iss1[ISSUE_SIZE], iss2[ISSUE_SIZE];
    STR out;

    /* 1. In-place replacement: preserves unsorted order, strips \r, drops blank lines, keeps unchanged wisp verbatim */
    arena_reset(); out_reset();
    const char *old1_s =
        "\r\n"
        "{\"id\":\"b-2\",\"title\":\"B-2\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\"}\r\n"
        "   \t\xc2\xa0  \n"
        "{\"id\":\"a-0-wisp-q\",\"title\":\"W\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\"}\n"
        "{\"id\":\"a-1\",\"title\":\"OLD\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\"}\r\r";
    uint8_t *mb = NULL; size_t ml = 0;
    uint8_t *gp = guard_copy((const uint8_t *)old1_s, (uint64_t)strlen(old1_s), &mb, &ml);
    STR old1 = { gp, (uint64_t)strlen(old1_s) };
    make_minimal_issue(iss1, "a-1", "NEW");
    const ISSUE *ch1[1] = { (const ISSUE *)iss1 };
    check_rc("ef inplace rc", export_file(&old1, ch1, 1, &out), 0);
    check_eq("ef inplace", out.p, out.n,
             "{\"id\":\"b-2\",\"title\":\"B-2\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\"}\n"
             "{\"id\":\"a-0-wisp-q\",\"title\":\"W\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\"}\n"
             "{\"id\":\"a-1\",\"title\":\"NEW\",\"status\":\"open\",\"priority\":2,\"issue_type\":\"task\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\",\"source_repo\":\".\",\"compaction_level\":0,\"original_size\":0}\n");
    munmap(mb, ml);

    /* 2. New issue inserted -> sorted by id as bytes (GitHub #404) */
    arena_reset(); out_reset();
    const char *old2_s =
        "{\"id\":\"b-2\",\"title\":\"B-2\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\"}\n"
        "{\"id\":\"a-1\",\"title\":\"A-1\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\"}\n";
    STR old2 = { (const uint8_t *)old2_s, (uint64_t)strlen(old2_s) };
    make_minimal_issue(iss1, "a-2", "NEW2");
    const ISSUE *ch2[1] = { (const ISSUE *)iss1 };
    check_rc("ef new sorted rc", export_file(&old2, ch2, 1, &out), 0);
    check_eq("ef new sorted", out.p, out.n,
             "{\"id\":\"a-1\",\"title\":\"A-1\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\"}\n"
             "{\"id\":\"a-2\",\"title\":\"NEW2\",\"status\":\"open\",\"priority\":2,\"issue_type\":\"task\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\",\"source_repo\":\".\",\"compaction_level\":0,\"original_size\":0}\n"
             "{\"id\":\"b-2\",\"title\":\"B-2\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\"}\n");

    /* 3. Non-wisp tombstone in old -> sorted by id as bytes (S12.7) */
    arena_reset(); out_reset();
    const char *old3_s =
        "{\"id\":\"b-2\",\"title\":\"B-2\",\"status\":\"tombstone\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\"}\n"
        "{\"id\":\"a-1\",\"title\":\"A-1\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\"}\n";
    STR old3 = { (const uint8_t *)old3_s, (uint64_t)strlen(old3_s) };
    make_minimal_issue(iss1, "a-1", "UPD");
    const ISSUE *ch3[1] = { (const ISSUE *)iss1 };
    check_rc("ef tomb sorted rc", export_file(&old3, ch3, 1, &out), 0);
    check_eq("ef tomb sorted", out.p, out.n,
             "{\"id\":\"a-1\",\"title\":\"UPD\",\"status\":\"open\",\"priority\":2,\"issue_type\":\"task\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\",\"source_repo\":\".\",\"compaction_level\":0,\"original_size\":0}\n"
             "{\"id\":\"b-2\",\"title\":\"B-2\",\"status\":\"tombstone\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\"}\n");

    /* 4. Wisp tombstone in old -> does NOT force sort! */
    arena_reset(); out_reset();
    const char *old4_s =
        "{\"id\":\"b-2\",\"title\":\"B-2\",\"status\":\"tombstone\",\"ephemeral\":true,\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\"}\n"
        "{\"id\":\"a-1\",\"title\":\"A-1\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\"}\n";
    STR old4 = { (const uint8_t *)old4_s, (uint64_t)strlen(old4_s) };
    make_minimal_issue(iss1, "a-1", "UPD");
    check_rc("ef wisp tomb rc", export_file(&old4, ch3, 1, &out), 0);
    check_eq("ef wisp tomb unsorted", out.p, out.n,
             "{\"id\":\"b-2\",\"title\":\"B-2\",\"status\":\"tombstone\",\"ephemeral\":true,\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\"}\n"
             "{\"id\":\"a-1\",\"title\":\"UPD\",\"status\":\"open\",\"priority\":2,\"issue_type\":\"task\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\",\"source_repo\":\".\",\"compaction_level\":0,\"original_size\":0}\n");

    /* 5. Full export (old == NULL) sorted by id */
    arena_reset(); out_reset();
    make_minimal_issue(iss1, "z-1", "Z");
    make_minimal_issue(iss2, "a-1", "A");
    const ISSUE *ch5[2] = { (const ISSUE *)iss1, (const ISSUE *)iss2 };
    check_rc("ef null old rc", export_file(NULL, ch5, 2, &out), 0);
    check_eq("ef null old", out.p, out.n,
             "{\"id\":\"a-1\",\"title\":\"A\",\"status\":\"open\",\"priority\":2,\"issue_type\":\"task\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\",\"source_repo\":\".\",\"compaction_level\":0,\"original_size\":0}\n"
             "{\"id\":\"z-1\",\"title\":\"Z\",\"status\":\"open\",\"priority\":2,\"issue_type\":\"task\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\",\"source_repo\":\".\",\"compaction_level\":0,\"original_size\":0}\n");

    /* 6. Error rejections -> NOT_MINE */
    const char *bad_cases[] = {
        "<<<<<<< HEAD\n{\"id\":\"a-1\",\"title\":\"A\"}\n",
        "=======\n",
        ">>>>>>> main\n",
        "||||||| base\n",
        "{\"id\":\"a-1\"}\n{\"id\":\"a-1\"}\n",
        "{\"id\":\"a-1\"} trailing\n",
        "{\"title\":\"no-id\"}\n",
        "{\"id\":\"a\\u0031\"}\n",
        "{\"id\":\"a-1\",\"bad\":1e1000}\n",
        "{\"id\":\"a-1\",\"bad\":\"unterminated}\n",
        "\xff\xfe\n",
    };
    for (size_t i = 0; i < sizeof(bad_cases) / sizeof(bad_cases[0]); i++) {
        arena_reset(); out_reset();
        STR b = { (const uint8_t *)bad_cases[i], (uint64_t)strlen(bad_cases[i]) };
        check_rc("ef reject bad old", export_file(&b, NULL, 0, &out), NOT_MINE);
    }
    /* Duplicate id in changed[] */
    arena_reset(); out_reset();
    make_minimal_issue(iss1, "a-1", "A");
    make_minimal_issue(iss2, "a-1", "B");
    const ISSUE *ch_dup[2] = { (const ISSUE *)iss1, (const ISSUE *)iss2 };
    check_rc("ef dup changed", export_file(NULL, ch_dup, 2, &out), NOT_MINE);
}

static void test_tracker_file(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) { perror(path); g_fails++; return; }
    fseek(f, 0, SEEK_END);
    long fsz = ftell(f);
    fseek(f, 0, SEEK_SET);
    uint8_t *raw = malloc((size_t)fsz + 1);
    if (!raw || (fsz > 0 && fread(raw, 1, (size_t)fsz, f) != (size_t)fsz)) {
        perror("read"); fclose(f); free(raw); g_fails++; return;
    }
    fclose(f);

    uint8_t *mb = NULL; size_t ml = 0;
    uint8_t *gp = guard_copy(raw, (uint64_t)fsz, &mb, &ml);
    free(raw);

    uint64_t total_lines = 0, parsed_ok = 0, refused_read = 0, exact_match = 0, differed = 0, idemp_fail = 0;
    uint64_t diff_repo_path = 0, diff_other = 0;

    uint64_t pos = 0;
    while (pos < (uint64_t)fsz) {
        uint64_t start = pos;
        while (pos < (uint64_t)fsz && gp[pos] != '\n') pos++;
        uint64_t end = pos;
        if (pos < (uint64_t)fsz) pos++;
        while (end > start && gp[end - 1] == '\r') end--;
        if (start == end) continue;
        total_lines++;

        arena_reset(); out_reset();
        STR one = { gp + start, end - start };
        uint8_t set_buf[SET_SIZE];
        int64_t rc = jsonl_read(&one, (SET *)set_buf);
        if (rc != 0) {
            refused_read++;
            continue;
        }
        uint64_t cnt = *(uint64_t *)(set_buf + S_COUNT);
        if (cnt == 0) continue; /* wisp dropped by jsonl_read */
        parsed_ok++;
        const uint8_t *issues = *(const uint8_t **)(set_buf + S_ISSUES);

        out_reset();
        rc = export_line((const ISSUE *)issues);
        if (rc != 0) {
            g_fails++;
            fprintf(stderr, "FAIL export_line returned %lld on line %llu of %s\n",
                    (long long)rc, (unsigned long long)total_lines, path);
            continue;
        }

        uint64_t elen = out_len();
        uint8_t *eptr = out_ptr();
        if (elen == one.n && memcmp(eptr, one.p, elen) == 0) {
            exact_match++;
        } else {
            differed++;
            if (memmem(one.p, one.n, "\"source_repo_path\":", 19) != NULL) {
                diff_repo_path++;
            } else {
                diff_other++;
                if (diff_other <= 5) {
                    fprintf(stderr, "DIFF line %llu in %s:\n  in : %.*s\n  out: %.*s\n",
                            (unsigned long long)total_lines, path,
                            (int)(one.n > 300 ? 300 : one.n), (const char *)one.p,
                            (int)(elen > 300 ? 300 : elen), (const char *)eptr);
                }
            }
        }

        /* 2nd pass idempotence check: jsonl_read(exported) -> export_line MUST equal exported byte-for-byte */
        uint8_t *copy = malloc(elen);
        memcpy(copy, eptr, elen);
        arena_reset(); out_reset();
        STR s2 = { copy, elen };
        uint8_t set2[SET_SIZE];
        int64_t rc2 = jsonl_read(&s2, (SET *)set2);
        if (rc2 != 0 || *(uint64_t *)(set2 + S_COUNT) != 1) {
            idemp_fail++; g_fails++;
            fprintf(stderr, "FAIL idempotence jsonl_read line %llu of %s\n", (unsigned long long)total_lines, path);
        } else {
            const uint8_t *iss2 = *(const uint8_t **)(set2 + S_ISSUES);
            rc2 = export_line((const ISSUE *)iss2);
            if (rc2 != 0 || out_len() != elen || memcmp(out_ptr(), copy, elen) != 0) {
                idemp_fail++; g_fails++;
                fprintf(stderr, "FAIL idempotence export_line line %llu of %s\n", (unsigned long long)total_lines, path);
            }
        }
        free(copy);
    }

    /* Also test export_file on the whole tracker replacing issue #0 if jsonl_read succeeds on whole file */
    arena_reset(); out_reset();
    STR full = { gp, (uint64_t)fsz };
    uint8_t full_set[SET_SIZE];
    int64_t ef_rc = -999;
    if (jsonl_read(&full, (SET *)full_set) == 0 && *(uint64_t *)(full_set + S_COUNT) > 0) {
        const uint8_t *issues = *(const uint8_t **)(full_set + S_ISSUES);
        const ISSUE *ch[1] = { (const ISSUE *)issues };
        STR ef_out;
        ef_rc = export_file(&full, ch, 1, &ef_out);
        if (ef_rc != 0) {
            g_fails++;
            fprintf(stderr, "FAIL export_file on %s returned %lld\n", path, (long long)ef_rc);
        }
    }

    printf("tracker %s: lines=%llu parsed=%llu refused_read=%llu exact=%llu diff=%llu (repo_path=%llu other=%llu) idemp_fail=%llu export_file_rc=%lld\n",
           path, (unsigned long long)total_lines, (unsigned long long)parsed_ok, (unsigned long long)refused_read,
           (unsigned long long)exact_match, (unsigned long long)differed, (unsigned long long)diff_repo_path,
           (unsigned long long)diff_other, (unsigned long long)idemp_fail, (long long)ef_rc);
    munmap(mb, ml);
}

static void run_bench_10k(void) {
    /* Generate a realistic 10,000-issue JSONL file in memory and time export_file with 1 issue changed */
    const int N = 10000;
    size_t cap = (size_t)N * 600;
    uint8_t *buf = malloc(cap);
    size_t len = 0;
    for (int i = 0; i < N; i++) {
        int w = snprintf((char *)buf + len, cap - len,
            "{\"id\":\"bd-%05d\",\"title\":\"Bench issue number %d with a realistic title\","
            "\"description\":\"Some multi-word description text for benchmarking export_file on 10000 issues.\","
            "\"status\":\"open\",\"priority\":%d,\"issue_type\":\"task\","
            "\"created_at\":\"2026-01-02T03:04:05Z\",\"created_by\":\"bench\","
            "\"updated_at\":\"2026-01-02T03:04:05Z\",\"source_repo\":\".\","
            "\"compaction_level\":0,\"original_size\":0,\"labels\":[\"bench\",\"lane3\"]}\n",
            i, i, i % 5);
        len += (size_t)w;
    }

    uint8_t iss[ISSUE_SIZE];
    make_minimal_issue(iss, "bd-05000", "Updated benchmark issue 5000");
    set_str(iss, I_UPDATED_AT, "2026-12-27T01:02:03.456789Z");
    const ISSUE *ch[1] = { (const ISSUE *)iss };
    STR old = { buf, (uint64_t)len };
    STR out;

    /* Warmup + 10 timed runs */
    arena_reset(); out_reset();
    if (export_file(&old, ch, 1, &out) != 0) {
        fprintf(stderr, "FAIL bench export_file returned NOT_MINE\n");
        g_fails++;
        free(buf);
        return;
    }

    const int RUNS = 10;
    struct timespec t0, t1;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    for (int r = 0; r < RUNS; r++) {
        arena_reset(); out_reset();
        if (export_file(&old, ch, 1, &out) != 0) { g_fails++; break; }
    }
    clock_gettime(CLOCK_MONOTONIC, &t1);
    double total_ms = ((double)(t1.tv_sec - t0.tv_sec) * 1e3) + ((double)(t1.tv_nsec - t0.tv_nsec) * 1e-6);
    printf("bench 10k issues (%.2f MB), 1 changed: avg %.2f ms/run (%d runs), out=%llu bytes\n",
           (double)len / (1024.0 * 1024.0), total_ms / RUNS, RUNS, (unsigned long long)out.n);
    free(buf);
}

int main(int argc, char **argv) {
    rt_setup();
    test_export_line_unit();
    test_export_file_unit();
    int bench = 0;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--bench") == 0) {
            bench = 1;
        } else {
            test_tracker_file(argv[i]);
        }
    }
    if (bench) run_bench_10k();
    printf("export.c: %d checks, %d failures\n", g_checks, g_fails);
    return g_fails ? 1 : 0;
}
