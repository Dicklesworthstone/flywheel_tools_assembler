/* parts.h: a command whose ids lead to other trackers (.beads/routes.jsonl) runs once for each tracker. For parts.S and for the commands that
 * can be a part. */
#ifndef BR_PARTS_H
#define BR_PARTS_H

/* PART */
#define PT_DIR 0         /* const char *: the tracker's folder, or 0: the line's own */
#define PT_WORDS 8       /* const char *[]: the ids that belong there */
#define PT_NWORDS 16
#define PT_PLACES 24     /* const u64[]: which of the line's ids each of them is */
#define PT_FLAGS 32      /* PTF_* */
/* The command fills these */
#define PT_PIECES 40     /* STR[]: what each id gave */
#define PT_HOW 48        /* PTH_*: how the pieces become the answer */
#define PT_OPENED 56     /* 1 once the tracker is open */
#define PT_SETUP 64      /* SETUP *: whose .write.lock br has taken for this part, or 0 */
#define PT_NOTED 72      /* how long the note was when the tracker was open */
/* parts.S's own */
#define PT_STATUS 80
#define PT_STATE 88
#define PT_OUT 96        /* STR */
#define PT_NOTE 112      /* STR */
#define PT_NOTICE 128    /* STR */
#define PT_FAULT 144     /* FAULT * */
#define PT_RUN 152       /* CTX_FLAGS behind the run */
#define PT_FIRST 160     /* note_first */
#define PT_RAN 168        /* 1 once PT_STATUS and the others count */
#define PT_DONE 176       /* 1 once it is settled */
#define PT_SAID 184       /* how long g_notice was before its first run */
#define PT_SIZE 192

/* ROUTE_GROUP (policy.S, routes_group_ids) */
#define RG_DIR 0          /* STR: the folder, ends with a NUL */
#define RG_IS_LOCAL 16
#define RG_INDICES 24     /* const u64[]: which of the ids */
#define RG_COUNT 32
#define RG_SIZE 40

#define PTF_BEFORE 1     /* br has opened it before it looks where the ids lead */
#define PTF_NOTHING 2    /* and none of them leads there */
#define PTF_NO_SYNC 4    /* br has turned the import and the export off: the line's own database couldn't be inspected */

#define PTH_WHOLE 0      /* one part, and its answer is the answer */
#define PTH_LIST 1       /* a JSON list */
#define PTH_TEXTS 2      /* with an empty line between two */
#define PTH_QUIET 3

/* parts_ask, how: 0 br hasn't opened the line's own tracker, 1 it has, 2 only ask: 1 if an id leads elsewhere, 0 if none does.
 * Else a STR *: br has looked at the own one, said this, and turned its synchronizing off */
#define PARTS_BEFORE 1
#define PARTS_ONLY_ASK 2
#define PARTS_DONE 256   /* parts_ask: the command has run, and this | its status is what came of it */

#endif
