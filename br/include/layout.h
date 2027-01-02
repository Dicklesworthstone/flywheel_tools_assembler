/* layout.h: the shared contract between modules. Byte offsets, for .S and .c alike.
 * ONE OWNER: the orchestrator. Ask by Agent Mail before you change a line here; adding at the end of a struct is cheap,
 * moving a field is not.
 *
 * STR      16 bytes: address, length. A missing text has address 0. Texts are not NUL-terminated.
 * Results  a function that can meet input it doesn't handle returns NOT_MINE. The caller passes it up unchanged, and
 *          main.S ends with 97 and "this port doesn't do that yet". That is missing work, with a bead, and never the
 *          design. Nothing may be written, created or locked before the handler is sure of its answer: output goes to
 *          the out buffer, which main.S writes at the end.
 */
#ifndef BR_LAYOUT_H
#define BR_LAYOUT_H

#define NOT_MINE (-1)

/* ---- ctx: one per process, symbol g_ctx */
#define CTX_ARGC 0
#define CTX_ARGV 8
#define CTX_ENVP 16
#define CTX_ARENA_CUR 24   /* bump allocator: next free byte, 16-aligned on return */
#define CTX_ARENA_END 32
#define CTX_OUT_PTR 40     /* the answer, written once by main.S */
#define CTX_OUT_LEN 48
#define CTX_OUT_CAP 56
#define CTX_NOW_SEC 64     /* seconds since 1970: --now, or the clock */
#define CTX_NOW_NSEC 72
#define CTX_FLAGS 80       /* F_* below */
#define CTX_CMD 88         /* index of the command word in argv, 0 if none */
/* 96 is free */
#define CTX_SNAP 104       /* rows.S: what the database's headers were before the first read, 0 without a database */
#define CTX_NOTE 112       /* STR: what goes to standard error once the answer is out, or nothing */
#define CTX_FAULT 128      /* FAULT *: an import that has to come before the command isn't possible, and what br says of it. 0: nothing */
#define CTX_SIZE 256

#define FT_STATUS 0        /* FAULT: the exit status */
#define FT_NOTE 8          /* STR: for standard error */
#define FT_OUT 24          /* STR: for standard output, with --json */
#define FT_SIZE 48

#define F_JSON 1           /* --json, --robot or --format json */
#define F_NO_DB 2
#define F_QUIET 4
#define F_NO_COLOR 8
#define F_TOON 16          /* with F_JSON: the command answers in JSON, and main.S makes TOON of it (toon.S) */
#define F_CSV 32           /* CSV is asked for, by --format or the environment. It counts for list and search only (S22) */

/* ---- issue: one row or one line, ISSUE_SIZE bytes. Texts point into the mapped file, the database or the arena.
 * I_RAW has a bit for each STR field, by its index (offset - I_ID) / 16: set if the text is still JSON-escaped (it came from
 * a line and has a backslash), clear if it is plain UTF-8. */
