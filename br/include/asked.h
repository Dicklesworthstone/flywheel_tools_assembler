/* asked.h: for asked.S, and the commands that only read. */
#ifndef BR_ASKED_H
#define BR_ASKED_H

/* How asked_list takes the values of an option */
#define ASKED_PARTS 1      /* divided at commas */
#define ASKED_TRIM 2       /* without white space at both ends */
#define ASKED_LOWER 4      /* in small letters, as to_lowercase */
#define ASKED_ASCII 8      /* A to Z in small letters, as LIKE compares */

/* TALLY: a name, and how often it is there */
#define TL_NAME 0          /* STR */
#define TL_COUNT 16        /* u64 */
#define TL_SIZE 32

#endif
