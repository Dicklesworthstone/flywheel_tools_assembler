/* page.h: SQLite page cache and B-tree writer contract (lane 4: btree.S).
 * Usable from both .S (PG_* offsets and PGF_* flags) and .c (struct PAGER).
 * Pages are read in place from the mapped DB/WAL; pager_write copies a page on first touch.
 * commit.S (lane 2) reads PG_DB, PG_PAGE_SIZE, PG_USABLE, PG_PAGES, PG_DIRTY, PG_PAGE_COUNT, PG_ORIG_PAGES, PG_NDIRTY. */
#ifndef BR_PAGE_H
#define BR_PAGE_H

#include "layout.h"
#include "db.h"

/* ---- PAGER flags */
#define PGF_MODIFIED   1   /* page 1 file_change_counter has been bumped for this write transaction */
#define PGF_NO_COUNTER 2   /* do not auto-bump page 1 counters (brand-new DB built before header is written) */

/* ---- PAGER offsets (128 bytes) */
#define PG_DB          0   /* DB * (may be 0 for a brand-new in-memory DB) */
#define PG_PAGE_SIZE   8   /* uint64_t (512..65536, power of 2) */
#define PG_USABLE      16  /* uint64_t (page_size - reserved, >= 480) */
#define PG_PAGES       24  /* uint8_t **: 1-indexed array of dirty page copies (0 if clean) */
#define PG_DIRTY       32  /* uint32_t *: dense list of unique dirty page numbers, in order dirtied */
#define PG_PAGE_COUNT  40  /* uint32_t: current database size in pages */
#define PG_ORIG_PAGES  44  /* uint32_t: database size in pages when pager_open ran */
#define PG_CAP         48  /* uint32_t: allocated slots in PG_PAGES (valid indices 1..cap-1) */
#define PG_NDIRTY      52  /* uint32_t: number of unique dirty pages in PG_DIRTY */
#define PG_DIRTY_CAP   56  /* uint32_t: allocated slots in PG_DIRTY */
#define PG_FLAGS       60  /* uint32_t: PGF_* */
/* Private reusable scratch buffers owned by btree.S (allocated lazily on first use, reused across ops) */
#define PG_SCRATCH     64  /* uint8_t *: 3 * page_size scratch (cell build + defrag tmp + aux) */
#define PG_OVF_BUF     72  /* uint8_t *: reusable buffer for reading overflow payloads */
#define PG_OVF_CAP     80  /* uint64_t: capacity in bytes of PG_OVF_BUF */
#define PG_SPLIT_BUF   88  /* uint8_t *: reusable buffer for split/merge cells and descriptors */
#define PG_SPLIT_CAP   96  /* uint64_t: capacity in bytes of PG_SPLIT_BUF */
#define PG_SIZE        128

/* ---- BULK_ROW offsets (24 bytes): one sorted table row for bottom-up B-tree build */
#define BR_ROWID       0   /* int64_t: strictly ascending rowid */
#define BR_PTR         8   /* const uint8_t *: SQLite record payload */
#define BR_LEN         16  /* uint64_t: payload byte length */
#define BR_SIZE        24

/* ---- IMPORT_RENAME offsets (48 bytes): one --rename-prefix rename record */
#define IRN_OLD        0   /* STR (16) */
#define IRN_NEW        16  /* STR (16) */
#define IRN_FALLBACK   32  /* STR (16): empty unless regenerated-on-collision */
#define IRN_SIZE       48

/* ---- IMPORT_RESULT offsets (80 bytes) */
#define IR_CREATED     0   /* uint64_t */
#define IR_UPDATED     8   /* uint64_t */
#define IR_SKIPPED     16  /* uint64_t */
#define IR_TOMB_SKIP   24  /* uint64_t */
#define IR_ORPHANS     32  /* uint64_t */
#define IR_BLK_REBUILT 40  /* uint64_t: 0 or 1 */
#define IR_DUP_CMTS    48  /* uint64_t: exact duplicate comments skipped */
#define IR_NRENAMES    56  /* uint64_t */
#define IR_RENAMES     64  /* IMPORT_RENAME * */
#define IR_FLAGS       72  /* uint64_t: bit 0 = current shortcut, bit 1 = missing jsonl, bit 2 = recovery format */
#define IR_SIZE        80

/* ---- g_copy_faults */
#define CPF_ORPHANED   1        /* pages that are in no tree and not on the list of free ones */
#define CPF_ABOVE      2        /* the head counts more free pages than the list has */
#define CPF_BELOW      4        /* .. or fewer */
#define CPF_ROWS       8        /* an index and its table don't have the same rows */

