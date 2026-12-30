// closeq.h: what close_weighed (cmd_close.S) is asked: has `close_policy` something against closing this issue?
#ifndef CLOSEQ_H
#define CLOSEQ_H
#define KQ_ISSUE   0    // ISSUE*
#define KQ_SET     8    // SET*: who waits for it
#define KQ_DB      16   // DB*, or 0: who took it up
#define KQ_POLICY  24
#define KQ_ACTOR   32   // STR
#define KQ_REASON  48   // STR
#define KQ_WORDS   64   // STR[2]*: the summary and the violations go there, and there is no error. 0: the error
#define KQ_SIZE    72
#endif
