// typed.h: records that br reads with serde (typed_json, errors.S): which, and where each field is in what comes out
#ifndef TYPED_H
#define TYPED_H

#define TYPED_ROUTE     0      // a line of routes.jsonl
#define TYPED_METADATA  1      // metadata.json
#define TYPED_DEP_LINE  2      // a line of `dep import`

#define TYR_PREFIX      0      // STR
#define TYR_PATH        16     // STR
#define TYR_SIZE        32

#define TYM_DATABASE    0      // STR, its address 0 if it isn't there
#define TYM_JSONL       16     // STR, too
#define TYM_BACKEND     32     // STR, too
#define TYM_SIZE        48

#define TYL_ID          0      // STR, its address 0 if it isn't there or null. Three more like that
#define TYL_ISSUE_ID    16
#define TYL_TARGET      32
#define TYL_TYPE        48
#define TYL_NESTED      64     // address and count
#define TYL_SIZE        80

#define TYN_ISSUE_ID    0      // STR, its address 0 if it isn't there or null
#define TYN_TARGET      16     // STR
#define TYN_TYPE        32     // STR, as the first
#define TYN_SIZE        48

#endif