#define IRF_CURRENT    1
#define IRF_MISSING    2
#define IRF_RECOVERY   4

/* ---- g_hurt (db.S): the tables and indexes whose first page is no page of a tree, as trees_check(db, TREES_NOTE) found them */
#define TREES_NOTE     6
#define HU_COUNT       0   /* uint64_t: how many */
#define HU_PAGE        8   /* uint64_t: that page, of the first one */
#define HU_INDEX       16  /* uint64_t: 1 where it is an index */
#define HU_NAME        24  /* STR */
#define HU_TOUCHED     40  /* uint64_t: the page that a change came to and couldn't use (btree.S), or 0 */
#define HU_DB          48  /* DB * */
#define HU_SETUP       56  /* SETUP *: hurt_decide has it from the write */
#define HU_PARTIAL     64  /* uint64_t: 1 where it has only some of its table's rows */
#define HU_LEFT        72  /* STR: tables.S: an entry of it that goes: no change if the same one comes back */
#define HU_READ        88  /* uint64_t: the page that a reader came to and couldn't use (db.S), or 0 */
#define HU_FLUSHES     96  /* uint64_t: 1 if this command only exports what was unsaved before it */
#define HU_SPARE       104 /* uint64_t: 1 if `br` never comes to the hurt page for this command that only reads: its rows count as none */
#define HU_HITS             112     // u64: 1: only an issue that is found and shown leads to it (hurt_found)
#define UNREAD_AGO 1033841917           // the stand-in for a date that `br` can't read lies so many seconds before 1970 (unread.S)
#define HU_KIND        120 /* uint64_t: 1 where a tree's first page is of another kind of tree, or more is hurt than one: trees_check says NOT_MINE. 2 where one is of zeros, and that is all: NOT_MINE, too, and HU_PAGE, HU_INDEX and HU_NAME are its */
#define HU_MORE        128 /* the second to fourth one: HU_PAGE, HU_INDEX, HU_NAME, HU_PARTIAL of each */
#define HU_MORE_SIZE   40
#define HU_SIZE        256
/* LW_*: g_list_way of cmd_list.S */
#define LW_KNOWN    1
#define LW_NAMES    2   /* --label or --label-any */
#define LW_FULL     4   /* it reads all of them at once, whatever it found, and else only those of the issues that it shows */
#define LW_PART     8   /* --fields or --exclude-label */
#define LW_ANY      16  /* --label-any, or more than one --label */
#define LW_KEYED    32  /* --label, --label-any or --assignee: br may never come to the issues, if none has it */
#define LW_LIMIT    64  /* --limit */
#define LW_OF       128 /* --assignee */

/* ---- import_jsonl_to_db flags */
#define IMPF_FORCE          1
#define IMPF_REBUILD        2
#define IMPF_RENAME_PREFIX  4
#define IMPF_IS_AUTO        8   /* auto-import before read/write */
#define IMPF_NO_DB          16
#define IMPF_ALREADY_LOCKED 32  /* caller holds HOLD * */
#define IMPF_DEFER          64  /* a database that isn't there is made empty, and then the file is imported (--skip-invalid-records) */
#define IMPF_TRY            128 /* all of it but for the writing */
#define IMPF_NO_HISTORY     512 /* with IMPF_HISTORY, for the recovery behind the user's back: the history is left behind, as br leaves it */
#define IMPF_HISTORY        256 /* `doctor --repair`: with IMPF_REBUILD. The history comes along, and a table that is gone is an empty one */

/* ---- IMP_MERGE_ARGS (80 bytes): what import_build_kept takes */
#define IMA_OLD_DB      0
#define IMA_JSONL       8
#define IMA_JSONL_PATH  16
#define IMA_NOW         24
#define IMA_PREFIX      32
#define IMA_FLAGS       40
#define IMA_PAGER_OUT   48
#define IMA_DB_OUT      56
#define IMA_RES_OUT     64
#define IMA_SETUP       72
#define IMA_SIZE        80

/* ---- IMPORT_KEPT: what it answers: an IMPORT_RESULT, and what was carried over */
#define IK_TOMBS       80  /* uint64_t: deleted issues that the file doesn't know as deleted */
#define IK_DIRTY       88  /* STR *: the ids of the unsaved issues, in the order in which they were changed */
#define IK_NDIRTY      96
#define IK_NHIST       120 /* the tables of the history that had rows */
#define IK_HIST        128 /* IKH_SIZE bytes each, 7 at most */
#define IK_SIZE        (128 + 7 * 32)
#define IKH_NAME       0   /* STR */
#define IKH_RESTORED   16
#define IKH_SKIPPED    24  /* rows of issues that aren't there any more */
#define IKH_SIZE       32

