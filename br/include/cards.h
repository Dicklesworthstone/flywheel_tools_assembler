/* cards.h: what cmd_show.S found out about an issue's relations, and what it gives cards.S to draw a panel. */
#ifndef BR_CARDS_H
#define BR_CARDS_H

/* TIE_ITEM: one dependency or dependent, as it is shown */
#define TI_ID 0            /* STR */
#define TI_TITLE 16        /* STR */
#define TI_TYPE 32         /* STR */
#define TI_SEC 48          /* i64 */
#define TI_NS 56           /* u32 */
#define TI_PRIO 60         /* u32 */
#define TI_EXT 64          /* u32: 0 an issue of this tracker, 1 external: */
#define TI_ORIG 68         /* u32 */
#define TI_STATUS 80       /* STR */
#define TI_SIZE 96

/* TIES */
#define TS_ITEMS 0         /* TIE_ITEM **, in the order in which they are printed */
#define TS_COUNT 8
#define TS_PARENT 16       /* STR: the last parent that there is (S4.5.2), only for its own links */
#define TS_SIZE 32

/* ROLL_ITEM: how many issues below this one have a status */
#define RI_STATUS 0        /* STR */
#define RI_COUNT 16        /* u64 */
#define RI_SIZE 32

/* CARD: what show_view needs beside the issue */
#define CD_OUT 0           /* TIES *: what it depends on */
#define CD_IN 8            /* TIES *: what depends on it */
#define CD_COUNTS 16       /* ROLL_ITEM *, and how many. 0 of them: no such line */
#define CD_ROLLUP 32       /* STR: the status that is furthest on */
#define CD_WRAPS 48        /* long lines are broken */
#define CD_SIZE 64

#endif
