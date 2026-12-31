/* inplace.h: a commit into the database's own file (inplace.S), and how it knows that nobody else has written meanwhile */
#ifndef INPLACE_H
#define INPLACE_H

#define E_PEERS 4001            /* nor this one: another br has the database open, so no new file takes its place. pager_commit behind an import: the import is done */
#define E_BUSY_DB 4000          /* no number of a system: "database is busy" */

/* STAMP: the files that a DB was read from */
#define ST_DB 0                 /* DB * */
#define ST_PATH 8               /* const char * */
#define ST_OWN 16               /* u64: 1 once this command has committed into it */
#define ST_INDEX_OK 24          /* u64: 1 if ST_INDEX is a whole header */
#define ST_MAIN 32              /* u64[4]: beads.db: inode, size, seconds and nanoseconds of the last change */
#define ST_WAL 64               /* u64[4]: its -wal, or zeros */
#define ST_INDEX 96             /* u8[48]: the header of its -shm */
#define ST_IMAGE 144            /* u64: 1 if it is an image in memory */
#define ST_MAP 160              /* where the file is mapped, or 0 */
#define ST_MAP_N 168
#define ST_SIZE 176

#endif
