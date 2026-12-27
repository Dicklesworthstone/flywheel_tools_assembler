/* api.h: every function that one module offers another, as C prototypes. Tests in C include it; .S files are written to it.
 * The platform's C ABI. A status is 0 for "done", NOT_MINE for "not ported yet", and else what the comment says.
 * The module's owner may add lines to its part. Changing a line needs a word to whoever uses it. */
#ifndef BR_API_H
#define BR_API_H
#include <stdint.h>
#include "layout.h"
typedef struct { const uint8_t *p; uint64_t n; } STR;            /* p is 0 for a missing text */
typedef struct { int64_t sec; uint32_t ns; uint32_t zero; } DATE;
typedef struct ISSUE ISSUE;                                      /* I_*, ISSUE_SIZE bytes */
typedef struct DEP DEP;                                          /* D_*, DEP_SIZE bytes */
typedef struct COMMENT COMMENT;                                  /* C_*, COMMENT_SIZE bytes */
typedef struct SET SET;                                          /* S_*, SET_SIZE bytes */
typedef struct KEY KEY;                                          /* K_*, 16 bytes */
typedef struct SETUP SETUP;                                      /* SU_*, SU_SIZE bytes */
typedef struct LINE LINE;                                        /* L_*, L_SIZE bytes */
typedef struct DB DB;                                            /* include/db.h, lane 4 */
#ifndef BR_DB_H
typedef struct DB_VAL DB_VAL;                                    /* DV_*, 24 bytes */
#endif

/* rt.S */
void *arena_alloc(uint64_t size);                                /* zeroed, aligned to 16. It never returns 0 */
void out_bytes(const void *p, uint64_t n);                       /* behind the answer */
int64_t file_map(const char *path, STR *out);                    /* 0 or -errno */
const char *env_find(const char *name);                          /* env_find("TMPDIR="): the value, or 0 */

/* line.S, setup.S: lane 1 */
typedef struct { const char *name; uint32_t takes_value; uint32_t slot; } OPTION;   /* "--limit" or "-n"; a 0 name ends a table */
int64_t line_read(void);                                         /* global options into CTX_FLAGS, the command into CTX_CMD */
int64_t line_options(const OPTION *table, uint64_t skip, LINE *out);   /* the words behind the command and `skip` subcommand words */
const char *line_value(const LINE *line, uint32_t slot);         /* the last value of a slot, "" for a flag that is there, or 0 */
int64_t setup_open(SETUP *out);                                  /* the tracker's folder and files */

/* kern.S, text.S: lane 2 */
uint64_t k_plain(const uint8_t *p, uint64_t n);                  /* how many bytes from the start are no quote, backslash or control */
uint64_t k_ascii(const uint8_t *p, uint64_t n);                  /* how many bytes from the start are below 128 */
uint64_t k_line(const uint8_t *p, uint64_t n);                   /* how many bytes from the start are no \n */
uint64_t k_utf8(const uint8_t *p, uint64_t n);                   /* 1 if it is UTF-8 as Rust's str takes it, else 0 */
uint64_t k_equal(const uint8_t *p, const uint8_t *q, uint64_t n);   /* 1 or 0 */
int64_t k_compare(const STR *a, const STR *b);                   /* below 0, 0, above 0: byte order, then length */
uint32_t k_hash(const uint8_t *p, uint64_t n);
uint64_t k_has(const uint8_t *p, uint64_t n, const uint8_t *part, uint64_t m);   /* find.S: 1 if the part, in small letters, is in it */
void out_quoted(const uint8_t *p, uint64_t n);                   /* a JSON string with its quotes, as serde_json writes it */
void out_u64(uint64_t value);
void out_i64(int64_t value);
int64_t json_unescape(const uint8_t *p, uint64_t n, STR *out);   /* the inside of a JSON string. NOT_MINE if it is malformed */
int64_t date_read(const uint8_t *p, uint64_t n, DATE *out);
void out_date(const DATE *date);                                 /* as specs/Dates.antt `shown`, without quotes */

/* sha256.S: lane 2 */
void sha256(const uint8_t *p, uint64_t n, uint8_t out[32]);
void jsonl_content_hash(const uint8_t *p, uint64_t n, uint8_t out[32]);
void hex32(const uint8_t in[32], uint8_t out[64]);

