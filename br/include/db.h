/* db.h: SQLite in-place reader contract (lane 4: db.S, store.S).
 * Usable from both .S (offsets and constants) and .c (structs and prototypes).
 * Every function returns 0 on success, NOT_MINE (-1) on corruption or anything br recovers first,
 * and 1 where documented for "not found" or "past last column". */
#ifndef BR_DB_H
#define BR_DB_H

#include "layout.h"

/* ---- DB_VAL types */
#define DB_VAL_NULL  0
#define DB_VAL_INT   1
#define DB_VAL_FLOAT 2
#define DB_VAL_TEXT  3
#define DB_VAL_BLOB  4

/* ---- DB_VAL offsets (24 bytes; offset 8 is a 16-byte STR) */
#define DV_TYPE 0
#define DV_INT  8
#define DV_PTR  8
#define DV_LEN  16
#define DV_SIZE 24

/* ---- DB_ROW offsets (24 bytes; offset 0 is a 16-byte STR payload) */
#define DR_PTR   0
#define DR_LEN   8
#define DR_ROWID 16
#define DR_SIZE  24

/* ---- DB flags */
#define DBF_HAS_WAL            1
#define DBF_IGNORED_WAL        2    /* the -wal is no WAL, and the engine reads without it */
#define DBF_ADDED_IDX          16   /* schema has >= 1 user-added index (store.rt::is_added_index) */
#define DBF_LABELS_ALIAS       32   /* labels.rootpage aliases a non-root sqlite_master page */
#define DBF_ADDED_FLUSH_UNSAFE 64   /* added index touches metadata/dirty_issues/export_hashes */
#define DBF_ADDED_ADD_UNSAFE   128  /* added index touches comments/events/dirty_issues/metadata/sqlite_sequence/issues(updated_at) */

/* ---- DB offsets (256 bytes) */
#define DB_MAIN          0   /* STR: mapped beads.db */
#define DB_WAL           16  /* STR: mapped beads.db-wal */
#define DB_SHM           32  /* STR: mapped beads.db-shm */
#define DB_WAL_TABLE     48  /* const uint8_t ** (NULL if no committed WAL frames) */
#define DB_PAGE_SIZE     56  /* uint64_t (512..65536) */
#define DB_USABLE        64  /* uint64_t (page_size - reserved, >= 480) */
#define DB_PAGE_COUNT    72  /* uint64_t (effective page count >= 1) */
#define DB_MAIN_PAGES    80  /* uint64_t (main.n / page_size) */
#define DB_USER_VERSION  88  /* uint32_t (19) */
#define DB_SCHEMA_COOKIE 92  /* uint32_t */
#define DB_FLAGS         96  /* uint32_t (DBF_*) */

/* Schema rootpages (uint32_t each) */
#define DB_ROOT_ISSUES                104
#define DB_ROOT_LABELS                108
#define DB_ROOT_DEPS                  112
#define DB_ROOT_COMMENTS              116
#define DB_ROOT_METADATA              120
#define DB_ROOT_DIRTY                 124
#define DB_ROOT_CONFIG                128
#define DB_ROOT_BLOCKED               132
#define DB_ROOT_SEQUENCE              136
#define DB_ROOT_IDX_ISSUES_ID         140
#define DB_ROOT_IDX_ISSUES_STATUS     144
#define DB_ROOT_IDX_ISSUES_PRIORITY   148
#define DB_ROOT_IDX_ISSUES_TYPE       152
#define DB_ROOT_IDX_ISSUES_ASSIGNEE   156
#define DB_ROOT_IDX_ISSUES_READY      160
#define DB_ROOT_IDX_ISSUES_ACTIVE     164
#define DB_ROOT_IDX_LABELS_AUTO       168
#define DB_ROOT_IDX_LABELS_ISSUE      172
#define DB_ROOT_IDX_LABELS_LABEL      176
#define DB_ROOT_IDX_DEPS_AUTO         180
#define DB_ROOT_IDX_DEPS_ISSUE        184
#define DB_ROOT_IDX_DEPS_TARGET       188
#define DB_ROOT_IDX_DEPS_BLOCKING     192
#define DB_ROOT_IDX_COMMENTS_ISSUE    196
#define DB_ROOT_IDX_COMMENTS_DATE     200
#define DB_ROOT_IDX_METADATA_KEY      204
#define DB_ROOT_IDX_DIRTY_AUTO        208
#define DB_ROOT_IDX_DIRTY_MARKED      212
#define DB_ROOT_IDX_CONFIG_KEY        216
#define DB_ROOT_IDX_BLOCKED_AUTO      220
#define DB_ROOT_CLOSE_META            224
#define DB_ROOT_EVENTS                228
#define DB_ROOT_CHILD_COUNTERS        232
#define DB_ROOT_IDX_DEPS_TYPE         236
#define DB_ROOT_IDX_DEPS_TARGET_TYPE  240
#define DB_SIZE                       256