#define I_ID 0
#define I_TITLE 16
#define I_DESCRIPTION 32
#define I_DESIGN 48
#define I_ACCEPTANCE 64
#define I_PREREQUISITES 80
#define I_NOTES 96
#define I_STATUS 112
#define I_TYPE 128
#define I_ASSIGNEE 144
#define I_OWNER 160
#define I_CREATED_AT 176
#define I_CREATED_BY 192
#define I_UPDATED_AT 208
#define I_CLOSED_AT 224
#define I_CLOSE_REASON 240
#define I_CLOSED_BY_SESSION 256
#define I_DUE_AT 272
#define I_DEFER_UNTIL 288
#define I_EXTERNAL_REF 304
#define I_SOURCE_SYSTEM 320
#define I_SOURCE_REPO 336
#define I_SOURCE_REPO_PATH 352
#define I_AGENT_CONTEXT 368
#define I_DELETED_AT 384
#define I_DELETED_BY 400
#define I_DELETE_REASON 416
#define I_ORIGINAL_TYPE 432
#define I_COMPACTED_AT 448
#define I_COMPACTED_AT_COMMIT 464
#define I_SENDER 480
#define I_RAW 496          /* u64 */
#define I_PRIORITY 504     /* u32 */
#define I_BITS 508         /* u32, IB_* */
#define I_MINUTES 512      /* i64, only with IB_MINUTES */
#define I_COMPACTION 520   /* i64 */
#define I_ORIGINAL_SIZE 528 /* i64 */
#define I_CREATED_SEC 536  /* i64, seconds since 1970 */
#define I_UPDATED_SEC 544
#define I_DEFER_SEC 552    /* i64 min if there is none */
#define I_CREATED_NS 560   /* u32 */
#define I_UPDATED_NS 564
#define I_LABELS 568       /* address of STRs, sorted, once each */
#define I_NLABELS 576      /* u32 */
#define I_NDEPS 580        /* u32 */
#define I_DEPS 584         /* address of DEPs */
#define I_COMMENTS 592     /* address of COMMENTs */
#define I_NCOMMENTS 600    /* u32 */
#define I_LINE 604         /* u32, from 1; 0 for a row */
#define I_ROWID 608        /* i64 */
#define I_BYPASS 616       /* address of DB_VAL[8], a row of `close_metadata`: a line's bypassed_policy (INT 0 or 1), bypass_reason and
                            * policy_gates_fired (serde's text of the list) in columns 4 to 6. 0 without such a field, and for a row */
#define I_CREATED_ORDER 624 /* i64, with g_dates_raw: where a row's text of created_at stands in SQL's order (rows.S). Without it, I_CREATED_SEC tells that */
#define I_UPDATED_ORDER 632
#define ISSUE_SIZE 640

#define IB_PINNED 1
#define IB_TEMPLATE 2
#define IB_WISP 4
#define IB_MINUTES 8
#define IB_TERMINAL 16     /* closed or tombstone */
#define IB_NO_VALUE 128    /* a line of the file that `br` reads as an issue, but not as JSON of any kind (jsonl.S), so it has no prefix to tell */
#define IB_EMPTY_REF 1024 /* from a row whose external_ref is there and empty. br keeps that where it takes the row along (import.S), and nowhere else */
#define IB_ODD_LINK 512   /* a line with a link that br doesn't store, read with g_jl_links (jsonl.S) */
#define IB_ODD 64          /* from a row that `br` reads, but wouldn't take from a file (rows.S) */
#define IB_OPEN_TOMB_NULL 32 /* a tombstone from a row without closed_at, as `br delete` leaves it. With IB_ODD: nothing else is odd */

#define D_ISSUE_ID 0       /* DEP: STRs, then the date */
#define D_TARGET 16
#define D_TYPE 32
#define D_CREATED_AT 48
#define D_CREATED_BY 64
#define D_METADATA 80
#define D_THREAD 96
#define D_CREATED_SEC 112
#define D_CREATED_NS 120
#define DEP_SIZE 128

#define C_NUMBER 0         /* COMMENT: i64, then STRs */
#define C_ISSUE_ID 8
#define C_AUTHOR 24
#define C_TEXT 40
#define C_CREATED_AT 56
#define C_ORDER 72         /* what store.S sorts by: seconds and u32 nanoseconds (the file), or the text of the row's date */
#define C_GIVEN 88         /* i64, only from jsonl_read: the number that the file gives it. C_NUMBER is what a new database gives it */
#define COMMENT_SIZE 96

/* ---- setup: which files. Every path has a NUL behind it, which its length doesn't count. */
#define SU_DIR 0           /* STR: the .beads folder */
#define SU_JSONL 16
#define SU_DB 32
#define SU_PREFIX 48       /* STR: issue_prefix */
#define SU_HAS_JSONL 64    /* u32 */
#define SU_HAS_DB 68       /* u32 */
#define SU_CACHE 72        /* store.S: address of the SET once it is read, 0 at first */
#define SU_OPENED 80       /* rows.S: address of the DB once it is open and its rows may answer */
#define SU_ASKS_WAITS 88   /* rows.S, u64: 1 if `br` would ask blocked_issues_cache who waits */
#define SU_BAD_PREFIX 96   /* rows.S, u64: 1 if `config` has a prefix that br can't use, with which show, comments and writes fail */
#define WRF_NO_EXPORT 1  // flags of write_run
#define WRF_EARLY     2
#define WRF_ARGS      4
#define WRF_TRIAL     8
#define WRF_CONFIG    16
#define SU_SIZE 128

/* g_keep: why the next commit takes the place of the database that is there, so that this is kept in .br_recovery. 0: it is changed */
#define KEEP_REBUILT 1      /* made again of issues.jsonl */
#define KEEP_PACKED 2       /* packed, behind an import */
#define KEEP_VACUUM 4       /* made again of its own rows, for a repair: the names are KEEP_PACKED's, and nothing is done beside somebody else */
#define KEEP_DONE 3         /* it is there now (commit.S) */

/* g_pending: a database that an import before the command made in memory. Nothing of it is on the disk yet */
#define PN_IMAGE 0          /* STR: the whole database, or 0 */
#define PN_SETUP 16         /* SETUP *: whose */
#define PN_HAD 24           /* u64: 1 if there was a database before */
#define PN_LOOK 32          /* store_look when the import held the locks */
#define LOOK_SIZE 288       /* bytes of store_look: the headers of the database, its -wal and its -shm */
#define PN_SIZE (32 + LOOK_SIZE)

/* ---- key: what issues are sorted by, 16 bytes; equal ones go by id (order.S) */
#define K_HIGH 0           /* u64 */
#define K_LOW 8            /* u32 */
#define K_INDEX 12         /* u32: which issue of the set */

/* ---- line: a command's own words and options, in the order of the line */
#define L_NWORDS 0         /* u32 */
#define L_NOPTIONS 4       /* u32 */
#define L_WORDS 8          /* address of addresses of C strings */
#define L_OPTIONS 16       /* address of pairs: u64 slot, address of the value as a C string ("" for a flag) */
#define L_SIZE 32

/* ---- issue set: what a reader gives a command */
#define S_ISSUES 0         /* address of ISSUEs, in file or rowid order */
#define S_COUNT 8
#define S_HASH 16          /* open addressing, u32 index + 1, by id; 0 is empty */
#define S_HASH_MASK 24
#define S_DUP_CMTS 32      /* uint64_t, only from jsonl_read: comments that were there twice */
#define S_FROM_DB 40       /* uint64_t: 1 if it is of the database, where a link may lead to an issue that isn't there. An import drops such links */
#define S_LOST 48          /* LOST *, only of the database: rows whose issue isn't there, as behind another program's delete. br counts and follows some; or 0 */
#define SET_SIZE 64

/* LOST: labels and links without their issue */
#define LO_LABELS 0        /* STRs, and how many */
#define LO_NLABELS 8
#define LO_DEPS 16         /* DEPs, and how many */
#define LO_NDEPS 24
#define LO_SIZE 32
#define GHOSTS_OUTSIDE 1   /* set_ghosts: ids that begin with external: */
#define GHOSTS_MISSING 2   /* ids that no issue has */
#define GHOSTS_LINKED 4    /* of these only the ones that links are left of */

/* RUN: a program that br starts too, for run_program (spawn.S) */
#define RUN_NAME 0         /* C string: a path, or a name without a slash, which is looked for in PATH */
#define RUN_ARGV 8         /* C strings, the first one is the program's own name, and 0 */
#define RUN_ENVP 16        /* the same for its variables, or 0 for ours */
#define RUN_FOLDER 24      /* C string, or 0 for ours */
#define RUN_IN 32          /* u32: RUN_SAME, RUN_NOTHING, RUN_GIVE */
#define RUN_OUT 36         /* u32: RUN_SAME, RUN_NOTHING, RUN_READ */
#define RUN_ERR 40         /* u32: the same */
#define RUN_LIMIT 48       /* u64: milliseconds, then it is killed. 0 for no limit */
#define RUN_SAID 56        /* STR and its room, with RUN_READ: all that it wrote */
#define RUN_COMPLAINED 80  /* the same of standard error */
#define RUN_STATUS 104     /* i64: how it ended, 0 to 255, or minus the signal */
#define RUN_WHY 112        /* i64: the errno, where it couldn't be started */
#define RUN_GIVEN 120      /* const STR *, with RUN_GIVE: what it reads, at most RUN_GIVE_MOST bytes, which a pipe holds before anybody reads */
#define RUN_SIZE 128
#define RUN_SAME 0         /* it gets what we have */
#define RUN_NOTHING 1      /* /dev/null */
#define RUN_READ 2
#define RUN_GIVE 3
#define RUN_GIVE_MOST 4096

#endif
