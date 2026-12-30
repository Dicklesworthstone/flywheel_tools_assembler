/* capacity.h: what capacity.S takes and gives (workflow.capacity in policy.yaml). Offsets only. */
#ifndef BR_CAPACITY_H
#define BR_CAPACITY_H

/* the moves to look at, and what is found */
#define CQ_WC           0    /* WRITE_CTX * */
#define CQ_POLICY       8    /* POLICY *, or 0 */
#define CQ_LINE         16   /* const LINE * */
#define CQ_ATTR         24   /* which attribution br stages for this command: change_resolve_attr's flags. 0: none */
#define CQ_ACTOR        32   /* const STR * */
#define CQ_NOW          40   /* seconds */
#define CQ_ISSUES       48   /* const ISSUE **: those that move, in the order of the line */
#define CQ_COUNT        56
#define CQ_TO           64   /* const STR *: the status that they go to */
#define CQ_WARNS        72   /* out: the soft limits that were reached */
#define CQ_NWARNS       80
#define CQ_SIZE         96

/* one of them (policy.S) */
#define PCW_TEXT        192  /* STR */
#define PCW_JSON        208  /* STR */
#define PCW_SIZE        224

/* a move, for policy_check_capacity */
#define PCM_ID          0
#define PCM_FROM        16
#define PCM_TO          32
#define PCM_TYPE        48
#define PCM_CUR_ASGN    64
#define PCM_PRO_ASGN    80
#define PCM_SIZE        96

#define PCC_SET         0
#define PCC_MOVES       8
#define PCC_NMOVES      16
#define PCC_OCC         24
#define PCC_NOCC        32
#define PCC_EXEMPTS     40
#define PCC_NEXEMPTS    48
#define PCC_ACTOR       56
#define PCC_HARNESS     72
#define PCC_SESSION     88
#define PCC_NOW_SEC     104
#define PCC_SIZE        112

#endif