#ifndef __ASSEMBLER__
typedef struct DB_VAL DB_VAL;
typedef struct DB_ROW DB_ROW;
#include "api.h"

struct DB_VAL {
    uint64_t type;
    union {
        int64_t i;
        double f;
        STR s;
    };
};

struct DB_ROW {
    STR payload;
    int64_t rowid;
};

struct DB {
    STR main;
    STR wal;
    STR shm;
    const uint8_t **wal_table;
    uint64_t page_size;
    uint64_t usable;
    uint64_t page_count;
    uint64_t main_pages;
    uint32_t user_version;
    uint32_t schema_cookie;
    uint32_t flags;
    uint32_t _pad0;
    uint32_t root_issues;
    uint32_t root_labels;
    uint32_t root_deps;
    uint32_t root_comments;
    uint32_t root_metadata;
    uint32_t root_dirty;
    uint32_t root_config;
    uint32_t root_blocked;
    uint32_t root_sequence;
    uint32_t root_idx_issues_id;
    uint32_t root_idx_issues_status;
    uint32_t root_idx_issues_priority;
    uint32_t root_idx_issues_type;
    uint32_t root_idx_issues_assignee;
    uint32_t root_idx_issues_ready;
    uint32_t root_idx_issues_active;
    uint32_t root_idx_labels_auto;
    uint32_t root_idx_labels_issue;
    uint32_t root_idx_labels_label;
    uint32_t root_idx_deps_auto;
    uint32_t root_idx_deps_issue;
    uint32_t root_idx_deps_target;
    uint32_t root_idx_deps_blocking;
    uint32_t root_idx_comments_issue;
    uint32_t root_idx_comments_date;
    uint32_t root_idx_metadata_key;
    uint32_t root_idx_dirty_auto;
    uint32_t root_idx_dirty_marked;
    uint32_t root_idx_config_key;
    uint32_t root_idx_blocked_auto;
    uint32_t root_close_meta;
    uint32_t root_events;
    uint32_t root_child_counters;
    uint32_t root_idx_deps_type;
    uint32_t root_idx_deps_target_type;
    uint32_t _pad1[3];
};

typedef int64_t (*db_row_cb)(const DB_ROW *row, void *ctx);

/* db.S */
const uint8_t *db_page(const DB *db, uint64_t pgno);
int64_t tree_walk(const DB *db, uint32_t root, db_row_cb cb, void *ctx);
int64_t db_old_schema(DB *db);   /* 0 if each row of an older schema is a known one, else NOT_MINE */
int64_t tree_seek(const DB *db, uint32_t root, int64_t rowid, DB_ROW *out);
int64_t db_get_seek_miss(const DB *db, uint32_t root, int64_t *rowid_out, uint64_t *succ_out);
int64_t index_seek(const DB *db, uint32_t root, const uint8_t *key, uint64_t key_len, db_row_cb cb, void *ctx);
int64_t record_column(const DB_ROW *row, uint64_t col, DB_VAL *out);
int64_t record_decode(const DB_ROW *row, DB_VAL *vals, uint64_t max_cols, uint64_t *out_ncols);
int64_t rows_check(const DB *db);                                /* before a write: 0 if the rows stand in their order, and metadata's keys in their index, else NOT_MINE */

/* store.S (also see api.h for store_ready, issue_one, issue_all, issue_dependents) */
int64_t row_issue(const DB *db, const DB_ROW *row, ISSUE *out);

#endif /* !__ASSEMBLER__ */
#endif /* BR_DB_H */
