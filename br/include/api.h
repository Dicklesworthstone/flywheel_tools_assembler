/* api.h: every function that one module offers another, as C prototypes. Tests in C include it; .S files are written to it.
 * The platform's C ABI. A status is 0 for "done", NOT_MINE for "br-full has to answer", and else what the comment says.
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
#endif