/* jsonl.S, record.S: lane 3 */
int64_t jsonl_read(const STR *file, SET *out);                   /* every line, with labels, dependencies and comments */
int64_t set_find(const SET *set, const uint8_t *p, uint64_t n);  /* an index, or -1. It never means NOT_MINE */
void out_as_note(uint64_t from);                                 /* what was put out since that length goes to standard error instead */
void out_clean(const uint8_t *p, uint64_t n, uint64_t has_lines);  /* control characters as escapes; with has_lines not \t and \n */
void out_status_icon(const uint8_t *p, uint64_t n);
int64_t issue_text(const ISSUE *issue, uint64_t offset, STR *out); /* a text of it, without the escapes of a line; 0 or NOT_MINE */
uint64_t link_kind(const uint8_t *p, uint64_t n);                 /* a DEP's type: 1 blocks, 2 is parent-child, 0 does nothing */
int64_t natural_read(const char *digits, uint64_t *out);         /* 0 or NOT_MINE */
int64_t priorities_read(const char *word, uint32_t *bits);       /* adds those of "0-1,P3"; 0 or NOT_MINE */
KEY *keys_sorted(KEY *keys, uint64_t count, const ISSUE *issues);
int64_t text_width(const uint8_t *p, uint64_t n);                 /* columns, or NOT_MINE */
int64_t out_wrapped(const uint8_t *p, uint64_t n, uint64_t width); /* a clean text, broken into lines; 0 or NOT_MINE */
uint64_t white(const uint8_t *p, const uint8_t *end);            /* bytes of the white character there, or 0 */
const uint8_t *skip_white(const uint8_t *p, const uint8_t *end);
int64_t out_fields(const ISSUE *issue);                          /* {"id":.. up to the labels, without the bracket at the end */

/* db.S, store.S: lane 4. The commands use only issue_*, which read the database, or the file with --no-db. */
int64_t db_open(const char *path, DB *out);
int64_t store_ready(DB *db, SETUP *setup);                       /* 0: the rows may answer */
SET *rows_set(SETUP *setup);                                     /* store.S asks it: every issue of the database, or 0 */
int64_t store_unchanged(void);                                   /* main.S, before the answer goes out: 0 if no commit came between */
typedef struct { STR id, reasons; } WAIT;                        /* a row of blocked_issues_cache: reasons is a JSON list of texts */
int64_t store_waits(SETUP *setup, WAIT **out, uint64_t *count);  /* 1 if `br` works out by itself who waits */
int64_t issue_one(SETUP *setup, const uint8_t *id, uint64_t n, ISSUE *out);   /* 0, 1 if there is none, NOT_MINE. Everything of it */
int64_t issue_brief(SETUP *setup, const uint8_t *id, uint64_t n, ISSUE *out);   /* as issue_one, perhaps without labels, links, comments */
int64_t issue_all(SETUP *setup, SET *out);                       /* every issue that isn't a tombstone or is, with labels and dependencies */
int64_t issue_said(SETUP *setup, const SET *set, const STR *part, uint8_t *marks);   /* marks each issue with the part in a comment */
int64_t issue_dependents(SETUP *setup, const uint8_t *id, uint64_t n, DEP **out, uint64_t *count);   /* the DEPs whose target it is */

/* rt.S, what a write needs of the system. Each gives a result of 0 and up, or -errno. The program handles no signals,
 * so no call comes back interrupted. The numbers (LOCK_*, F_*LCK, E_*, AT_FDCWD) are in sysdef.h. */
int64_t sys_open(const char *path, uint64_t flags, uint64_t mode);
int64_t sys_close(int64_t fd);
int64_t sys_read(int64_t fd, void *p, uint64_t n);
int64_t sys_write(int64_t fd, const void *p, uint64_t n);
int64_t sys_fstat(int64_t fd, void *stat);                       /* STAT_* in sysdef.h */
int64_t sys_statat(int64_t folder, const char *name, void *stat);   /* no link is followed */
void sys_clock(uint64_t now[2]);                                 /* seconds and nanoseconds since 1970 */
int64_t write_all(int64_t fd, const uint8_t *p, uint64_t n);     /* all of it. 0 or -errno */
int64_t sys_stat(const char *path, void *stat);                  /* follows links. sys_statat(AT_FDCWD, ..) doesn't */
int64_t sys_rename(const char *from, const char *to);
int64_t sys_unlink(const char *path);
int64_t sys_mkdir(const char *path, uint64_t mode);
int64_t sys_chmod(const char *path, uint64_t mode);
int64_t sys_fsync(int64_t fd);                                   /* on macOS down to the disk (F_FULLFSYNC), as Rust's sync_all does */
int64_t sys_ftruncate(int64_t fd, uint64_t size);
int64_t sys_pread(int64_t fd, void *p, uint64_t n, uint64_t at);
int64_t sys_pwrite(int64_t fd, const void *p, uint64_t n, uint64_t at);
int64_t sys_flock(int64_t fd, uint64_t how);                     /* LOCK_*. With LOCK_NB: -EWOULDBLOCK if somebody has it */
int64_t sys_range_lock(int64_t fd, uint64_t kind, uint64_t from, uint64_t n);   /* fcntl(F_SETLK) on bytes, as SQLite does: F_RDLCK, F_WRLCK, F_UNLCK. Doesn't wait. On macOS it and a flock of the same file see each other */
int64_t sys_readlink(const char *path, char *p, uint64_t cap);
int64_t sys_getpid(void);
int64_t sys_sleep(uint64_t milliseconds);
int64_t sys_random(void *p, uint64_t n);                         /* n up to 256 */

