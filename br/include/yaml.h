/* yaml.h: what yaml.S found in a text: the events of its first document. For yaml.S and the modules that read a file by them.
 *
 * A mark is line << 32 | column, both from 0. */
#ifndef BR_YAML_H
#define BR_YAML_H

/* YAML_DOC */
#define YD_EVENTS 0      /* YAML_EVENT[] */
#define YD_COUNT 8
#define YD_ERR 16        /* STR: the first error behind these events, as serde_norway says it. Without one its address is 0 */
#define YD_ALIASES 32    /* u64[]: an alias' number -> the event that it stands for */
#define YD_MORE 40       /* there is another document */
#define YD_SIZE 48

/* YAML_EVENT */
#define YV_KIND 0
#define YV_MARK 8
#define YV_P 16          /* a scalar's text. An alias: its number */
#define YV_N 24
#define YV_TAG 32        /* STR, its address is 0 without one */
#define YV_STYLE 48
#define YV_REST 56       /* room for a reader's own use, 0 */
#define YV_SIZE 64

#define YAML_EV_SCALAR 0
#define YAML_EV_SEQ 1
#define YAML_EV_SEQ_END 2
#define YAML_EV_MAP 3
#define YAML_EV_MAP_END 4
#define YAML_EV_ALIAS 5
#define YAML_EV_VOID 6   /* the text has no document */

#define YAML_PLAIN 0
#define YAML_SINGLE 1
#define YAML_DOUBLE 2
#define YAML_LITERAL 3
#define YAML_FOLDED 4

/* YAML_NODE and YAML_ENTRY: a value, as api.h has them for C. A module that has these names of its own doesn't include this file. */
#define YAML_NULL 0
#define YAML_BOOL 1      /* YN_DATA is 0 or 1 */
#define YAML_SCALAR 2    /* a text, or a number in the crate's own form: then YN_FLAGS is 0 */
#define YAML_SEQ 3       /* YN_LEN nodes */
#define YAML_MAP 4       /* YN_LEN entries */
#define YAML_TAGGED 5    /* a list or map with a tag of its own, or with yaml_value's `tags` any value: YN_DATA the node behind the tag, YN_LEN an STR *: the tag without its ! */
#define YN_KIND 0
#define YN_DATA 8
#define YN_LEN 16
#define YN_FLAGS 24
#define YN_SIZE 32
#define YE_KEY_P 0       /* the key's text, for a scalar */
#define YE_KEY_N 8
#define YE_IS_STR 16     /* 0 for a null, bool or number, and for a list or map as a key */
#define YE_KEY 24        /* the key as a node */
#define YE_VAL 32
#define YE_SIZE 64

/* A shape, for yaml_typed: what serde_derive makes of a Rust type, as words of 8 bytes */
#define YT_KIND 0
#define YT_OF 8          /* a number, a struct: how serde calls it. OPT, LIST, MAP: the shape in it. OWN: its function */
#define YT_FLAGS 16      /* a struct's: 1 refuses unknown fields, 2 wants all of them */
#define YT_FIELDS 24     /* a struct's: name, shape, .., 0 */
#define YT_NAMES 16      /* an enum's: name, .., 0 */

#define YT_BOOL 0
#define YT_TEXT 1
#define YT_OPT 2
#define YT_LIST 3
#define YT_MAP 4         /* with texts as keys */
#define YT_STRUCT 5
#define YT_ENUM 6
#define YT_U32 7
#define YT_U64 8
#define YT_I32 9
#define YT_OWN 10        /* any value: int64_t f(const YAML_NODE *value, YAML_NODE *to, STR *err) -> 0, or 1 and serde's words */

#ifdef __ASSEMBLER__
// The frame of a function of yaml.S and yaml_json.S: x23 to x28, and room from [sp, #64]
.macro YIN size
    stp x29, x30, [sp, #-\size]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
.endm
.macro YOUT size
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #\size
    ret
.endm
.macro WORDS label, text:vararg
\label: .asciz \text
.endm
#endif

#endif