/* commit_kept: two names, each a NUL-terminated text */
#define KEPT_FROM      0
#define KEPT_TO        16

/* ---- SALVAGE: what --skip-invalid-records did. jsonl_salvage in errors.S fills the first four */
#define SG_KEPT        0   /* STR: the file without the bad lines */
#define SG_VALID       16  /* uint64_t */
#define SG_REJECTED    24  /* SGR_SIZE bytes each */
#define SG_NREJECTED   32
#define SG_BACKUP      40  /* STR: the copy's name in .br_history */
#define SG_EXPORTS     56  /* uint64_t: issues of the database that the file hasn't */
#define SG_OLD         64  /* STR: the file as it was */
#define SG_SIZE        80
#define SGR_LINE       0   /* uint64_t, from 1 */
#define SGR_ERROR      8   /* STR */
#define SGR_KIND       24  /* uint64_t: SGK_* */
#define SGR_SIZE       32
#define SGK_NOT_ISSUE  0
#define SGK_NOT_VALID  1
#define SGK_TWICE      2
/* added to error_jsonl's last argument */
#define JE_CHECK       8
/* how jsonl_check looks at the lines */
#define JC_SALVAGE     0
#define JC_RECORDS     1
#define JC_READ        2
#define JC_STRICT      3

/* ---- IMPORT_PLAN: what an import changes in a database that is there. import.S decides, change_import in tables.S writes */
#define IP_ROWS        0   /* IMPORT_ROW *, in the order of the file's lines */
#define IP_NROWS       8
#define IP_CERTS       16  /* pairs of STR, an id and its content hash: for these the file says what the database has */
#define IP_NCERTS      24
#define IP_BEFORE      32  /* pairs of STR, a key of `metadata` and its value (a pointer of 0: the row goes), before the caches */
#define IP_NBEFORE     40
#define IP_BEHIND      48  /* and behind them */
#define IP_NBEHIND     56
#define IP_COUNTERS    64  /* 32 bytes each: a parent (STR), its last child (uint64_t) */
#define IP_NCOUNTERS   72
#define IP_ONLY_SKIPS  80  /* uint64_t: 1: no line is new or newer, 2: a merge: a row of export_hashes that is right already stays */
#define IP_PRUNED      88  /* uint64_t, an answer: links that led to nothing */
#define IP_PACKED      96  /* uint64_t: br packs the database behind it, as `sync --import-only` does */
#define IP_KEEPS       104 /* uint64_t: links that lead to nothing stay: 1: all (a merge), 2: those of the issues that aren't in IP_ROWS (--reconcile) */
#define IP_SIZE        112

/* ---- IMPORT_ROW */
#define IW_KIND        0   /* uint32_t */
#define IW_ID          8   /* STR */
#define IW_VALS        24  /* DB_VAL[39]: the columns of `issues` */
#define IW_LABELS      32  /* STR *, how many */
#define IW_LINKS       48  /* IWL_SIZE bytes each: STR[7], the columns of `dependencies`, and 16 of import.S. How many */
#define IW_CMTS        64  /* IMPORT_COMMENT *, how many */
#define IW_AUDIT       80  /* DB_VAL[8] for `close_metadata`, if the issue has no row there, or 0 */
#define IW_SIZE        96
#define IWL_SIZE       128
#define IW_NEW         0
#define IW_IN_PLACE    1
#define IW_COMMENTS    2   /* its comments alone */
#define IW_NOTHING     3   /* IW_AUDIT alone */

/* ---- IMPORT_COMMENT */
#define IWC_NUMBER      0   /* int64_t: it gets this one if it is above 0 and free */
#define IWC_TEXTS       8   /* STR[4]: issue_id, author, text, created_at */
#define IWC_SIZE        96

/* ---- orphan modes */
#define IMPO_DEFAULT   0
#define IMPO_STRICT    1
#define IMPO_RESURRECT 2
#define IMPO_SKIP      3
#define IMPO_ALLOW     4
#define IMPO_BAD       5   /* a word that isn't one of them. br looks at it late */

#ifndef __ASSEMBLER__
#include "api.h"

struct PAGER {
    DB *db;
    uint64_t page_size;
    uint64_t usable;
    uint8_t **pages;
    uint32_t *dirty;
    uint32_t page_count;
    uint32_t orig_pages;
    uint32_t cap;
    uint32_t ndirty;
    uint32_t dirty_cap;
    uint32_t flags;
    uint8_t *scratch;
    uint8_t *ovf_buf;
    uint64_t ovf_cap;
    uint8_t *split_buf;
    uint64_t split_cap;
    uint64_t _pad[3];
};

