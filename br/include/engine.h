/* engine.h: the files that the engine leaves beside a database (cli/commands/doctor_subsystems/engine.rs). engine.S fills an ENGINE. */
#ifndef BR_ENGINE_H
#define BR_ENGINE_H

/* one file */
#define EF_FILE_P 0
#define EF_FILE_N 8
#define EF_BYTES  16
#define EF_AGE_S  24            /* -1: the clock can't say */
#define EF_SIZE   32

/* the lease of those who have it open */
#define OL_FILE_P 0
#define OL_FILE_N 8
#define OL_AGE_S  16            /* -1 */
#define OL_HELD   24            /* 0 nobody knows, 1 free, 2 held */
#define OL_SIZE   32

/* ENGINE */
#define ENG_DB_P       0
#define ENG_DB_N       8
#define ENG_SIDECARS   16       /* address, count, room: EF[] */
#define ENG_HAS_LEASE  40
#define ENG_LEASE      48       /* OL */
#define ENG_RECOVERY   80       /* address, count, room: EF[] */
#define ENG_TRUNCATED  104
#define ENG_SIZE       112

#endif
