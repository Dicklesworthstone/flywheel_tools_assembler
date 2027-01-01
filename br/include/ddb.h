/* ddb.h: a database that `br doctor` has read from one end to the other (doctordb.S, ddb_open_walk), and what was found in it */
#ifndef BR_DDB_H
#define BR_DDB_H

// DOCTOR_DB (DDB_SIZE bytes; DB embedded at offset 0 so db_page(ddb, pgno) works directly)
#define DDB_HDR_UVER      256
#define DDB_EFF_UVER      260
#define DDB_SCHEMA_COOKIE 264
#define DDB_FLAGS         268
#define DDB_SCHEMAS       272
#define DDB_NSCHEMAS      280
#define DDB_TABLES        288
#define DDB_NTABLES       296
#define DDB_SHORT         304      /* 1: there is an index, and it is shorter than any engine leaves one */
#define DDB_INDEXES       320
#define DDB_NINDEXES      328
#define DDB_UNUSED        336      /* the first page that nobody uses, or 0 */
#define DDB_ODD           344      /* what else is wrong with its pages */
#define DDB_ODD_PAGES     1        /* the free list */
#define DDB_ODD_SPACE     2        /* bytes that are used twice, or lost and not counted: only sqlite3 looks at that */
#define DDB_ODD_FREED     4        /* somebody only looks, and br's engine would give the unused pages of its copy back when it opens it */
#define DDB_LOST          352      /* 1: its WAL is there and has no index, so br reads a copy */
#define DDB_NONE          360      /* 1: the file is no database, and 2: it has no bytes. What is here is an empty page then */
#define DDB_SAYS          368      /* STR: why the engine can't open it, for its schema. Nothing else is known of it then */
#define DDB_HURT          384      /* 1: nobody can read the root page of one tree, for its kind is none, and 2: that page has only zeros. All the others are read then */
#define DDB_HURT_ROOT     392
#define DDB_HURT_NAME     400      /* STR: the tree */
#define DDB_HURT_TABLE    416      /* STR: the table that it is, or that it is an index of */
#define DDB_HURT_KIND     432      /* the page's first byte */
#define DDB_HURT_INDEX    440      /* 1: it is an index */
#define DDB_HURT_UNSURE   448      /* 1: what br says beside it isn't known here */
#define DDB_SIZE          464

#define DDB_F_CANON_V19   1
#define DDB_F_CLEAN       2

// DDB_SCHEMA (80 bytes)
#define DS_TYPE_P  0
#define DS_TYPE_N  8
#define DS_NAME_P  16
#define DS_NAME_N  24
#define DS_TBL_P   32
#define DS_TBL_N   40
#define DS_SQL_P   48
#define DS_SQL_N   56
#define DS_ROOT    64
#define DS_KNOWN   68
#define DS_SIZE    80

// DDB_ROW (24 bytes)
#define DROW_ROWID 0
#define DROW_VALS  8
#define DROW_NCOLS 16
#define DROW_SIZE  24

// DDB_TABLE (32 bytes)
#define DTBL_NAME_P 0
#define DTBL_NAME_N 8
#define DTBL_ROWS   16
#define DTBL_NROWS  24
#define DTBL_SIZE   32

// DDB_INDEX_CAPTURED (32 bytes, in the order of sqlite_master)
#define DIDX_NAME_P 0
#define DIDX_NAME_N 8
#define DIDX_ROWS   16
#define DIDX_NROWS  24
#define DIDX_SIZE   32

#endif