typedef struct {
    int64_t rowid;
    STR rec;
} BULK_ROW;

typedef struct {
    STR old_id;
    STR new_id;
    STR fallback;
} IMPORT_RENAME;

typedef struct {
    uint64_t created;
    uint64_t updated;
    uint64_t skipped;
    uint64_t tombstone_skipped;
    uint64_t orphans_removed;
    uint64_t blocked_cache_rebuilt;
    uint64_t exact_dup_comments;
    uint64_t n_renames;
    IMPORT_RENAME *renames;
    uint64_t flags;
} IMPORT_RESULT;

/* tables.S */
int64_t change_import(CHANGE *change, void *plan);   /* IMPORT_PLAN. Its rows, certificates, metadata and caches, into the pager's pages */

/* newdb.S: brand-new schema-19 database, metadata/config upsert, bootstrap prefix, and `br init` */
int64_t newdb_empty(PAGER *pager_out, DB *db_out);
int64_t newdb_init_db(PAGER *pager_out, DB *db_out, const uint8_t *prefix, uint64_t prefix_n);
int64_t newdb_set_metadata(PAGER *pager, const DB *db, const uint8_t *key, uint64_t klen, const uint8_t *val, uint64_t vlen);
int64_t newdb_set_config(PAGER *pager, const DB *db, const uint8_t *key, uint64_t klen, const uint8_t *val, uint64_t vlen);
int64_t newdb_serialize(PAGER *pager, STR *out);
int64_t newdb_schema_version(const char *db_path, uint32_t *ver_out);
int64_t newdb_merge_waits(const DB *db);                         /* 1 if a `sync --merge` was interrupted, 0, or -1 */
int64_t newdb_seen_prefix(const STR *jsonl, STR *out);           /* the prefix of the first usable id in the file: 1, 0 if there is none, or NOT_MINE */
int64_t newdb_bootstrap_prefix(const char *beads_dir, const STR *disk_jsonl, STR *out);
extern uint64_t g_copy_faults;                                  /* db.S: CPF_*: what pages_all_taken found, if that is all that is wrong */
extern uint64_t g_copy_frames;                                  /* wal.S: how many frames the WAL of that copy has */
int64_t copy_refused(SETUP *setup, uint64_t flags);             /* refuse.S: br's words where its private copy isn't sound. 1 if it is so, 0 if nothing was found */
const void *newdb_master_table(void);
const STR *newdb_issues_text(void);                             /* the text of `issues` there */
const void *newdb_own_row(const uint8_t *name, uint64_t len, int64_t kind);   /* its line for br's own object of this name. kind 0 table, 1 index, -1 either. 0 if none */
int64_t cmd_init(void);

/* import.S: bottom-up B-tree bulk builders, JSONL->DB import, old-schema safe heal, `br sync --import-only` */
typedef struct HOLD HOLD;
int64_t btree_bulk_table(PAGER *pager, const BULK_ROW *rows, uint64_t count, uint64_t on_page_1, uint32_t *root_out);
int64_t btree_bulk_index(PAGER *pager, const STR *keys, uint64_t count, uint32_t *root_out);
const char *const *commit_kept(uint64_t which);
void commit_name_db(const char *path);
int64_t import_build_fresh(const STR *jsonl, const DATE *now, const STR *prefix, const STR *jsonl_path, PAGER *pager_out, DB *db_out, IMPORT_RESULT *res_out);
int64_t import_build_recovered(void *args);       /* the same without the history */
int64_t import_build_kept(void *args);            /* IMP_MERGE_ARGS: a new database of issues.jsonl, with what stands only in the old one */
int64_t import_old_schema_safe(const char *db_path, const STR *jsonl, uint32_t *ver_out);
int64_t import_jsonl_to_db(SETUP *setup, HOLD *hold_or_null, uint64_t flags, uint64_t orphan_mode, const DATE *now, IMPORT_RESULT *res_out);
int64_t cmd_sync_import(void);

#endif /* !__ASSEMBLER__ */
/* a line of the file in `sync --reconcile` (merge.S, import.S) */
#define RA_REC           0      /* M_REC * */
#define RA_DB_REC        8      /* M_REC * (or 0) */
#define RA_TARGET_ID     16     /* STR (16) */
#define RA_KIND          32     /* u64: 0=Create, 1=Update, 2=SkipEqual, 3=SkipOlder, 4=SkipTombstone */
#define RA_CHASH         40     /* STR (16) */
#define RA_LINE          56     /* u64: the line's number in the file, from 1 */
#define RA_SIZE          64

#endif /* BR_PAGE_H */