/* ---- Writing. The order of a write command (write.S):
 *   1. read and check everything, as a read does. Anything odd: NOT_MINE, and nothing is touched.
 *   2. hold_take. Then read again under the locks, since another process may have written. NOT_MINE is still possible.
 *   3. work out the new issue, the new file and the new pages in memory. NOT_MINE is still possible.
 *   4. history_keep, pager_commit, file_put, last_touched, in br's order. From here on there is no NOT_MINE: an error is br's error.
 *   5. hold_drop, and the answer. */

/* file.S: lane 2. HOLD_* and its size are in include/hold.h, which lane 2 writes */
typedef struct HOLD HOLD;
int64_t hold_take(SETUP *setup, uint64_t kind, HOLD *out);       /* br's locks in br's order, waiting as --lock-timeout says (S12.10, S13.7). 0, NOT_MINE, or a status after br's own error is put out */
void hold_drop(HOLD *hold);
int64_t file_put(const char *path, const uint8_t *p, uint64_t n);   /* the whole file anew: a new one beside it, its mode, fsync, rename, fsync of the folder. 0 or -errno */
int64_t history_keep(SETUP *setup, const STR *old, const DATE *now);   /* the old issues.jsonl into .br_history, and what is too old out of it (S12) */
int64_t last_touched(SETUP *setup, const uint8_t *id, uint64_t n);

/* btree.S: lane 4. PG_* are in include/page.h, which lane 4 writes. Pages are read where they are mapped; the first change copies one. */
typedef struct PAGER PAGER;
int64_t pager_open(DB *db, PAGER *out);
const uint8_t *pager_read(PAGER *pager, uint32_t page);
uint8_t *pager_write(PAGER *pager, uint32_t page);
uint32_t pager_new(PAGER *pager);                                /* from the free list, else behind the last one */
void pager_free(PAGER *pager, uint32_t page);
void record_make(const DB_VAL *values, uint64_t count, STR *out);   /* SQLite's record format, with the shortest type of each number */
int64_t table_put(PAGER *pager, uint32_t root, int64_t rowid, const STR *record);   /* a new row, or in place of the one that is there. 0 or NOT_MINE */
int64_t table_drop(PAGER *pager, uint32_t root, int64_t rowid);     /* 0, 1 if there is none, NOT_MINE */
int64_t table_last(PAGER *pager, uint32_t root, int64_t *rowid);    /* the highest rowid, 0 for an empty table */
int64_t index_put(PAGER *pager, uint32_t root, const STR *key);     /* the key is a record that ends with the rowid */
int64_t index_drop(PAGER *pager, uint32_t root, const STR *key);

/* commit.S: lane 2. The new pages take the place of the old database, so that a stop at any point leaves one of the two (fta-fyk.3.2) */
int64_t pager_commit(PAGER *pager, SETUP *setup, HOLD *hold);       /* 0 or -errno */

/* tables.S: lane 3. A change of an issue as br stores it: the row, every index on it, and what stands beside it */
typedef struct { PAGER *pager; DB *db; SETUP *setup; STR actor; DATE now; } CHANGE;
int64_t change_issue(CHANGE *change, const ISSUE *before, const ISSUE *after);   /* before is 0 for a new one. Its fields, labels, links, and a row of events for each */
int64_t change_comment(CHANGE *change, const ISSUE *issue, const COMMENT *comment, uint64_t *id);   /* a new comment, its row in events, the issue's updated_at and hash */
int64_t change_done(CHANGE *change, const uint8_t file_hash[32]);   /* dirty_issues, metadata, blocked_issues_cache, counters, the schema's own rows */

/* export.S: lane 3. issues.jsonl as br writes it */
int64_t export_line(const ISSUE *issue);                         /* one issue as a line of the file, behind the answer (out_*). 0 or NOT_MINE */
int64_t export_file(const STR *old, const ISSUE *const *changed, uint64_t count, STR *out);   /* the old file with these lines anew, in br's order */

/* write.S: lane 6. What all write commands share */
int64_t write_actor(SETUP *setup, const LINE *line, STR *out);   /* --actor, BR_ACTOR .. as br finds who it is */
int64_t write_one(SETUP *setup, ISSUE *issue, int64_t (*change)(ISSUE *, CHANGE *, void *), void *more);   /* the five steps above around one change of one issue */
#endif
