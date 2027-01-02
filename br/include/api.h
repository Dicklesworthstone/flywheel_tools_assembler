/* api.h: every function that one module offers another, as C prototypes. Tests in C include it; .S files are written to it.
 * The platform's C ABI. A status is 0 for "done", NOT_MINE for "not ported yet", and else what the comment says.
 * The module's owner may add lines to its part. Changing a line needs a word to whoever uses it. */
#ifndef BR_API_H
#define BR_API_H
#include <stdint.h>
#include "layout.h"
typedef struct { const uint8_t *p; uint64_t n; } STR;            /* p is 0 for a missing text */
typedef struct { STR part; uint64_t wide; } ASKED;               /* what br search looks for: without case, and whether it had letters outside ASCII */
typedef struct { int64_t sec; uint32_t ns; uint32_t zero; } DATE;
typedef struct ISSUE ISSUE;                                      /* I_*, ISSUE_SIZE bytes */
typedef struct DEP DEP;                                          /* D_*, DEP_SIZE bytes */
typedef struct COMMENT COMMENT;                                  /* C_*, COMMENT_SIZE bytes */
typedef struct SET SET;                                          /* S_*, SET_SIZE bytes */
typedef struct KEY KEY;                                          /* K_*, 16 bytes */
typedef struct SETUP SETUP;                                      /* SU_*, SU_SIZE bytes */
typedef struct LINE LINE;                                        /* L_*, L_SIZE bytes */
typedef struct DB DB;                                            /* include/db.h, lane 4 */
#ifndef BR_DB_H
typedef struct DB_VAL DB_VAL;                                    /* DV_*, 24 bytes */
typedef struct DB_ROW DB_ROW;                                    /* include/db.h, lane 4 */
#endif

/* rt.S */
void *arena_alloc(uint64_t size);                                /* zeroed, aligned to 16. It never returns 0 */
void out_bytes(const void *p, uint64_t n);                       /* behind the answer */
int64_t file_map(const char *path, STR *out);                    /* 0 or -errno */
const char *env_find(const char *name);                          /* env_find("TMPDIR="): the value, or 0 */
int64_t c_equal(const char *a, const char *b);                   /* 1 if they are the same text */

/* line.S, setup.S: lane 1. Command IDs (CMD_*) and option slots (OPT_*) are in include/line.h. */
typedef struct { const char *name; uint32_t takes_value; uint32_t slot; } OPTION;   /* "--limit" or "-n"; a 0 name ends a table */
int64_t line_read(void);                                         /* parses CLI as clap 4.6.7: 0 ok (sets CTX_FLAGS/CTX_CMD), 1 help (the page is the answer), 2 usage error (stderr in CTX_NOTE, CTX_CMD=0), or NOT_MINE */
/* help.S, unpack.S */
int64_t help_page(uint64_t cmd, uint64_t is_short);               /* the page as the answer: 1, or NOT_MINE */
int64_t help_sub_page(const char *usage);                        /* `br dep help help`: 1 */
void help_text(uint64_t cmd, uint64_t is_short, STR *out);       /* the page as it is, without values of the environment */
int64_t help_note(uint64_t cmd);                                 /* the short page as the message of a wrong line: 2, or NOT_MINE */
uint64_t clap_colored(uint64_t fd);                              /* does clap write colors to standard output (1) or standard error (2)? */
void clap_usage(const uint8_t *p, uint64_t n, STR *out);         /* "Usage: " and `br dep add [OPTIONS] ..` in clap's styles */
uint64_t ansi_strip(uint8_t *p, uint64_t n);                     /* as anstream takes escapes and control characters out, in place: the new length */
void unpack(const uint8_t *from, uint8_t *to, uint64_t want);    /* an LZ4 block of ours: at least `want` bytes. `to` has room for all and 16 more */
int64_t line_options(const OPTION *table, uint64_t skip, LINE *out);   /* legacy: words and options against a handler's own table */
int64_t line_cmd_id(void);                                       /* resolved CMD_* (0..101) from line_read(), or NOT_MINE */
int64_t line_command(uint64_t cmd, LINE *out);                   /* fills LINE (words + global and command options in CLI order) for CMD_* or CMD_ANY; updates CTX_FLAGS. 0 or NOT_MINE */
const char *line_value(const LINE *line, uint32_t slot);         /* asks for a value: last C string of `slot`, "" for a flag that is there, or 0 */
uint64_t line_flag(const LINE *line, uint32_t slot);             /* asks for a flag: how many times `slot` appeared (0 if absent, 1 for a flag, N for repeated/-v) */
uint64_t line_values(const LINE *line, uint32_t slot, const char ***out); /* asks for a list of values: arena array of C strings in CLI order into *out; returns count */
void text_lossy(const char *p, uint64_t n, STR *out);            /* bytes as String::from_utf8_lossy shows them */
const char *line_global(uint32_t slot);                          /* last value of a global option (OPT_DB..OPT_NO_COLOR) from line_read(), "" for a flag, or 0 */
int64_t setup_open(SETUP *out);                                  /* discovers tracker, parses metadata.json & 4-layer config, validates env/files (with policy compat guard) */
int64_t setup_open_base(SETUP *out);                             /* same as setup_open, without fault emission or policy.yaml / routes.jsonl refusal */
int64_t setup_open_fault(SETUP *out);                            /* same as setup_open with fault emission, without policy_setup_compat (for route-aware commands) */
int64_t setup_open_abroad(SETUP *out, const char *beads_dir_z);  /* the same, with br's error kept where it says NOT_MINE. SU_DB is 0 then if its settings can't be read */
int64_t setup_open_dir(SETUP *out, const char *beads_dir_z);     /* opens an explicit routed .beads directory (clears CLI/env db overrides, no policy_setup_compat) */
void env_unread(void);                                           /* setup.S: before a command begins: br panics over a variable that isn't UTF-8 */
void env_dies(void);
int64_t panic_later(const uint8_t *p, uint64_t n);               /* process.S: br panics instead of its answer. 0, or NOT_MINE */
int64_t panic_worded(void);                                      /* process.S: 1 if the words of a panic are known */
void panic_out(const uint8_t *p, uint64_t n);                    /* process.S: br panics, and ends */
uint64_t setup_no_fast_open(void);                               /* setup.S: 1 if BR_DISABLE_READ_ONLY_FAST_OPEN is set */
int64_t setup_settings(SETUP *out);                              /* only the folder and the settings, for cmd_vcs.S. SU_DB, SU_JSONL: the names in metadata.json. 0; 1 if the settings can't be read, or NOT_MINE, with br's error kept */
int64_t setup_settings_of(SETUP *out, const char *beads_dir);    /* the same for a folder that is known, quietly: 1: error_words says why */
uint64_t setup_dir_of_db(const char *path, STR *out);            /* the tracker's folder that a database's path names: 1, or 0 if it names none */
uint64_t setup_db_setting(STR *out);                             /* the database that db: or BD_DB names, as it is written there. 1, or 0 if none does */
void setup_opened_says(const STR *path, STR *out); /* "Opened fd for <external-path sha256=..> is not a regular file ..": br's words for a folder that it reads as a file */
uint64_t setup_jsonl_refused(void);         // setup.S: 1 if `sync` may not have the file outside the tracker's folder that is named
uint64_t setup_dir_shut(void);              // setup.S: 1 if the tracker's folder may not be searched
uint64_t setup_unreadable(void);                                  /* setup.S: behind a setup_open_fault that failed: 1 if br can't read the settings */
uint64_t setup_says_why(void); /* behind a setup_open_base that failed: 1 if setup_open_fault has br's words for it */
uint64_t setup_db_folder_gone(void); /* 1 if the folder of the opened tracker's database isn't there */
uint64_t setup_db_folder_named(void);
int64_t setup_db_gone_said(const SETUP *setup, STR *said);   // 1 and br's whole message if the folder of this database isn't there; 0; or NOT_MINE
int64_t setup_db_folder_error(const SETUP *setup, uint64_t locks);
int64_t setup_who_error(const STR *who, const STR *words);
uint64_t setup_db_spelled(void);
uint64_t setup_jsonl_by_db(void);
uint64_t setup_fell_back(void);
uint64_t setup_db_joined(const STR *beads, STR *out);
int64_t setup_open_said(SETUP *out);
int64_t db_lockable(SETUP *setup);
int64_t redirects_follow(const STR *start, STR *out); /* policy.S: routing::follow_redirects. 0 the folder; 7, 8 the words of br's error; or NOT_MINE */
int64_t setup_db_name(STR *out);                                 /* 1 if that is a name in the tracker's folder, 0 if none names one, NOT_MINE if it may be elsewhere */
int64_t setup_follow_redirects(const char *path, uint64_t path_n, STR *out); /* follows .beads/redirect chains (<=10 hops, cycle check); 1 ok, 0 err */
int64_t setup_cmd_is_routed(int64_t cmd_id);                     /* 1 if command follows routes.jsonl / mayor/town.json, else 0 */
int64_t setup_cmd_opens_storage(int64_t cmd_id);                 /* 1 if setup_open makes a database for this command where only issues.jsonl is there (write_makes_db), else 0 */
int64_t setup_cmd_is_write(int64_t cmd_id);                      /* 1 if the command changes the tracker, else 0 */
#define YAML_NULL   0
#define YAML_BOOL   1
#define YAML_SCALAR 2
#define YAML_SEQ    3
#define YAML_MAP    4
typedef struct YAML_NODE { uint64_t kind; uint64_t data; uint64_t len; uint64_t flags; } YAML_NODE;
typedef struct YAML_ENTRY { STR key; uint64_t is_str; uint64_t pad; YAML_NODE val; } YAML_ENTRY;
typedef struct YAML_KV { STR key; STR val; } YAML_KV;
int64_t yaml_parse(const uint8_t *p, uint64_t n, YAML_NODE *out); /* yaml.S: a file of settings, as serde_norway 0.9.42 reads it; 0, or -1 if it is broken or that isn't sure */
int64_t yaml_value(const uint8_t *p, uint64_t n, uint64_t tags, YAML_NODE *out, STR *err); /* the same with the crate's own words for an error: then 1. With tags they are nodes (yaml.h) */
int64_t yaml_has_tags(void);                                     /* did the text read last have a scalar with a tag of its own? */
int64_t yaml_typed(const uint8_t *p, uint64_t n, const uint64_t *shape, YAML_NODE *out, STR *err); /* the same as a type of br's own (YT_ in yaml.h), with serde's words */
int64_t yaml_twice(const YAML_NODE *value);                       /* is there a map in it with a key twice? */
int64_t policy_unknown(const uint8_t *p, uint64_t n, STR *out);   /* its keys that br doesn't know, sorted: out = {STR *, count}. 0, 1 if it isn't YAML, -1 */
int64_t policy_tree(const uint8_t *p, uint64_t n, YAML_NODE *out, STR *err); /* policy.S: policy.yaml's text by yaml_typed: only the fields that br knows */
uint64_t yaml_flatten(const YAML_NODE *doc, YAML_KV **out);      /* flattens Map/Scalar/Bool to dot-joined keys (as br's flatten_yaml) */
int64_t yaml_is_int128_rejected(const uint8_t *p, uint64_t n);   /* 1 if 65..128-bit integer rejected by serde_norway, else 0 */
int64_t yaml_diagnose_error(const uint8_t *p, uint64_t n, STR *out_msg); /* 1 and the crate's words if this text isn't YAML, else 0 */
int64_t yaml_json(const uint8_t *p, uint64_t n, STR *out);       /* yaml_json.S: YAML as JSON. 0, or 1 / 2 and the words of the YAML / JSON crate, or -1 */
int64_t yaml_is_usable_prefix(const uint8_t *p, uint64_t n);     /* 1 if br normalizes a non-empty issue_prefix from p[0..n], else 0 */
#define DB_PLACE_STANDARD 0
#define DB_PLACE_NAMED    1
#define DB_PLACE_EXTERNAL 2
int64_t setup_config_get(const char *key, STR *out);             /* canonical key lookup in merged 4-layer config; 1 if found, 0 else */
uint64_t setup_file_odd(const SETUP *setup);                     /* 1 if br may say something about issues.jsonl itself when it takes the prefix from it */
int64_t setup_no_db(void);                                       /* 1 if config/env/CLI enables no-db */
uint64_t routes_elsewhere(const SETUP *setup);                    /* 1 if an id of the line leads to another tracker, or if that can't be told */
uint64_t routes_first_elsewhere(const SETUP *setup);              /* the same for the first one */
int64_t routes_touched(const SETUP *setup);                    /* 0 if the issue touched last is this tracker's, or none is, else NOT_MINE */
int64_t touched_id(SETUP *setup, const char **id);             /* 1 and the id in .beads/last-touched, or 0 */
uint64_t setup_project(uint64_t i, STR *name, STR *path);        /* the i-th project that the configuration names. 1 or 2, or 0 if there is none */
uint64_t path_climbs(const uint8_t *p, uint64_t n);              /* 1 if a component of the path is ".." */
int64_t setup_external_projects(void);                           /* 1 if the configuration names the folder of another project */
int64_t setup_no_auto_import(void);                              /* 1 if config/env/CLI disables auto-import */
int64_t setup_no_auto_flush(void);                               /* 1 if config/env/CLI disables auto-flush */
int64_t setup_history_enabled(void);                             /* 1 if history enabled (default 1), 0 if disabled */
int64_t setup_lock_timeout(uint64_t *out);                       /* 1 if configured (CLI or config/env), writes ms into *out; else 0 */
int64_t setup_actor(STR *out);                                   /* 1 if trimmed non-empty actor configured in config/env; else 0 */
int64_t setup_display_color(void);                               /* -1 unset, 0 false, 1 true */
int64_t setup_retention_days(uint64_t *out);                     /* 1 if metadata.json sets non-zero deletions_retention_days; else 0 */
int64_t setup_inherited_enabled(void);                           /* 1 if BR_INHERITED_CONTEXT or config inherited_context.enabled */
int64_t setup_prefix_unusable(void);                             /* 1 if merged config sets an unusable issue_prefix/prefix */
int64_t setup_has_configured_prefix(void);                       /* 1 if any config file or BD_ISSUE_PREFIX/BD_PREFIX sets a prefix */
int64_t setup_jsonl_named(void);                                 /* 1 if BEADS_JSONL says where issues.jsonl is */
int64_t setup_db_place(void);                                    /* DB_PLACE_STANDARD, DB_PLACE_NAMED, or DB_PLACE_EXTERNAL */
uint64_t setup_source(STR *out);                                 /* out: the tracker's folder as it was found, before redirects. 1 if --db or a variable named it, 0 if it was found on the way up */
int64_t setup_has_cli_db(void);                                  /* 1 if --db was given on the command line */

/* policy.S: lane 1. Project policy (.beads/policy.yaml) and cross-project routing (routes.jsonl, mayor/town.json).
 * Rules: DISC-025, S41, S95, S99, S100 (slice 81), S101 (slice 82). Every exported function takes <= 5 arguments. */
typedef struct POLICY POLICY;                                    /* opaque arena-allocated parsed policy */
typedef struct ROUTES ROUTES;                                    /* opaque arena-allocated loaded routes (local + town) */

typedef struct {
    STR      name;              /* bare gate name, or "min_reviewers" when is_min_rev != 0 */
    uint64_t is_min_rev;        /* 1 for {min_reviewers: N}, 0 for bare gate name */
    uint64_t min_rev;           /* N when is_min_rev != 0 */
} POLICY_GATE_SPEC;             /* 32 bytes */

typedef struct {
    STR               from_status; /* trimmed from-status */
    STR               to_status;   /* trimmed to-status */
    POLICY_GATE_SPEC *specs;       /* merged deduplicated specs for the concrete issue */
    uint64_t          nspecs;
} POLICY_GATE_TRANS;            /* 48 bytes */

typedef struct {
    STR      gate;              /* recorded gate name */
    STR      provider;          /* recorded provider name */
    uint64_t passed;            /* 1 pass, 0 fail */
} POLICY_GATE_VERDICT;          /* 40 bytes */

typedef struct {
    STR        name;            /* status or group name as written in policy.yaml */
    uint64_t   is_group;        /* 0 = status, 1 = group */
    const STR *statuses;        /* member statuses (lowercased trimmed) */
    uint64_t   nstatuses;
    int64_t    soft;            /* -1 if unset, else >= 1 */
    int64_t    hard;            /* -1 if unset, else >= 1 */
} POLICY_CAP_RULE;              /* 56 bytes */

typedef struct {
    POLICY_CAP_RULE *rules;     /* repository status rules (key order), then group rules (key order) */
    uint64_t         nrules;
    const STR       *providers; /* authorized exemption providers */
    uint64_t         nproviders;
    STR              counting_mode; /* "all", "leaf_work", "roots", "weighted" */
    uint64_t         active;    /* 1 if any capacity rule/scope/admission configured */
    uint64_t         has_acting_scopes; /* 1 if actor/harness/session scope configured */
    uint64_t         has_other_scopes;  /* 1 if repository/assignee/subtree scope configured */
    uint64_t         require_expiry;    /* 1 if exemptions.require_expiry: true */
    int64_t          max_ttl_sec;       /* -1 if unset, else max_ttl_seconds */
} POLICY_CAP_INFO;              /* 88 bytes */

typedef struct {
    STR issue_id;
    STR from_status;            /* p == 0 for initial creation */
    STR to_status;
    STR issue_type;             /* p == 0 -> default "task" */
    STR current_assignee;       /* p == 0 if none */
    STR prospective_assignee;   /* p == 0 if none */
} POLICY_CAP_MOVE;              /* 96 bytes */

typedef struct {
    STR issue_id;
    STR actor;                  /* p == 0 if none */
    STR harness;                /* p == 0 if none */
    STR session;                /* p == 0 if none */
} POLICY_CAP_OCC;               /* 64 bytes */

typedef struct {
    STR      issue_id;
    STR      kind;              /* "status" or "group" */
    STR      name;              /* status or group name */
    STR      provider;
    int64_t  expires_sec;       /* INT64_MIN if no expiry, else UTC seconds since 1970 */
    uint64_t ended;             /* 1 if revoked/ended, else 0 */
} POLICY_CAP_EXEMPT;            /* 80 bytes */

typedef struct {
    const SET               *set;       /* current tracker issues (for status, type, assignee, parent-child) */
    const POLICY_CAP_MOVE   *moves;
    uint64_t                 nmoves;
    const POLICY_CAP_OCC    *occ;       /* capacity_occupancy rows (may be 0) */
    uint64_t                 nocc;
    const POLICY_CAP_EXEMPT *exempts;   /* capacity_exemptions rows (may be 0) */
    uint64_t                 nexempts;
    STR                      actor;     /* acting actor (may be empty) */
    STR                      harness;   /* acting harness (p == 0 if none) */
    STR                      session;   /* acting session (BR_SESSION, p == 0 if none) */
    int64_t                  now_sec;   /* current UTC seconds since 1970 */
} POLICY_CAP_CTX;               /* 112 bytes */

typedef struct {
    STR      issue_id;
    STR      from_status;       /* p == 0 for <initial> */
    STR      to_status;
    STR      capacity_kind;     /* "status", "group", "admission_status", "admission_group" */
    STR      capacity_name;
    STR      scope;             /* "repository", "actor", "assignee", "harness", "session", "subtree" */
    STR      scope_key;         /* p == 0 for repository */
    STR      counting_mode;     /* "all", "leaf_work", "roots", "weighted" */
    int64_t  agg_excluded;      /* -1 if none */
    int64_t  exempt;            /* -1 if none */
    uint64_t current;
    uint64_t prospective;
    int64_t  soft_limit;        /* -1 if none */
    int64_t  hard_limit;        /* -1 if none */
    STR      policy_path;
    STR      warning_text;      /* formatted soft-limit warning display text */
    STR      warning_json;      /* formatted compact JSON CapEvidence object */
} POLICY_CAP_WARN;              /* 224 bytes */

typedef struct {
    STR        id;
    STR        from_status;     /* normalized br status */
    STR        to_status;       /* normalized br status */
    STR        issue_type;      /* issue_type after change (empty -> "task") */
    STR        acceptance;      /* acceptance_criteria after change */
    STR        prerequisites;   /* prerequisites after change */
    STR        description;     /* for close_policy AC scan */
    STR        design;          /* for close_policy AC scan */
    STR        notes;           /* for close_policy AC scan */
    const STR *labels;          /* labels after change */
    uint64_t   nlabels;
    uint64_t   priority;        /* priority after change */
    STR        comment;         /* --transition-comment (or "Reopened: <reason>"), p == 0 if none */
    uint64_t   has_comment_flag;/* 1 if --transition-comment was passed explicitly (even if blank) */
} POLICY_MOVE_CTX;              /* 192 bytes */

typedef struct {
    const POLICY_MOVE_CTX *move;
    STR                    reason;      /* --reason (p == 0 if absent) */
    STR                    close_actor; /* actor closing the issue */
    STR                    in_progress_actor; /* last actor who set in_progress (p == 0 if none) */
    const STR             *deferred_dependents; /* IDs of deferred issues blocked by this issue */
    uint64_t               ndef_deps;
} POLICY_CLOSE_CTX;             /* 72 bytes */

typedef struct {
    STR       beads_dir;        /* resolved canonical target .beads/_beads path (NUL-terminated) */
    uint64_t  is_local;         /* 1 if same tracker as local SU_DIR */
    uint64_t *indices;          /* original indices into caller's ids[] */
    uint64_t  count;
} ROUTE_GROUP;                  /* 40 bytes */

#define PMF_CHECK_GRAPH         1   /* also check S100 workflow.transitions + class_transitions */
#define PMF_HAS_DB_GATE_HISTORY 2   /* there are rows in gate_result_history: read them in the database that policy_results_in named */
#define PMF_CHECK_SAME_COMMENT  4   /* reject --transition-comment on same-status update (S101.4) */

/* Loading, warnings, paths & Unicode lowercasing */
int64_t  policy_canonical_path(const char *path, STR *out);      /* canonical absolute path (NUL-terminated in arena); 0 or NOT_MINE */
void     policy_uni_lower(const uint8_t *p, uint64_t n, STR *out); /* exact Rust Unicode 17.0 str::to_lowercase() into arena */
void     policy_norm_status(const uint8_t *p, uint64_t n, STR *out); /* br Status::from_str: uni_lower + "inprogress" -> "in_progress" */
int64_t  policy_load(const SETUP *setup, POLICY **out);          /* loads/validates policy.yaml; 0 ok (+ warns unknown keys once), 1..8 emitted error, or NOT_MINE */
int64_t  policy_load_quiet(const SETUP *setup, POLICY **out);    /* loads/validates without emitting errors/warnings; 0 ok, 1 invalid, or NOT_MINE */
int64_t  policy_sync(SETUP *setup);                               /* policy.yaml for sync: 0, or br's error after what br has done by then */
int64_t  policy_setup_compat(const SETUP *setup);                /* internal: setup_open compatibility guard for legacy unaware commands */
void     policy_warn_unknown(const POLICY *pol);                 /* emits GH #515 unknown-key stderr warning to CTX_NOTE (at most once per process) */
uint64_t policy_unknown_keys(const POLICY *pol, const STR **out);/* sorted deduped unknown key paths (for doctor) */

/* Status groups & workflow statuses (lanes 3, 5, 6: list, ready, coordination, scheduler, all writes) */
uint64_t policy_is_strict(const POLICY *pol);                    /* 1 if workflow.strict: true */
uint64_t policy_statuses(const POLICY *pol, const STR **out);    /* configured workflow.statuses */
uint64_t policy_allows_status(const POLICY *pol, const uint8_t *st, uint64_t n); /* 1 if !strict || empty || declared (Unicode ci) */
uint64_t policy_status_declared(const POLICY *pol, const uint8_t *st, uint64_t n); /* 1 if declared in workflow.statuses (Unicode ci) */
int64_t  policy_validate_status(const POLICY *pol, const uint8_t *st, uint64_t n); /* 0 ok, or emits VALIDATION_FAILED("status") -> 4 */
int64_t  policy_ready_statuses(const POLICY *pol, const STR **out, uint64_t *count_out, uint64_t *is_default_out); /* 0 ok (default ["open"]), or VALIDATION_FAILED -> 4 */

/* Allowed moves, transitions & entry routes (S100: update, create, q, close, reopen, defer, undefer, epic) */
int64_t  policy_check_transition(const POLICY *pol, const STR *from, const STR *to, const STR *issue_type); /* 0 ok, or VALIDATION_FAILED("status") -> 4 */
int64_t  policy_check_initial(const POLICY *pol, const STR *to, const STR *labels, uint64_t nlabels, int64_t has_related); /* 0 ok, or VALIDATION_FAILED -> 4 */

/* Required fields & workflow gates (S95.2/S95.3/S101: update, close, reopen, defer, undefer, epic, gate list/report) */
uint64_t policy_has_gates(const POLICY *pol);                    /* 1 if workflow.gates non-empty */
uint64_t policy_has_required_fields(const POLICY *pol);          /* 1 if workflow.required_fields non-empty */
uint64_t policy_gate_rules_for_status(const POLICY *pol, const POLICY_MOVE_CTX *ctx, POLICY_GATE_TRANS **out); /* gate list gated_transitions */
uint64_t policy_required_gates(const POLICY *pol, const POLICY_MOVE_CTX *ctx, POLICY_GATE_SPEC **out); /* merged specs for from -> to */
uint64_t policy_gate_spec_satisfied(const POLICY_GATE_SPEC *spec, const POLICY_GATE_VERDICT *verdicts, uint64_t nverdicts); /* 1 or 0 */
void     policy_results_in(DB *db);                               /* where policy_check_move finds what `gate report` stored */
int64_t  policy_check_move(const POLICY *pol, const POLICY_MOVE_CTX *ctx, uint64_t flags, STR **bypassed_out, uint64_t *nbypassed_out); /* 0 ok, 4 POLICY_VIOLATION/VALIDATION, or NOT_MINE. bypassed: n gates, and behind them n messages */

/* Close policy (S41.10, S101.7, S101.8: close) */
uint64_t policy_allow_bypass(const POLICY *pol);                 /* 1 if allow_bypass (default 1), 0 if false */
uint64_t policy_is_capturing(const POLICY *pol);                 /* 1 if close_policy.attribution.tier == "capture" */
uint64_t policy_is_close_recorded(const POLICY *pol);            /* 1 if br writes close_metadata row */
int64_t  policy_check_close(const POLICY *pol, const POLICY_CLOSE_CTX *ctx, STR **bypassed_out, uint64_t *nbypassed_out); /* 0 ok, 4 POLICY_VIOLATION, or NOT_MINE */
int64_t  policy_close_words(const POLICY *pol, const POLICY_CLOSE_CTX *ctx, STR out[2]); /* the same without an error: the summary, and the violations as a JSON list. Both empty: nothing against it */
struct CLOSEQ;                                                   /* closeq.h */
int64_t  close_weighed(const struct CLOSEQ *question);           /* cmd_close.S: `close_policy` alone, for one issue: 0, the error's status or NOT_MINE */

/* Workflow capacity (S95.5, S99.2: update, close, create, coordination, capacity) */
uint64_t policy_has_capacity(const POLICY *pol);                 /* 1 if workflow.capacity active */
void     policy_capacity_info(const POLICY *pol, POLICY_CAP_INFO *out); /* rules/providers/scopes for coordination & capacity */
uint64_t policy_capacity_rows(const POLICY *pol, const POLICY_CAP_CTX *ctx, POLICY_CAP_WARN **rows); /* how full each limit is: how many rows. ctx: capacity_context, and no moves */
int64_t  policy_check_capacity(const POLICY *pol, const POLICY_CAP_CTX *ctx, POLICY_CAP_WARN **warns_out, uint64_t *nwarns_out); /* 0 ok (+ warns), 4 WORKFLOW_CAPACITY_EXCEEDED, or NOT_MINE */
void     policy_sort_capacity(const POLICY_CAP_CTX *ctx, POLICY_CAP_WARN *warns, uint64_t count);   /* the order in which `update` says them */
struct CAPQ;                                                     /* capacity.h */
int64_t  capacity_check(struct CAPQ *q);                         /* capacity.S: several issues that move to one status. 0, the status of an error, or NOT_MINE */
void     capacity_say(const POLICY_CAP_WARN *warns, uint64_t count, uint64_t rich);   /* the soft limits that were reached, behind the answer's lines */
void     capacity_json(const POLICY_CAP_WARN *warns, uint64_t count);   /* ,"warnings":[..] or nothing */
void     warning_rich(const STR *text);                          /* br's ctx.warning on a terminal */
void     said_rich(uint64_t out_len, uint64_t kind);             /* the line put out since then, as ctx.info 0, success 1, warning 2, error 3 on a terminal */

/* Cross-project routing (routes.jsonl, mayor/town.json) */
int64_t  routes_load(const SETUP *setup, ROUTES **out);          /* loads/validates local + town routes.jsonl; 0 ok, 7/8 emitted error, or NOT_MINE */
int64_t  routes_resolve_one(const ROUTES *routes, const STR *id, STR *target_beads_dir, uint64_t *is_local_out); /* 0 ok, 7 Redirect target not found, or NOT_MINE */
int64_t  routes_group_ids(const ROUTES *routes, const STR *ids, uint64_t nids, ROUTE_GROUP **groups_out, uint64_t *ngroups_out); /* 0 ok, 7 err, or NOT_MINE */

/* kern.S, text.S: lane 2 */
uint64_t k_plain(const uint8_t *p, uint64_t n);                  /* how many bytes from the start are no quote, backslash or control */
uint64_t k_ascii(const uint8_t *p, uint64_t n);                  /* how many bytes from the start are below 128 */
uint64_t k_line(const uint8_t *p, uint64_t n);                   /* how many bytes from the start are no \n */
uint64_t k_utf8(const uint8_t *p, uint64_t n);                   /* 1 if it is UTF-8 as Rust's str takes it, else 0 */
uint64_t k_equal(const uint8_t *p, const uint8_t *q, uint64_t n);   /* 1 or 0 */
int64_t k_compare(const STR *a, const STR *b);                   /* below 0, 0, above 0: byte order, then length */
uint32_t k_hash(const uint8_t *p, uint64_t n);
uint64_t k_has(const uint8_t *p, uint64_t n, const uint8_t *part, uint64_t m);   /* find.S: 1 if the part, in small letters, is in it */
void out_quoted(const uint8_t *p, uint64_t n);                   /* a JSON string with its quotes, as serde_json writes it */
void out_u64(uint64_t value);
void out_i64(int64_t value);
int64_t bypass_text(const DB_VAL *row, STR *out);               /* what a line says of a row of close_metadata: empty if nothing was bypassed */
int64_t json_unescape(const uint8_t *p, uint64_t n, STR *out);   /* the inside of a JSON string. NOT_MINE if it is malformed */
int64_t date_read(const uint8_t *p, uint64_t n, DATE *out);
void out_date(const DATE *date);                                 /* as specs/Dates.antt `shown`, without quotes */

/* dates.S: lane 2. Flexible CLI dates (--due, --defer, --until, --since, --expires), time zones (TZ, /etc/localtime),
 * and SQLite datetime('now') rounding (S2.6, S7.3, S28.6, S29.8, S30.8, S31.1, S77.1, DISC-030, DISC-068). */
#define DATE_OK            0   /* valid 4-digit year (0000..9999) UTC DATE written to *out */
#define DATE_ERR_FORMAT    1   /* invalid time format (try: +1h, -7d, tomorrow, next-week, or 2025-01-15) */
#define DATE_ERR_UNIT      2   /* invalid unit (use m, h, d, w) */
#define DATE_ERR_RANGE     3   /* relative duration is out of supported range */
#define DATE_ERR_DST       4   /* invalid local time around DST transition */
#define DATE_ERR_YEAR      5   /* valid chrono DateTime<Utc> outside 0000..9999 (*out still set; date_format_chrono gives br's CONFIG_ERROR text) */
#define DATE_ERR_NO_ZONE   6   /* zoneless date/keyword needs local timezone, and neither TZ nor /etc/localtime loaded (DISC-068) */
#define TZ_SIZE          128   /* opaque loaded timezone struct (arena-backed transitions + POSIX rule) */
typedef struct TZ { uint64_t raw[16]; } TZ;
int64_t tz_load(TZ *out);                                        /* loads local zone from TZ (zoneinfo or POSIX) else /etc/localtime; 0 or NOT_MINE */
int64_t tz_parse_posix(const uint8_t *p, uint64_t n, TZ *out);   /* parses a POSIX TZ rule string; 0 or NOT_MINE */
int64_t tz_parse_tzif(const uint8_t *p, uint64_t n, TZ *out);    /* parses TZif v1/v2/v3 bytes; 0 or NOT_MINE */
int64_t tz_offset_at(const TZ *tz, int64_t utc_sec);             /* UTC offset in seconds (east positive) at utc_sec */
int64_t tz_local_to_utc(const TZ *tz, int64_t local_sec, int64_t *utc_out); /* br local->UTC (ambiguous -> latest; gap -> +1h -> latest; else -1) */
int64_t date_is_local(const uint8_t *p, uint64_t n);             /* 1 if trimmed input is plain YYYY-MM-DD or day keyword (today/yesterday/tomorrow/next-week/nextweek), else 0 */
int64_t date_parse_rfc3339(const uint8_t *p, uint64_t n, DATE *out); /* strict CLI RFC 3339 (including :00 offset seconds); 0 or NOT_MINE */
int64_t date_parse_flexible(const uint8_t *p, uint64_t n, const DATE *now, const TZ *tz, DATE *out); /* now==0 reads g_ctx clock; tz==0 auto-loads via tz_load if needed; returns DATE_OK or DATE_ERR_* */
int64_t date_emit_error(int64_t err, const char *field, const DATE *out_date); /* emits br's exact VALIDATION_FAILED or CONFIG_ERROR for DATE_ERR_*, returning br exit status, or NOT_MINE for DATE_ERR_NO_ZONE */
void date_format_chrono(const DATE *date, STR *out);             /* formats any chrono UTC DATE (including years <0 or >9999 with +/-YYYY, +00:00 suffix) into arena */
int64_t date_database_second(const DATE *now, int64_t *sec_out); /* S7.3/DISC-030: SQLite datetime('now') rounded UTC second (1970..9999); 0 or NOT_MINE */

/* jsonv.S: lane 2. serde_json::Value DOM, strict parser (depth 128, preserve_order, exact line/col errors),
 * canonical writer, and exact f64 decimal parsing + zmij/serde_json shortest round-trip formatting (S2.3, S31.6, S46). */
#define JV_NULL   0
#define JV_BOOL   1              /* a = 0 or 1 */
#define JV_U64    2              /* a = uint64_t */
#define JV_I64    3              /* a = int64_t (negative; -0 is JV_F64 -0.0) */
#define JV_F64    4              /* a = uint64_t IEEE-754 finite f64 bit pattern */
#define JV_STR    5              /* a = const uint8_t * (unescaped UTF-8), b = byte length */
#define JV_ARRAY  6              /* a = JSONV *, b = element count */
#define JV_OBJECT 7              /* a = JSONV_KV *, b = entry count (insertion order, deduped to last value) */
typedef struct JSONV { uint64_t kind; uint64_t a; uint64_t b; } JSONV;             /* 24 bytes */
typedef struct JSONV_KV { STR key; JSONV val; } JSONV_KV;                          /* 40 bytes */
typedef struct JSONV_ERR { STR msg; uint64_t line; uint64_t col; } JSONV_ERR;      /* 32 bytes */
int64_t f64_parse(const uint8_t *p, uint64_t n, uint64_t *bits_out);               /* exact decimal -> IEEE-754 f64 bits; 0 or -1 */
uint64_t f64_format(uint64_t bits, uint8_t *buf);                                  /* finite f64 bits -> serde_json/zmij ASCII into buf[32]; len or 0 */
int64_t jsonv_parse(const uint8_t *p, uint64_t n, JSONV *out, JSONV_ERR *err);     /* strict serde_json::Value; 0 ok, 1 error (*err filled) */
void jsonv_write(const JSONV *v);                                                  /* appends compact canonical JSON to g_ctx out buffer */
int64_t jsonv_canonical(const uint8_t *p, uint64_t n, STR *out, JSONV_ERR *err);   /* parse + compact canonical JSON in arena (NUL-terminated); 0 or 1 */
const JSONV *jsonv_get(const JSONV *obj, const uint8_t *key, uint64_t key_n);      /* object key lookup; value ptr or 0 */

/* sha256.S: lane 2 */
void sha256(const uint8_t *p, uint64_t n, uint8_t out[32]);
void jsonl_content_hash(const uint8_t *p, uint64_t n, uint8_t out[32]);
void hex32(const uint8_t in[32], uint8_t out[64]);

/* jsonl.S, record.S: lane 3 */
int64_t jsonl_read(const STR *file, SET *out);                   /* every line, with labels, dependencies and comments */
int64_t set_find(const SET *set, const uint8_t *p, uint64_t n);  /* an index, or -1. It never means NOT_MINE */
void out_as_note(uint64_t from);                                 /* what was put out since that length goes to standard error instead */
void out_as_note_first(uint64_t from);                           /* the same, but written before the answer: it matters where both go to one place */
void out_clean(const uint8_t *p, uint64_t n, uint64_t has_lines);  /* control characters as escapes; with has_lines not \t and \n */
void out_status_icon(const uint8_t *p, uint64_t n);
int64_t issue_text(const ISSUE *issue, uint64_t offset, STR *out); /* a text of it, without the escapes of a line; 0 or NOT_MINE */
uint64_t link_kind(const uint8_t *p, uint64_t n);                 /* a DEP's type: 1 blocks, 2 is parent-child, 0 does nothing */
int64_t natural_read(const char *digits, uint64_t *out);         /* 0 or NOT_MINE */
int64_t priorities_read(const char *word, uint32_t *bits);       /* adds those of "0-1,P3"; 0 or NOT_MINE */
int64_t priority_filter(const char *const *values, uint64_t count, uint32_t *bits);   /* cmd_list.S: all of --priority. No bit: nothing asked for. 0, a status after br's message, or NOT_MINE */
KEY *keys_sorted(KEY *keys, uint64_t count, const ISSUE *issues);
int64_t text_width(const uint8_t *p, uint64_t n);                 /* uni.S: columns, as br's own code counts them. Never NOT_MINE */
int64_t out_wrapped(const uint8_t *p, uint64_t n, uint64_t width); /* a clean text, broken into lines; 0 or NOT_MINE */
uint64_t white(const uint8_t *p, const uint8_t *end);            /* bytes of the white character there, or 0 */
const uint8_t *skip_white(const uint8_t *p, const uint8_t *end);
int64_t out_fields(const ISSUE *issue);                          /* {"id":.. up to the labels, without the bracket at the end */

/* toon.S: the orchestrator */
uint64_t format_env(void);                                       /* F_JSON, F_JSON | F_TOON, F_CSV or 0: what the environment alone asks for */
uint64_t format_flags(uint64_t flags);                           /* line_read asks it: F_JSON, F_TOON as --format and the environment say */
int64_t toon_finish(void);                                       /* main.S asks it: with F_TOON the answer becomes TOON. A command does nothing for TOON */
int64_t toon_answer(uint64_t is_list, uint64_t has_stats);       /* the JSON that was put out becomes TOON; is_list: as the page of `list`. 0, or NOT_MINE if it is no JSON */

/* db.S, store.S: lane 4. The commands use only issue_*, which read the database, or the file with --no-db. */
int64_t db_open(const char *path, DB *out);                      /* the pending database if there is one for this path and nobody has written since */
uint64_t pages_all_taken(const DB *db);                          /* 1 if each page is in one tree of the schema or on the list of free pages, once */
int64_t db_witness_fits(const DB *db);                           /* 0 if its word for its schema fits the header's cookie, else NOT_MINE */
int64_t db_open_image(const char *path, DB *out, const STR *image);   /* image 0: always the file */
typedef struct PAGER PAGER;
int64_t pending_set(SETUP *setup, PAGER *pager);                 /* import.S, under the locks: this is the database now, in memory. 0 or NOT_MINE */
int64_t pending_settle(void);                                    /* main.S: writes what is still pending once the command has its answer. 0 or NOT_MINE */
void store_look(const SETUP *setup, uint8_t out[LOOK_SIZE]);     /* what a commit by anybody changes */
int64_t trees_check(DB *db, uint64_t is_strict);                 /* before a write: 0 if the list of free pages, and with is_strict the first page of each tree, is sound, or NOT_MINE */
void fault_keep(int64_t status, uint64_t out_len);               /* errors.S: the error just made (CTX_OUT_LEN before it) is given out if the command ends with NOT_MINE */
void json_pretty(const uint8_t *p, uint64_t n);                       /* cmd_schema.S: puts sound, compact JSON out with line ends and spaces, as serde_json's to_string_pretty */
void out_taken(uint64_t out_len, STR *text);                     /* errors.S: what was put out since then, as a text of its own */
int64_t omitted_ids_read(const STR *raw, STR *out);             /* import.S: the ids of the metadata row import_omitted_ids, {STR *, how many}. 0, or NOT_MINE where br can't read them */
int64_t jsonl_full_path(const SETUP *setup, STR *out);           /* import.S: issues.jsonl as br's errors say it: BEADS_JSONL as it's spelled, else with the whole name of its folder. 0 or NOT_MINE */
int64_t autosync_skips(const SETUP *setup);                      /* autosync.S: 1 if .sync.lock is somebody else's, so that `br` leaves its import out */
int64_t autosync_due(void);                                      /* autosync.S: 1 if `br` looks at issues.jsonl at the start of this command */
int64_t autosync_settle(uint64_t status);                        /* main.S, at the end: the lock's file. 0 or NOT_MINE */
void setup_leave_import(void);                                   /* setup.S: as with --no-auto-import from here on */
uint64_t import_locks(const SETUP *setup);                    /* write.S: HOLD_* for an import before a command */
int64_t rows_open(SETUP *setup);                                 /* write.S: 0 if the database's rows may answer. Imports before that, if it has to */
int64_t store_ready(DB *db, SETUP *setup);                       /* 0: the rows may answer */
SET *rows_set(SETUP *setup);                                     /* store.S asks it: every issue of the database, or 0 */
int64_t store_unchanged(void);                                   /* main.S, before the answer goes out: 0 if no commit came between */
typedef struct { STR id, reasons; } WAIT;                        /* a row of blocked_issues_cache: reasons is a JSON list of texts */
int64_t store_waits(SETUP *setup, WAIT **out, uint64_t *count);  /* 1 if `br` works out by itself who waits */
int64_t issue_one(SETUP *setup, const uint8_t *id, uint64_t n, ISSUE *out);   /* 0, 1 if there is none, NOT_MINE. Everything of it */
int64_t issue_brief(SETUP *setup, const uint8_t *id, uint64_t n, ISSUE *out);   /* as issue_one, perhaps without labels, links, comments */
int64_t issue_all(SETUP *setup, SET *out);                       /* every issue that isn't a tombstone or is, with labels and dependencies */
void *said_new(uint64_t usable);                                 /* saidset.S: the set of issues with the word in a comment, as br's engine builds it, with its mistake */
int64_t said_add(void *said, const STR *id);                     /* one more such comment, in the order of their numbers. 0 or NOT_MINE */
void said_prune(const void *said, const SET *set, uint8_t *marks);   /* no mark for the issues that br doesn't find */
uint64_t *said_sort(uint64_t *pairs, uint64_t count, uint64_t *room);   /* pairs of a number and anything, by the number. In one of the two rooms */
int64_t issue_said(SETUP *setup, const SET *set, const ASKED *part, uint8_t *marks);   /* marks each issue with the part in a comment */
int64_t issue_dependents(SETUP *setup, const uint8_t *id, uint64_t n, DEP **out, uint64_t *count);   /* the DEPs whose target it is */

/* rt.S, what a write needs of the system. Each gives a result of 0 and up, or -errno. The program handles no signals,
 * so no call comes back interrupted. The numbers (LOCK_*, F_*LCK, E_*, AT_FDCWD) are in sysdef.h. */
int64_t sys_open(const char *path, uint64_t flags, uint64_t mode);
/* inplace.S: a commit into the database's own file */
int64_t commit_in_place(PAGER *pager, SETUP *setup, char *path, const char *dir, const void *file);   /* 0 done, alone. 1 a new file is the way. 2 done, the -wal stays. -E_BUSY_DB, -errno: nothing is changed */
void commit_new_log(PAGER *pager, SETUP *setup, char *path, const char *dir); /* a new beads.db is in its place: its empty -wal, and the -shm */
void commit_in_place_end(void);                                  /* behind the first and the third: gives the locks back */
int64_t error_peers(void);                          /* br's words where it needs the database alone, and another br has it open: 7 */
int64_t error_busy(void);                                        /* errors.S: br's error for -E_BUSY_DB, for who has no number to give to error_os and error_io. The exit status */
int64_t sys_mmap_at(void *where, uint64_t n, uint64_t prot, uint64_t flags);   /* memory of no file, at that place. Where it is, or -errno. Not on Windows */
void commit_mark_db(char *path, uint64_t n, uint64_t new);       /* the engine's own files beside a database that has none of them yet */
int64_t commit_ahead(PAGER *pager, SETUP *setup, HOLD *hold);    /* commit.S: for what writes other files before its pager_commit: waits for SQLite's own lock, and keeps it for that. 0 or -errno */
void stamp_db(DB *db, const char *path, const STR *image);       /* db_open_image, before it reads: which file it is */
void stamp_index(DB *db);                                        /* and behind it: the header of its -shm */
int64_t commit_put_file(const void *file, const char *tmp, PAGER *pager, uint8_t *wbuf);   /* commit.S: issues.jsonl into its place, its rows into the pages, and with tmp into that file. 0 or -errno */
void commit_first_page(uint8_t *page, uint64_t page_count, const PAGER *pager);   /* commit.S: what the header of the file says, on a copy of page 1 */
int64_t sys_close(int64_t fd);
int64_t sys_read(int64_t fd, void *p, uint64_t n);
int64_t sys_write(int64_t fd, const void *p, uint64_t n);
int64_t sys_fstat(int64_t fd, void *stat);                       /* STAT_* in sysdef.h */
int64_t sys_statat(int64_t folder, const char *name, void *stat);   /* no link is followed */
void sys_clock(uint64_t now[2]);                                 /* seconds and nanoseconds since 1970 */
int64_t write_all(int64_t fd, const uint8_t *p, uint64_t n);     /* all of it. 0 or -errno */
int64_t sys_stat(const char *path, void *stat);                  /* follows links. sys_statat(AT_FDCWD, ..) doesn't */
int64_t sys_rename(const char *from, const char *to);
int64_t sys_rename_ex(const char *from, const char *to, uint64_t flags); /* RENAME_F_NOREPLACE or RENAME_F_EXCHANGE */
int64_t sys_unlink(const char *path);
int64_t sys_mkdir(const char *path, uint64_t mode);
int64_t sys_chmod(const char *path, uint64_t mode);
int64_t sys_fsync(int64_t fd);                                   /* on macOS down to the disk (F_FULLFSYNC), as Rust's sync_all does */
int64_t sys_ftruncate(int64_t fd, uint64_t size);
int64_t sys_pread(int64_t fd, void *p, uint64_t n, uint64_t at);
int64_t sys_pwrite(int64_t fd, const void *p, uint64_t n, uint64_t at);
int64_t sys_realpath(const char *path, char out[1024]);          /* macOS only: 0 or -errno */
int64_t sys_getcwd(char *p, uint64_t cap);                       /* Linux only: length with the NUL, or -errno */
int64_t sys_flock(int64_t fd, uint64_t how);                     /* LOCK_*. With LOCK_NB: -EWOULDBLOCK if somebody has it */
#ifdef OS_WIN
void lock_key(const uint8_t *p, uint64_t n, uint64_t tag, STR *out);            /* `tag` bytes as they are, and the whole path behind them as br hashes it on Windows: UTF-16, \\?\C:\.. */
void lock_sha256(const uint8_t *p, uint64_t n, uint8_t *digest, uint64_t tag);  /* its SHA-256. LOCK_SHA256 in asm.h */
#endif
int64_t sys_range_taken(int64_t fd, uint64_t kind, uint64_t from, uint64_t n);  /* 1 if another process has a lock that such a one would have to wait for, 0, or -errno. Takes none. Not on Windows */
int64_t wal_moving(const char *db, uint64_t n);     /* wal.S: 1 if another program has the -shm of this database open, after a moment's wait: then what didn't fit together may do so now. 0 once it has said so for two seconds */
int64_t sys_range_lock(int64_t fd, uint64_t kind, uint64_t from, uint64_t n);   /* fcntl(F_SETLK) on bytes, as SQLite does: F_RDLCK, F_WRLCK, F_UNLCK. Doesn't wait. On macOS it and a flock of the same file see each other */
int64_t sys_readlink(const char *path, char *p, uint64_t cap);
int64_t sys_symlink(const char *target, const char *linkpath);
int64_t sys_self_exe(char *buf, uint64_t cap);                   /* NUL-terminated path to own executable: len or -errno */
int64_t sys_getpid(void);
int64_t line_id(const uint8_t *p, uint64_t n, STR *id);              /* export.S: the id of a line of issues.jsonl, as it stands there. 0 or NOT_MINE */
void stamp_text(const DATE *when, uint8_t out[25]);               /* file.S: YYYYMMDD_HHMMSS_NNNNNNNNN, as in the names of copies */
int64_t sys_sleep(uint64_t milliseconds);
int64_t sys_rows(int64_t fd);                                    /* and how high: 0 or less if nobody knows */
int64_t sys_columns(int64_t fd);                                 /* how wide the terminal is, 0 and up */
uint64_t sys_error_text(int64_t error, STR *out);                 /* Windows: what the system says of its last error of this kind, and its own number; 0 if it has no words */
int64_t sys_random(void *p, uint64_t n);                         /* n up to 256 */

/* ---- Writing. The order of a write command (write.S):
 *   1. read and check everything, as a read does. Anything odd: NOT_MINE, and nothing is touched.
 *   2. hold_take. Then read again under the locks, since another process may have written. NOT_MINE is still possible.
 *   3. work out the new issue, the new file and the new pages in memory. NOT_MINE is still possible.
 *   4. history_keep, pager_commit, file_put, last_touched, in br's order. From here on there is no NOT_MINE: an error is br's error.
 *   5. hold_drop, and the answer. */

/* file.S: lane 2. HOLD_* and its size are in include/hold.h, which lane 2 writes */
typedef struct HOLD HOLD;
int64_t hold_take(SETUP *setup, uint64_t kind, HOLD *out);       /* br's locks in br's order, waiting as --lock-timeout says (S12.10, S13.7). 0, NOT_MINE, or a status after br's own error is put out */
void hold_drop(HOLD *hold);
int64_t file_setup_fault(SETUP *setup, int64_t cmd_id, uint64_t ctx_flags, uint64_t extra); /* preflight lock/folder/recovery fault via fault_keep; 1 if kept, 0 if untouched */
int64_t file_quarantine_orphans(const SETUP *setup);             /* moves readable regular orphan DB sidecars to .br_recovery/<name>.orphaned-sidecar when DB is absent; 0 ok, -1 if .br_recovery blocks */
int64_t file_check_jsonl_lock_err(const SETUP *setup, STR *out_msg); /* 1 + "Configuration error: ..." if .br-jsonl-write-*.lock is unsafe/unwritable, else 0 */
int64_t file_db_unreadable(const SETUP *setup, STR *out_msg); /* 1 if beads.db is there and may not be read. out_msg: the engine's words, or 0 */
int64_t file_db_passed(SETUP *setup); /* info, where: 1 if so, and br's warning is out. 0, NOT_MINE */
int64_t file_db_shut(const SETUP *setup, STR *out_msg); /* 1 + br's words if beads.db is a plain file that can't be opened to be written */
int64_t file_dead_link_out(const SETUP *setup, STR out[2]); /* bits: issues.jsonl is a link that leads nowhere, and out of .beads: 1 as it's written, 2 without . and .., 4 not sure of the first */
int64_t path_lexical(const STR *in, STR *out); /* the path without . and ..; 1 if a .. stood above the root */
int64_t file_odd_db_says(const SETUP *setup, STR *out); /* the same, but with the engine's words: "Sync conflict: Cannot inspect .." */
int64_t file_check_db_leaf_err(const SETUP *setup, STR *out_msg); /* 1 + the words behind "Configuration error: " if the database isn't a plain file, else 0 */
int64_t file_shut_reads(const SETUP *setup, uint64_t locks);     /* file.S: 1 if a command that writes nothing goes on in a folder that nobody may write in */
int64_t file_leaf_refused(const STR *folder, const STR *db, STR *said); /* 1 + br's message if no file stands in the database's place, else 0 */
int64_t file_family_refused(const STR *folder, const STR *db, STR *said); /* + br's message: 1 it can't have this database's lock, 2 can't open it; else 0 */
int64_t file_is_shut(void);                                      /* 1 if this one does */
int64_t file_unread(SETUP *setup);                               /* file.S: 1 if info, where and config may not look into the database: the warning is out. 0, NOT_MINE */
int64_t file_lease_refused(const SETUP *setup, STR *out_msg);    /* 1 + the words behind "Configuration error: " if br can't have the lease of a database of version 19; 2 if it stops; 3 + the words behind "Database error: " if the index of its WAL is shut; else 0 */
int64_t file_look_refused(SETUP *setup);    /* info and where, when setup_open gave up: the status and error of the lock that br can't have, or NOT_MINE with nothing made */
void file_lease_left(const SETUP *setup);   /* makes the file of the lease, where br has had it before it stopped at another lock */
int64_t setup_export_refused(const SETUP *setup, STR *why);  /* setup.S: 1 if br makes the change, and then doesn't write issues.jsonl for its place or its name */
uint64_t setup_jsonl_spelled(STR *path);     /* setup.S: 1 and the path of issues.jsonl as metadata.json spells it, if that has ".." in it */
uint64_t setup_jsonl_usual(void);                                         /* setup.S: 1 if nothing names the JSONL file, or as issues.jsonl */
int64_t setup_name_end(const uint8_t *path, uint64_t n, STR *extension);  /* setup.S: 0 if `sync` lets a file have such a name, 1 if not, and its extension */
int64_t setup_name_words(const uint8_t *path, uint64_t n, STR *out);       /* br's words for that */
uint64_t setup_path_in_git(const uint8_t *path, uint64_t n);              /* 1 if a component is ".git" */
void setup_gone_says(const STR *path, STR *out);                          /* what br says of an issues.jsonl that it needs and that isn't there */
void setup_external_path(const uint8_t *path, uint64_t n, STR *out);      /* br's name for a file outside of a tracker's folder */
int64_t setup_jsonl_gone(const SETUP *setup, const STR *folder);  /* setup.S: the error of `sync` where the folder of issues.jsonl isn't there */
uint64_t file_jsonl_homeless(const SETUP *setup);            /* file.S: 1 if the folder of issues.jsonl isn't there */
int64_t file_make_jsonl_folder(const SETUP *setup);          /* file.S: makes it, before an export */
int64_t setup_open_change(SETUP *out);      /* setup.S: setup_open_said for a command that changes something, with the errors of its locks */
int64_t file_change_refused(SETUP *setup);  /* the same for config set and delete, which look for nothing before their locks */
int64_t file_look_goes_on(const SETUP *setup);  /* 1 if these two answer though a lease isn't to be had */
int64_t file_engine_shut(const SETUP *setup, STR *said);        /* 0 br's engine may have its files, 1 only read one, 2 + the words behind "Database error: ", 3 not known */
int64_t file_engine_loose(const SETUP *setup, STR *said);       /* 1 + the words behind "Database error: ": the engine's gate or use file is more open than the database */
int64_t ddb_sidecar_mode_admitted(uint32_t sc_mode, uint32_t sc_gid, const char *db_path); /* 1 if the engine takes one of its two files with that mode */
int64_t ddb_ns_loose(const STR *db_path);                      /* which of the two that is: 1 the gate, 2 the use file, 0 neither */
int64_t ddb_ns_mend(const STR *db_path);                       /* takes the rights of others from those of the two that the engine refuses; under the locks. 0 or -errno */
int64_t file_check_db_lock_err(const SETUP *setup, STR *out_msg); /* 1 + the words behind "Configuration error: " if br can't lock the database file itself, else 0 */
int64_t file_put(const char *path, const uint8_t *p, uint64_t n);   /* the whole file anew: a new one beside it, its mode, fsync, rename, fsync of the folder. 0 or -errno */
int64_t history_ready(SETUP *setup);                             /* can a copy go there? 0 yes, 1 a link, 2 no folder, 3 not writable. Touches nothing */
int64_t history_failed(SETUP *setup, int64_t rc);                /* with --no-db: br's error behind a history_keep that failed. -> the exit status */
int64_t history_salvage(SETUP *setup, const STR *old, const DATE *now, STR *name);   /* the same, always, protected, and nothing is taken out: before lines are thrown away. The copy's name */
int64_t history_keep(SETUP *setup, const STR *old, const DATE *now);   /* the old issues.jsonl into .br_history, and what is too old out of it (S12) */
int64_t last_touched(SETUP *setup, const uint8_t *id, uint64_t n);
void cache_folder(const STR *beads_dir, STR *out);
int64_t file_folders(char *path);
void touched_path(const SETUP *setup, STR *out);
void touched_read(const SETUP *setup, STR *id, STR *actor);
void touched_read_there(const SETUP *setup, STR *id, STR *actor);

/* btree.S: lane 4. PG_* are in include/page.h, which lane 4 writes. Pages are read where they are mapped; the first change copies one. */
typedef struct PAGER PAGER;
int64_t pager_open(DB *db, PAGER *out);
const uint8_t *pager_read(PAGER *pager, uint32_t page);
uint8_t *pager_write(PAGER *pager, uint32_t page);
uint32_t pager_new(PAGER *pager);                                /* from the free list, else behind the last one */
void pager_free(PAGER *pager, uint32_t page);
void record_make(const DB_VAL *values, uint64_t count, STR *out);   /* SQLite's record format, with the shortest type of each number */
int64_t table_put(PAGER *pager, uint32_t root, int64_t rowid, const STR *record);   /* a new row, or in place of the one that is there. 0 or NOT_MINE */
int64_t table_drop(PAGER *pager, uint32_t root, int64_t rowid);     /* 0, 1 if there is none, NOT_MINE */
int64_t table_last(PAGER *pager, uint32_t root, int64_t *rowid);    /* the highest rowid, 0 for an empty table */
int64_t index_put(PAGER *pager, uint32_t root, const STR *key);     /* the key is a record that ends with the rowid */
int64_t index_drop(PAGER *pager, uint32_t root, const STR *key);

/* commit.S: lane 2. The new pages take the place of the old database, so that a stop at any point leaves one of the two (fta-fyk.3.2) */
int64_t pager_commit(PAGER *pager, SETUP *setup, HOLD *hold);       /* 0 or -errno */
void commit_said_taken(void);                                    /* after one that failed: br's words, kept, if the old database's name in .br_recovery is taken */
void    commit_tighten_ns(const char *db_path);                     /* tightens loose -fsqlite-ns-{gate,use} sidecars to (mode & 07700) under locks */
int64_t commit_write_file(PAGER *pager, const char *path, uint64_t mode); /* writes standalone pager DB image to new path (O_EXCL) and fsyncs; 0 or -errno */
int64_t sync_lock(SETUP *setup, HOLD *hold);                        /* .sync.lock for the export behind a command. 0: held, or this command has none; 1: somebody else has it; -errno: it can't be opened. Before anything is written */
void log_given(void);                                                /* main.S: RUST_LOG in the environment again as it was given, before a program is started */
void log_hidden(void);                                               /* main.S: and hidden again, once it has started or has its own copy */
uint64_t setup_only_reads(void);                                     /* setup.S: 1 if this command changes no issue and no file of issues. sync isn't one of them */
int64_t sync_settle(uint64_t status);                               /* main.S: .sync.lock behind such a command that changed nothing. 0 or NOT_MINE */
int64_t jsonl_witness(const char *path, const STR *hash, STR *witness, STR *mtime, STR *size);   /* import.S: the three rows' texts, of the file as it lies there. 0, or 1 if it can't be looked at */

/* tables.S: lane 3. A change of an issue as br stores it: the row, every index on it, and what stands beside it */
/* What `update` was asked for. br's rows of `events` and `labels` tell that, and not only what is different afterwards. */
typedef struct {
    const STR *labels_in; uint64_t nlabels_in;       /* --add-label, in the order of the command line */
    const STR *labels_out; uint64_t nlabels_out;     /* --remove-label */
    const STR *labels_set; uint64_t nlabels_set;     /* --set-labels, what is between its commas */
    uint64_t sets_labels;                            /* 1 if --set-labels was there */
    uint64_t sets_title;                             /* 1 if --title was there: br tells of it if it is the same, too */
    uint64_t is_written;                             /* 1 once this transaction has written: br then finds an issue's labels in their order, and not in that of the rows */
    STR comment;                                     /* --transition-comment: its event stands behind that of the status */
    uint64_t sets_status;                            /* 1 if --status was there: br rebuilds blocked cache even if unchanged */
} WISH;
typedef struct { PAGER *pager; DB *db; SETUP *setup; STR actor; DATE now; WISH *wish; } CHANGE;   /* wish: 0, but for `update` */
int64_t commit_export(CHANGE *change, HOLD *hold, const STR *file, const uint8_t hash[32]);   /* a write with an export: puts issues.jsonl into its place, and then the database with the rows about that file (jsonl_mtime, jsonl_size, jsonl_fast_witness). hash: jsonl_content_hash. 0 or -errno */
int64_t change_metadata(CHANGE *change, const STR *key, const STR *value);   /* tables.S: this row of metadata, new or in place of the old one. 0 or NOT_MINE */
int64_t change_issue(CHANGE *change, const ISSUE *before, const ISSUE *after);   /* before is 0 for a new one. Its fields, labels, links, and a row of events for each */
int64_t change_labels(CHANGE *change, const ISSUE *issue);       /* behind change_issue with a wish: the labels as it says */
int64_t change_parent(CHANGE *change, const ISSUE *issue);       /* behind the change_issue of all issues with a wish: issue's parent instead of those that it had */
int64_t change_comment(CHANGE *change, const ISSUE *issue, const COMMENT *comment, uint64_t *id);   /* a new comment, its row in events, the issue's updated_at and hash */
int64_t change_done(CHANGE *change, const uint8_t file_hash[32]);   /* dirty_issues, metadata, blocked_issues_cache, counters, the schema's own rows. file_hash 0: nothing is exported, so only blocked_issues_cache */

/* export.S: lane 3. issues.jsonl as br writes it */
int64_t export_line(const ISSUE *issue);                         /* one issue as a line of the file, behind the answer (out_*). 0 or NOT_MINE */
typedef struct { STR id; STR extra; } EXPORT_BYPASS;             /* export.S: close_metadata's bypass fields of one issue, as they stand in its line */
int64_t export_bypass_load(const DB *db, EXPORT_BYPASS **out, uint64_t *count);
const STR *export_bypass_find(const EXPORT_BYPASS *arr, uint64_t count, const uint8_t *id_p, uint64_t id_n);
void export_pager_view(const DB *db, const PAGER *pager, DB *view_out);
int64_t export_line_extra(const ISSUE *issue, const STR *extra);
int64_t export_line_db(const ISSUE *issue, const DB *db);
int64_t export_file_db(const STR *old, const ISSUE *const *changed, uint64_t count, const DB *db, STR *out);
int64_t export_file_db_certified(const STR *old, const ISSUE *const *changed, uint64_t count, const DB *db, STR *out);
int64_t export_strip_removed(const STR *old, const STR *removed, uint64_t rcnt, const DB *db, STR *out_or_conflict);
int64_t export_file(const STR *old, const ISSUE *const *changed, uint64_t count, STR *out);   /* the old file with these lines anew, in br's order */

/* write.S: lane 6. What all write commands share */
int64_t write_actor(SETUP *setup, const LINE *line, STR *out);   /* --actor, BR_ACTOR .. as br finds who it is */
int64_t config_sure(const DB *db, SETUP *setup);                 /* rows.S: 0, or NOT_MINE where a key is twice in `config` or the prefix has two keys. For those that open the database without store_ready */
int64_t config_once(const DB *db, SETUP *setup); /* 0, or NOT_MINE where a key stands in `config` twice: for who has no use for the prefix */
extern uint64_t g_gate_nodb;                                     /* write.S: 1 while nodb_may_write looks */
int64_t nodb_may_write(SETUP *setup);                            /* write.S: with --no-db: 0 if no merge waits in the database beside it, else NOT_MINE, mostly with br's words */
int64_t nodb_merge_waits(SETUP *setup);                          /* write.S: the same for a command that writes nothing itself: 0 also where the database can't be opened */
int64_t write_ready(SETUP *setup, const DB *db);                 /* under the locks, behind store_ready: 0 if a write may change the database (side files, trees, free pages), or NOT_MINE */
int64_t write_ready_rows(SETUP *setup, const DB *db);            /* the same for rows of `metadata` alone. 0, -2 damaged certificate, else no */
int64_t write_ready_settled(SETUP *setup, const DB *db, HOLD *hold); /* like write_ready, plus settled-DB corrupt-cert KEEP_REBUILT recovery for update */
int64_t write_ready_import(SETUP *setup, const DB *db, uint64_t has_links); /* Use::Import variant for auto-import */
typedef struct { const ISSUE *const *p; uint64_t n; } ISSUES;
int64_t write_dirty(SETUP *setup, const ISSUE *const *changed, uint64_t count, ISSUES *out);   /* under the locks, with a database: `changed`, and behind them the issues that waited for an export before. 0 or NOT_MINE */
int64_t write_makes_db(SETUP *setup);                            /* setup_open calls it. Before the locks: makes the database of issues.jsonl, or takes over a file that has changed, as br does. 0 or NOT_MINE */
int64_t write_af_note(const SETUP *setup, const STR *err);       /* formats AUTO_FLUSH_FAILED warning for `err` and appends to CTX_NOTE; 0 or NOT_MINE */
int64_t write_make_empty_db(SETUP *setup);                       /* creates empty cookie-61 schema-19 DB under HOLD_TWO|HOLD_OPENERS_EX (+ .sync.lock if write); 0 or -1 */
int64_t heal_schema_says(DB *db, STR *out);                      /* heal.S: 1 and the engine's words if it can't open a database with such a sqlite_master */
int64_t write_orphans_refused(SETUP *setup);                     /* 0, or NOT_MINE where br makes no new database beside the leftovers of a lost one */
int64_t write_orphans_aside(const SETUP *setup);                 /* commit.S: before a commit where no database is: keeps the engine's leftovers */
void    write_prep_orphan_rebuild(const SETUP *setup);           /* sets g_keep = KEEP_REBUILT when !SU_HAS_DB && SU_HAS_JSONL and orphan sidecars exist */
int64_t write_stage_rebuilt_db(const SETUP *setup, const char *dst_path); /* builds schema-19 DB from issues.jsonl into dst_path (0600); 0 or -1 */
int64_t write_one(SETUP *setup, ISSUE *issue, int64_t (*change)(ISSUE *, CHANGE *, void *), void *more);   /* the five steps above around one change of one issue */
void write_half(void);                                           /* for a callback of write_run that answers with an error: what it has changed is stored all the same, as br had stored it */

/* errors.S: lane 5. br's structured errors (JSON on stdout or sanitized text on stderr) and JSONL error diagnostics.
 * Each error_* function emits the error (or returns NOT_MINE if RUST_LOG is set and non-empty) and returns br's exit status. */
uint64_t error_status(const char *code);                         /* ErrorCode::exit_code (1..8, 130) */
uint64_t error_retryable(const char *code);                      /* ErrorCode::is_retryable (1 or 0) */
uint64_t error_is_json(void);                                    /* should_render_errors_as_json (1 or 0) */
uint64_t error_is_color(void);                                   /* should_color_human_errors (1 or 0) */
int64_t error_os(int64_t neg_errno, STR *out);                   /* -errno -> "<strerror> (os error N)" in arena; 0 or NOT_MINE */
void err_jtext(const uint8_t *p, uint64_t n, STR *out);          /* JSON-quoted string in arena */
void err_debug_quote(const uint8_t *p, uint64_t n, STR *out);    /* Rust {:?}-quoted string in arena */
void err_ctx_object(const char *const *keys, const STR *json_vals, uint64_t count, STR *out); /* compact JSON object in arena */
int64_t error_put(const char *code, const STR *parts, uint64_t nparts, const STR *hint, const STR *context); /* message = concat(parts); hint/context may be 0 */
void error_quiet(uint64_t on);                                   /* 1: errors put nothing out, and only give their status and error_words. 0: as usual */
void error_words(STR *words);                                    /* what the last error said of itself, without "Error: " and hints */
int64_t regex_match(const uint8_t *pattern, uint64_t n, const uint8_t *text, uint64_t m, STR *why); /* regex.S: 1 the crate regex finds a match, 0 none, -2: it refuses the pattern with the words in WHY, or NOT_MINE */
int64_t error_put_retry(const char *code, const STR *msg, const STR *hint, const STR *context, int64_t retryable); /* retryable: -1 default, 0 false, 1 true */
int64_t error_not_found(const uint8_t *id, uint64_t n, const STR *nearest, uint64_t nnearest); /* ISSUE_NOT_FOUND (status 3); pass 0, 0 for CLI br */
int64_t error_ambiguous(const uint8_t *partial, uint64_t n, const STR *matches, uint64_t count); /* AMBIGUOUS_ID (status 3) */
int64_t error_invalid_id(const uint8_t *id, uint64_t n);
int64_t error_id_collision(const uint8_t *id, uint64_t n);
int64_t error_validation(const char *field, const uint8_t *reason, uint64_t n);
int64_t error_validation_hint(const char *field, const uint8_t *reason, uint64_t n, const STR *hint);
int64_t error_invalid_status(const uint8_t *status, uint64_t n);
int64_t error_invalid_type(const uint8_t *kind, uint64_t n);
int64_t error_invalid_priority(const uint8_t *prio, uint64_t n);
int64_t error_config(const uint8_t *msg, uint64_t n);
int64_t error_database(const uint8_t *msg, uint64_t n);
int64_t error_database_busy_recovery(void);
int64_t error_not_initialized(void);
int64_t error_already_initialized(const uint8_t *path, uint64_t n);
int64_t error_database_not_found(const uint8_t *path, uint64_t n);
int64_t error_database_locked(const uint8_t *path, uint64_t n);
int64_t error_write_lock_timeout(const char *role, const uint8_t *path, uint64_t path_n, int64_t timeout_ms, uint64_t retryable);
int64_t error_schema_mismatch(int64_t expected, int64_t found);
int64_t error_sync_conflict(const uint8_t *msg, uint64_t n);
int64_t error_sync_conflict_wrapped(const uint8_t *wrap, uint64_t wrap_n, const uint8_t *msg, uint64_t msg_n);
int64_t error_io(const uint8_t *msg, uint64_t n);
int64_t error_json(const uint8_t *msg, uint64_t n);
int64_t error_yaml(const uint8_t *msg, uint64_t n);
int64_t error_internal(const uint8_t *msg, uint64_t n);
int64_t error_jsonl_parse(int64_t line, const uint8_t *reason, uint64_t n);
int64_t error_prefix_mismatch(const STR *expected, const STR *found);
int64_t error_import_collision(int64_t count);
int64_t error_dependency_cycle(const uint8_t *path, uint64_t n);
int64_t error_self_dependency(const uint8_t *id, uint64_t n);
const STR *link_outside(const STR *type, const STR *id, const STR *target);
int64_t link_refused(const STR *type, const STR *id, const STR *target);
int64_t error_dependency_not_found(const uint8_t *id, uint64_t n);
int64_t error_duplicate_dependency(const STR *from, const STR *to);
int64_t error_has_dependents(const uint8_t *id, uint64_t n, int64_t count);
int64_t error_nothing_to_do(const uint8_t *reason, uint64_t n);
int64_t error_close_incomplete(int64_t closed, int64_t skipped, const uint8_t *summary, uint64_t n);
int64_t error_update_precondition(const STR *id, const STR *expected, const STR *actual);
int64_t jsonl_salvage(const STR *file, void *salvage);              /* SG_* of page.h: what --skip-invalid-records keeps. 0 every line is good, 1 filled, 2 error_jsonl has something to say of the whole file, or NOT_MINE */
int64_t jsonl_check(const STR *file, void *salvage, uint64_t how); /* the same with JC_* of page.h: as another of br's readers looks at the lines */
extern STR g_je_checked;                                         /* what error_jsonl's check before an import said last */
extern struct { uint64_t n; STR first; } g_je_unread;            /* .. and how many lines weren't an issue, with "line N: .." of the first */
extern uint64_t g_heal_left;                                     /* heal.S: 1 a database of an older schema is as it was, and br's words aren't ported */
uint64_t recover_unasked(void);                                  /* recover.S: 1 if the command is `gate list` or `capacity exemptions`, and br opens the database for it without having asked about a merge */
int64_t copy_index_fault(const STR *db);                         /* doctordb.S: 1 if the engine finds a fault in the rows or indexes of this database, whose WAL has lost its index; 0; or NOT_MINE */
int64_t recover_ours(const char *db, size_t n);                  /* recover.S: 0 if the engine's two files beside this database name another one */
int64_t recover_unable(const char *db, size_t n, STR *said);      /* recover.S: 1 if br can't open this database because of its other names */
int64_t wal_loose(const STR *db, STR *words);                    /* wal.S: 1 and br's words if a namespace sidecar may be read by more people than the database */
int64_t wal_marked(const char *db, size_t n);                    /* wal.S: 1 if the engine has looked through this database before */
int64_t error_jsonl(const STR *file, const STR *path, uint64_t use_preflight); /* jsonlerr.rt: diagnose issues.jsonl error and emit it, or NOT_MINE. With JE_CHECK of page.h: 0 if there is none */
int64_t date_read_loose(const uint8_t *p, uint64_t n, DATE *out);  /* as date_read, and each other form that chrono takes. For where date_read says no */
int64_t typed_json(const uint8_t *p, uint64_t n, uint64_t which, void *out, STR *error); /* a record as serde reads it (typed.h): 0, 1 + its message, or NOT_MINE */
int64_t error_metadata_json(const uint8_t *p, uint64_t n); /* jsonlerr.rt: diagnose metadata.json serde_json/UTF-8 error and emit it, or NOT_MINE */

/* uni.S: what characters are. A text here is UTF-8 */
uint64_t uni_kind(uint32_t c);                                   /* the word of uni.h for a character: UN_* in uni.S */
uint64_t uni_char(const uint8_t *p);                             /* the character that begins there, and from bit 32 on its bytes */
uint64_t uni_step(const uint8_t *p);                             /* the same, and from bit 40 on its columns */
uint64_t uni_columns(uint32_t c);                                /* the columns of a character by itself */
uint64_t uni_is_plain(uint32_t c);                               /* 1 if Rust's {:?} prints it as it is. Quotes and the backslash are up to you */
uint32_t uni_fold(uint32_t c);                                   /* the same number for characters that are the same without case, as in a regex */
void text_lower(const STR *text, STR *out);                      /* Rust's to_lowercase, all of Unicode. A new text, with a NUL behind it */
void text_upper(const STR *text, STR *out);                      /* and to_uppercase */
void text_fold(const STR *text, STR *out);                       /* for comparing without case, as the crate regex does */
uint64_t text_ask(const STR *text, ASKED *out);                 /* its wide */
uint64_t text_has(const uint8_t *p, uint64_t n, const ASKED *asked);   /* is it in there, as br search sees it */
void text_trim(STR *text);                                       /* without white space at both ends, as str::trim */
uint64_t text_cells(const uint8_t *p, uint64_t n);               /* the columns of a text, each character for itself. text_width is what br counts */
uint64_t text_fits(const uint8_t *p, uint64_t n, uint64_t width);   /* how many bytes from the start fit into so many columns */
void text_cut(const STR *text, uint64_t width, STR *out);        /* a clean title for so many columns, with "..." if it was longer */

/* spawn.S: starts the programs that br starts: git, curl, the editor, tput. Nothing else */
int64_t run_program(void *run);                                  /* a RUN (layout.h). 0 it ran, 1 it couldn't be started, 2 killed at the limit, or NOT_MINE */
/* What spawn.S needs of rt.S. The first is described there */
int64_t sys_spawn(const char *name, const char *const *argv, const char *const *envp, const char *folder, const int32_t fds[3]);
int64_t sys_pipe(int32_t fds[2]);
int64_t sys_poll(void *fds, uint64_t n, int64_t milliseconds);
int64_t sys_wait(int64_t pid, int32_t *status, uint64_t how);    /* how: 0, or WAIT_NOHANG */
int64_t sys_kill(int64_t pid, uint64_t signal);
void sys_pipe_signal(uint64_t ignore);                           /* 1: a write that nobody reads gives -EPIPE; 0: SIGPIPE ends us */
void files_begin(void);                                          /* process.S: a closed file of 0 to 2 becomes /dev/null */
int64_t folder_gone(uint64_t is_sync);                           /* 0; br's error if the working folder was deleted and it asks for it; or NOT_MINE */
int64_t answer_out(const uint8_t *text, uint64_t n, int64_t status, uint64_t is_page);   /* to standard output: the status to end with */
void run_abort(void);                                            /* as Rust ends where it can't print. Doesn't return */
void usage_name(STR *text);                                      /* "Usage: br" with the name that we were called by */

/* panel.S: what br draws at a terminal: styled texts, panels and tables, as rich_rust 0.2.3 does. Styles (ST_*), TXT, COL and TABLE are in
 * panel.h. All of it goes to the out buffer. Call rich_mode first: without it nothing has a color. */
typedef struct TXT TXT;
typedef struct COL COL;
typedef struct TABLE TABLE;
int64_t rich_mode(void);                                         /* 0 plain text, 1 panels without colors, 2 panels with colors, or NOT_MINE */
int64_t rich_width(void);                                        /* the terminal's columns, 0 and up, 80 if nobody knows, or NOT_MINE. Ask before anything is written */
void out_styled(uint64_t style, const uint8_t *p, uint64_t n);
void out_spaces(uint64_t n);
TXT *txt_new(uint64_t base);                                     /* an empty text, with a style under all of it */
TXT *txt_of(uint64_t base, const uint8_t *p, uint64_t n);        /* Text::new. Not copied */
TXT *txt_styled(uint64_t style, const uint8_t *p, uint64_t n);   /* Text::styled. Not copied */
void txt_open(TXT *t, int64_t style);                            /* what is put from here on has this style. PC_PLAIN: none */
void txt_put(TXT *t, const uint8_t *p, uint64_t n);
void txt_spaces(TXT *t, uint64_t n);
void txt_number(TXT *t, uint64_t value);
void txt_add(TXT *t, int64_t style, const uint8_t *p, uint64_t n);   /* txt_open and txt_put */
void txt_fmt(TXT *t, const uint8_t *format, const uint64_t *args);   /* a text of the T_ macros of panel.h */
void txt_append(TXT *t, TXT *from, uint64_t start, uint64_t end);    /* bytes start to end of another text, with their styles */
TXT *txt_wrap(TXT *t, uint64_t width);                           /* broken into lines, with \n between them */
uint64_t txt_out(TXT *t, uint64_t start, uint64_t end, uint64_t width);   /* prints that part, at most so many columns of it. Returns how many */
void txt_print(TXT *t);
int64_t md_description(TXT *out, const uint8_t *p, uint64_t n, uint64_t width, uint64_t wraps); /* markdown.S: Markdown as rich_rust draws it. 0 or NOT_MINE */
int64_t panel_out(TXT *body, TXT *title, uint64_t border);       /* as wide as the terminal. title may be 0. 0 or NOT_MINE */
TABLE *table_new(TXT *title, const COL *cols, uint64_t ncols);   /* title may be 0 */
void table_cell(TABLE *tb, TXT *cell);                           /* the next cell, row by row. Its base is the cell's style */
int64_t table_out(TABLE *tb);                                    /* 0 or NOT_MINE */

/* views.S: how list, ready and search print for people. Ask view_mode behind setup_open. 0: plain lines, however long, and up to you.
 * 1, 2: a rich terminal, so the *_view of the command, or line_view for lines. 3: line_view for all of them */
int64_t view_mode(void);
uint64_t view_colored(void);                                     /* behind 0 or 3: 1 if plain text has colors all the same (display.color, TERM=DUMB) */
int64_t view_width(void);                                        /* how wide br's lines may be: COLUMNS, or the terminal, or 80. Or NOT_MINE */
int64_t line_view(const ISSUE *issue, const STR *before, uint64_t flags);   /* flags: 1 --wrap, 2 --long, 4 --pretty, 8 a line of ready. before: the tree's branches, or 0 */
int64_t ready_line(const ISSUE *issue, uint64_t number, uint64_t wraps);   /* "1. " and so on */
void text_clean(STR *text);                                      /* control characters become escapes, for one line */
void text_clean_lines(STR *text);                                /* the same, but tabs and new lines stay */
uint64_t style_state(const STR *name);                           /* ST_*, panel.h: the theme's style of a status, a type and a priority */
uint64_t style_type(const STR *name);
uint64_t style_priority(uint64_t priority);
void out_info(void);                                             /* what stands before a message of ctx.info */
int64_t list_view(const SET *set, const KEY *keys, uint64_t count, uint64_t is_long, uint64_t wraps);
int64_t ready_view(const SET *set, const uint32_t *rows, uint64_t count, uint64_t wraps);
int64_t blocked_view(const SET *set, const uint32_t *rows, uint64_t count, uint64_t total, const STR *const *waits, const uint32_t *nwaits, uint64_t flags);
                                                                 /* all of br blocked's text, at a terminal or not. flags: 1 --wrap, 2 --detailed */
int64_t orphans_view(const SET *set, const uint32_t *rows, uint64_t count, const STR *contexts);   /* br orphans. contexts, or 0: the last column */
int64_t search_view(const SET *set, const KEY *keys, uint64_t count, const STR *query, uint64_t flags);   /* 1 --wrap, 2 there are more */

/* cards.S: panels at a rich terminal. 0, or NOT_MINE before anything is put out. CARD is in cards.h */
typedef struct CARD CARD;
int64_t comments_view(const ISSUE *issue, uint64_t wraps);       /* br comments ID */
int64_t show_view(const ISSUE *issue, const CARD *card);         /* br show ID */
void out_success(void);                                          /* what stands before a message of ctx.success */
int64_t dep_list_view(const STR *id, uint64_t direction, const STR *down, uint64_t ndown, const STR *up, uint64_t nup);
                                                                 /* br dep list ID. direction: 0 what it depends on, 1 what depends on it, 2 both. Four STRs for each link: the other's id, the kind, the status, the title */
int64_t dep_tree_view(const void *rows, uint64_t count);         /* br dep tree ID. A row, 64 bytes: STR id, status, title; u64 depth; u64 flags, 1 truncated, 2 shown above. A row stands behind the one that it hangs on */
void utf8_fault(const STR *text, STR *out);               /* what Rust says of a text that isn't UTF-8 */
uint64_t dep_import_waits(const SETUP *setup);           /* 1: a `dep import` that in br waits for its own lock, as the database has to be made first */
uint64_t dep_cycle_witness(const SET *set, STR *out);   /* 1 and the first ring of links that wait (A -> B -> A), or 0 */
int64_t dep_cycles_view(const STR *const *rings, const uint32_t *lengths, uint64_t count, uint64_t blocking);   /* br dep cycles: the ids of each, one or more */

/* asked.S: how the commands begin that only read. ASKED_* and TALLY are in asked.h */
typedef struct TALLY TALLY;
int64_t asked_line(uint64_t cmd, LINE *line);                    /* the words and options. 0 or NOT_MINE */
int64_t asked_set(SETUP *setup, SET *set);                       /* the tracker, and every issue. 0, a status after br's message, or NOT_MINE */
int64_t read_failed(SETUP *setup);                               /* cmd_list.S: behind an issue_all that failed: a status after br's message, or NOT_MINE */
uint64_t asked_list(const LINE *line, uint32_t slot, uint64_t how, STR **out);   /* the values of an option, ASKED_*. Returns how many */
uint64_t strs_has(const STR *list, uint64_t count, const uint8_t *p, uint64_t n);   /* 1 if this text is one of them */
void strs_sort(STR *list, uint64_t count);                       /* by their bytes, there */
uint64_t strs_tally(STR *list, uint64_t count, TALLY **out);     /* sorts them: each once, and how often it is there. Returns how many */
int64_t blocked_marks(const SETUP *setup, const SET *set, uint8_t **out);   /* cmd_ready.S: a byte for each issue. Bit 0: br has it among its blocked ones (of closed ones this says nothing). Bit 1: ready leaves it out. 0 or NOT_MINE */

/* real.S: what br works out in f64, with whole numbers. An f64 is its 64 bits */
uint64_t f64_ratio(int64_t a, uint64_t b);                       /* a / b, both below 2^53, and b not 0 */
uint64_t f64_times(uint64_t x, uint64_t n);                      /* x * n, x not below 0, n from 1 to 1024 */
uint64_t f64_part(uint64_t x, uint64_t n);                       /* x / n, x above 0 */
uint64_t f64_round(uint64_t x, uint64_t up);                     /* the nearest whole number. From the middle: up, or with 0 to the even one */
void out_tenths(uint64_t x);                                     /* as {:.1} */

/* git.S, activity.S: ACTIVITY and GIT_* are in git.h */
typedef struct ACTIVITY ACTIVITY;
uint64_t path_join(const uint8_t *p, uint64_t n, const uint8_t *q, uint64_t m, STR *out);   /* p/q, with a NUL behind it. 0 if there is one inside */
void    path_descriptor(const uint8_t *path, uint64_t n, STR *out); /* file.S: <external-path sha256=..> */
int64_t file_canon_dir(const char *path, STR *out);              /* file.S: a folder without links, with a NUL behind it. 0 or -errno */
int64_t git_root(const char *folder, STR *root, STR *head);      /* the repository around a folder, and what HEAD is. 1, 0 if there is none, or NOT_MINE */
void git_clock(const LINE *line);                                /* before the first git_run: with --now git has that clock too */
int64_t git_run(const char *folder, const char *const *words, uint64_t how, STR *said);   /* git and these words, up to a 0. 1 it ended with 0, 0 it didn't, or NOT_MINE */
uint64_t git_complained(STR *text);                              /* behind a git_run that gave 0: 1 and its standard error, or 0 if it couldn't be started */
int64_t issue_parses(const uint8_t *p, uint64_t n);               /* errors.S: 1 if serde takes this line for an issue, 0, or NOT_MINE */
int64_t activity_read(SETUP *setup, uint64_t hours, ACTIVITY *out);   /* behind issue_all: what git says of issues.jsonl. 1, 0 if br says nothing of it, or NOT_MINE */
void activity_json(const ACTIVITY *activity);
/* export.S, tables.S: a full export (br's automatic_full_export) */
int64_t export_all(const DB *view, const ISSUES *all, STR *out);
int64_t export_old_ids(const STR *old, STR **ids_out, uint64_t *count_out);
int64_t change_all(CHANGE *change, uint64_t days, ISSUES *out);   /* all issues that stand in the file, sorted by id: no wisps, no tombstones older than so many days */
int64_t change_done_all(CHANGE *change, const uint8_t file_hash[32], const STR *new_file, const ISSUES *all);
int64_t change_touch(CHANGE *change, const ISSUE *before, const ISSUE *after);   /* change_issue where `br` writes only updated_at: the stored content_hash stays */
void change_closes(void);                          /* the changes of the status that follow are those of close: see tables.S */
int64_t change_waits_anew(CHANGE *change);                           /* br makes blocked_issues_cache anew at the end, though perhaps no issue changes */
uint64_t change_is_anew(void);                                       /* 1 once this command makes the whole table anew */
int64_t change_blocked_now(CHANGE *change);        /* makes blocked_issues_cache now: what comes behind it leaves it marked "stale" */
int64_t change_hashes(CHANGE *change, const ISSUES *exported);     /* behind change_done, where all is exported: the stored content_hash of each into export_hashes */

uint64_t policy_status_stage(const POLICY *pol, const STR *status); /* policy.S: how far on a status is, for the rollup. 0 for one that isn't in the list */

/* canon.S, engine.S, and what cmd_where.S has for cmd_info.S too */
int64_t path_real(const char *path, STR *out);                   /* std::fs::canonicalize. 0 and the path, a NUL behind it; 1 if `br` gets an error; NOT_MINE */
void engine_look(const STR *beads, const STR *db, const STR *lease, void *out, uint64_t own);   /* what the engine has left beside a database: an ENGINE (engine.h). lease: one that counts as there, or 0. own: what engine_is_own said, or 1 */
int64_t engine_is_own(const STR *db);                            /* 1 if the engine's record beside this database names this very file, 0 if engine_own has to write it anew, NOT_MINE */
int64_t engine_own(const STR *db);                               /* does that, as the engine at its next opening. 0 or NOT_MINE */
int64_t lease_path(const STR *real, STR *out);                   /* the lease of a database whose path has no links in it. 0 or NOT_MINE */
int64_t where_places(const SETUP *setup, STR out[5]);            /* the folder, how it was found or 0, (the prefix: nothing), the database, the JSONL file. 0 or NOT_MINE */
uint64_t where_setting(const char *key, STR *out);               /* 1 if the settings have more than blanks there, and that, trimmed */
int64_t id_parent(const uint8_t *id, uint64_t n, STR *parent, uint64_t *number);   /* of a child as br reads it: 1, or 0 when it is none */
uint64_t id_prefix(const uint8_t *id, uint64_t n);               /* how long its prefix is, or 0 if it is no id */
uint64_t id_is_right(const uint8_t *id, uint64_t n);             /* errors.S: 1 if it has the form that br wants of an id, else 0 */
int64_t config_is_refused(const SETUP *setup, STR *what);          /* 1 if br stops at the prefix in the open database once it loads the whole configuration, 0, or NOT_MINE */
int64_t setup_prefix_error(void);                                     /* setup.S: br's error about a prefix that can't be used, said now: its status */
// a command's own words, and what comes first: their fault, or that of the settings, the policy and the export file (setup.S)
void setup_words(int64_t (*words)(SETUP *, void *ctx), void *ctx);
uint64_t setup_words_early(void);
uint64_t setup_words_wrong(SETUP *);
uint64_t setup_words_found(void);
uint64_t setup_words_opens(const SETUP *);
uint64_t setup_db_stops(const SETUP *setup);                      /* 1 if beads.db is there, and can't be opened */
uint64_t setup_config_stops(void);                                    /* setup.S: not 0 if the settings, or the place or the name of issues.jsonl, stop the command */
int64_t setup_config_said(SETUP *setup);                         /* setup.S: NOT_MINE, with br's error kept if the prefix or the file's place stops the command */
int64_t setup_config_fault(uint64_t at_import);                   /* setup.S: `br` loads its merged configuration: 0, or NOT_MINE with its error kept */
int64_t setup_jsonl_outside(void);                               /* setup.S: 1 if the file is outside of .beads, and nobody has allowed that */
int64_t config_refused(const SETUP *setup);                      /* the same, with br's error: the status, 0, or NOT_MINE. Before anything is put out */
int64_t id_prefix_of_file(const SETUP *setup, STR *out);              /* cmd_where.S: with a database, and neither the settings nor it name a prefix: that of the file's first issue, or br. 0 or NOT_MINE */
int64_t id_prefix_here(const STR *set, const SET *issues, STR *out);   /* what an id without a prefix gets: SU_PREFIX, or what the tracker says. 0 or NOT_MINE */
int64_t db_unmerged(const DB *db);                               /* 0, or NOT_MINE if a merge is half done */

/* cmd_events.S: br audit log and br audit summary, which cmd_audit.S calls. cmd_show.S: how a command finds the issues that it is asked for */
int64_t cmd_audit_log(void);
int64_t cmd_audit_summary(void);
int64_t row_text(const DB_ROW *row, uint64_t column, STR *out);      /* 1 and the text of a column, 0 and an address of 0 if it has none, or NOT_MINE */

/* cmd_exempts.S: br capacity exemptions, which cmd_capacity.S calls */
int64_t cmd_capacity_exemptions(void);

/* limits.S: how full each limit of policy.yaml is. A row is a POLICY_CAP_WARN */
int64_t limits_read(SETUP *setup, const SET *set, STR *rows);         /* the rows' address, and how many. 0 or NOT_MINE */
void limits_json(const POLICY_CAP_WARN *rows, uint64_t n);
void limits_text(const POLICY_CAP_WARN *rows, uint64_t n);
void limits_panel(TXT *into, const POLICY_CAP_WARN *rows, uint64_t n);
int64_t rows_owned(const DB *db);                                    /* limits.S: 0 if each row that belongs to an issue has one, or NOT_MINE. `br` looks after each import, and stops */
void set_ghosts(SET *set, const STR *status, uint64_t which);         /* rows.S: a made-up issue for each id that is only in links. GHOSTS_* */
uint64_t set_lost_waits(const SET *set);                             /* rows.S: links whose own issue isn't there: 0 none that lets wait, 1, or 2 if one waits for another project */
void title_missing(const uint8_t *id, uint64_t n, STR *out);         /* cmd_show.S: "[missing issue: ID]" */
int64_t db_rows(DB *db, const uint8_t *name, uint64_t n, int64_t (*row)(DB_ROW *, void *), void *context);   /* table_rows of a database that is open */
int64_t table_rows(SETUP *setup, const uint8_t *name, uint64_t n, int64_t (*row)(DB_ROW *, void *), void *context);   /* each row of a table, by its rowid. 0, or what `row` gave that isn't 0 */

int64_t issue_asked(const char *word, SETUP **setup, ISSUE **issue);   /* opens the tracker, too. 0, a status after br's message, or NOT_MINE */
int64_t issues_asked(const char *const *words, uint64_t n, SETUP **setup, ISSUE **issues);   /* one ISSUE for each word. As issue_asked */
int64_t show_can_collect_inherited(SETUP *su, const STR *id);    /* pre-lock check: 0 if inherited blocks for id can be collected, NOT_MINE if issue_one/sh_collect_inh_db would refuse */
int64_t show_emit_inherited_text(SETUP *su, const STR *id);      /* collects inherited context for id and prints leading newline + text blocks; 0 ok, NOT_MINE on refusal */

/* cmd_lint.S, cmd_orphans.S, cmd_vcs.S, sha1.S */
int64_t cmd_lint(void);
int64_t cmd_orphans(void);
int64_t cmd_vcs_status(void);
void sha1(const uint8_t *p, uint64_t n, uint8_t out[20]);

/* held.S: the locks that br holds while a command reads, and another run for a read that somebody's commit came into. main.S calls the first three */
void read_begin(void);
int64_t read_again(int64_t status);                              /* behind the command: -2 if it has to run once more, else a status or NOT_MINE */
int64_t read_settle(int64_t status);                             /* once a read has its answer: takes the locks. -> a status, NOT_MINE, or -2: run it once more */
void read_watch(SETUP *setup);                                   /* a command that reads the database without rows_open says so before its first read */
void read_release(SETUP *setup);                                 /* hold_take calls it: its locks are for this tracker */
uint64_t read_has_write_lock(void);                              /* non-zero if held.S currently holds HOLD_WRITE */
void clock_anew(void);                                           /* hold_take calls it: the time that this command writes down is now, but for --now */
void run_keep(void *place, uint64_t n);                          /* what stands in this BSS_SYM outlasts another run of the command. n: a multiple of 8 */
uint8_t *run_state(void);                                        /* a copy of all that the program knows now, but for the arena */
void run_from(const uint8_t *state);                             /* and back to it */
void run_over(void);
uint64_t read_would_lock(void);                                  /* 1 if br holds the own .write.lock from the start on for this reading command */
void run_fresh(uint64_t elsewhere);                              /* as before the command's first run. elsewhere: for another tracker, whose locks this program doesn't hold */
int64_t command_again(void);                                     /* main.S, for a command that ends with NOT_MINE behind read_again: -2 if it has to run once more, NOT_MINE, or a status */
void changes_done(void);                                         /* what the command has changed so far is whole in itself (an old database, rebuilt): it may begin anew after it */
SETUP *open_tracker(void);                                       /* whose database is open, for a read or under a write's locks, or 0 */

/* damage.S, refuse.S: br's words for a database that can't be opened, or that is found damaged later. Those that end with _err put them out and
   return NOT_MINE, with the status kept for main.S (fault_keep) */
int64_t line_never_opens(void);                                  /* refuse.S: 1 for a changing command that never opens the storage as others do */
void    refused_of(const SETUP *setup);                          /* refuse.S: the tracker that refused_why looks at, for a command that opens it by itself */
void    refused_why(void);                                       /* refuse.S: behind a changing command that gave up without an error: keeps br's, if the database is why */
int64_t hold_own(void);                                          /* file.S: 1 if this process holds .write.lock through a HOLD */
int64_t damage_unkept(const SETUP *setup, const STR *what);          /* br's error for what it can't take along into a new database: its status, or NOT_MINE */
int64_t damage_open_failed(SETUP *setup, uint64_t flags);        /* behind a db_open or store_ready that failed: finds out why */
int64_t damage_btree_page_err(const DB *db, uint32_t page, uint64_t is_index);
int64_t damage_page_tree_err(const DB *db, uint32_t root, uint64_t is_index);   /* walks the whole tree for the first fault */
/* ixcheck.S: `br doctor`'s integrity checks. DDB is ddb.h's */
int64_t rows_slot(void *dtbl);                                   /* DTBL of ddb.h: rows of `comments` and `events` without the slot of the row number get it. 0 or NOT_MINE */
int64_t snapshot_opens(const void *ddb, const STR *witness);     /* opens.S: can br open its own copy of that database? 1 yes, 0 no, without a word, 2 not known, 3 no, for its step to schema 19. NOT_MINE */
int64_t issues_known(const void *ddb, uint32_t version);         /* 1 if `issues` has no column but br's own, and since schema 13 in their order */
int64_t null_count(void *ddb, const char *table, const char *column);   /* how many rows have a NULL there; 0 if there is no such column. NOT_MINE: the statement isn't understood */
int64_t index_check(const void *ddb, STR *said);                /* 0 sound; 1 the engine finds a fault, in its words; 2 only sqlite3 may; or NOT_MINE */
uint64_t ddb_merge_words(const void *ddb, void *sbuf);             /* doctordb.S: 1 and the engine's words if br can't ask whether a merge is pending; 2 if it asks and finds nothing; 0 */
void     ddb_hurt_words(void *sbuf, const void *ddb, uint64_t parse); /* what the engine says to a query of the damaged tree */
const void *ddb_index_of(const void *ddb, const char *name);       /* DIDX *, or 0 */
uint64_t ddb_unread(const void *ddb, const STR *id);               /* 1 if br can't read what the damaged table has of this issue */
uint64_t ddb_reindex_words(const void *ddb, void *sbuf);           /* 1 and its words if REINDEX fails for the damaged tree; 0 if it never comes to it */
void     ddb_put_hurt_kind(void *sbuf, const void *ddb);           /* doctordb.S: the first byte of the page that nobody can read, as 0x.. */
uint64_t index_fault_text(const STR *said, STR *out);           /* 1 a warning, 2 an error, and br's message */
uint64_t page_is_counted(const uint8_t *page, uint64_t head, uint64_t usable);   /* 1 if every byte of it is used once or counted as lost */
int64_t damage_import_page_err_any(const DB *db);                /* like damage_import_page_err, for both read-only and write under locks */
int64_t rows_check_noted(const DB *db);                          /* db.S: rows_check, but for a table that is hurt */
uint64_t hurt_not_here(const SETUP *setup);                     /* 1 if this is the line's own tracker and an id leads to another one */
uint64_t hurt_keys(const SETUP *setup);                         /* 1 if metadata or its index is hurt in its database, or that can't be told */
uint64_t hurt_hides_marks(void *db);                              /* 1 if br can't find out what is unsaved or deleted there, and so doesn't make that database anew */
int64_t hurt_dry_run(const SETUP *setup);                        /* NOT_MINE beside a hurt tree that br comes to for --dry-run */
extern uint64_t g_list_way;                                      /* cmd_list.S: LW_*: how br's `list` comes to labels and links for this line */
int64_t hurt_found(void);                                        /* a command that only reads has found an issue that it shows as JSON. 0, or NOT_MINE and br's error is kept */
uint64_t hurt_any(const SETUP *setup);                          /* 1 if a tree of its database is hurt, or that can't be told */
uint64_t hurt_config_ends(const DB *db);                        /* 1 if table config begins with a page that br ends with an error at */
int64_t hurt_decide(SETUP *setup, DB *db);                       /* under the locks, behind trees_check(db, TREES_NOTE): 0 go on, or NOT_MINE, perhaps with br's error */
int64_t hurt_touched(SETUP *setup);                              /* held.S, for a command that ends with NOT_MINE: 1 if its database has to be made anew, and the command to run once more; 2 if hurt_seen has the answer */
int64_t hurt_seen(SETUP *setup);                                 /* under the locks: 1 as above, or 0, perhaps with br's error */
int64_t hurt_index_rows(const DB *db, uint32_t root, const uint8_t *key, uint64_t n, db_row_cb cb, void *ctx); /* index_seek for an index whose first page is hurt: of the table's rows, where `br` doesn't need the index */
uint64_t hurt_index_table(const DB *db, uint32_t root);          /* not 0 if hurt_index_rows does that for this one */
int64_t hurt_reads(SETUP *setup, DB *db, uint64_t waits);        /* rows.S, for a command that only reads: 0 if it goes on beside a hurt page, or NOT_MINE, perhaps with br's error; waits: 1 if an import is due, 2 before store_ready, for the tables that this reads */
int64_t row_spoils(const void *row);                             /* damage.S: a row of the schema (type, name, table, sql: STRs) that isn't br's: 1 br can't work beside it, 0 it can, -1 br mends it, or has other words */
uint64_t schema_short(const DB *db);                              /* lacking.S: 1 if the schema lacks one of br's tables or indexes, or its `issues` has other columns */
const uint8_t *pages_of_tree(const DB *db, uint32_t root);        /* db.S: a bit for each page of a tree, overflow pages too. 0 if it can't be read */
int64_t ddl_columns(const uint8_t *sql, uint64_t n, uint64_t out[3]);    /* heal.S: a table's columns by its text: where (STR, u64 each) and how many. 0 or -1 */
struct PAGER *schema_completed(const SETUP *setup, DB **view);     /* the same in memory, and writes nothing: the pager that has the whole schema, and the database as it is then. 0: nothing is missing, or this can't make it */
int64_t schema_complete(SETUP *setup);                            /* makes the tables and indexes that are missing. 1 done: begin again; 0 not done, nothing written; NOT_MINE */
const void *doc_index_spec(const char *name);                     /* doc_write.S: which columns and rows one of br's own indexes has. 0 if there is none */
uint64_t doc_index_takes(uint64_t which, const DB_VAL *row, uint64_t columns, uint64_t first);
uint64_t hurt_hides_none(void);                                 /* 1 if the index of the states is hurt: no closed issue is counted as hidden */
uint64_t hurt_spares(uint32_t root);                             /* 1 if this tree is hurt, and HU_SPARE */
int64_t hurt_key_seen(const DB *db); // damage.S: NOT_MINE where `br` can't tell whether a merge waits, by the first page of idx_metadata_key
int64_t hurt_none_unsaved(const DB *db);                         /* 1 if the index of the unsaved issues has no entry */
uint64_t opens_twice(void);                                      /* setup.S: 1 if `br` has the database open once for its import or export and once more for the command: it can't make it anew then */
extern STR g_write_issue;                                        /* write.S: the issue that `label add` changes first */
int64_t issue_row_of(const DB *db, const STR *id);               /* tables.S: how many rows of `issues` have this very id, without any index; or NOT_MINE */
uint64_t hurt_ids(void);                                         /* 1 if the one hurt tree is the index of the issues' ids: `br`'s statements with `WHERE id = ?` find no row then */
uint64_t index_gap(const DB *db, uint64_t table, uint64_t index); /* 1 if this index (both are DB_ROOT_*) has another number of entries than the table has rows, else 0 */
void indexes_ready(const DB *db);                                /* ends the command as not ported where an index lacks entries and `br` and the port then read different rows */
int64_t db_meta_gap(const DB *db);                               /* db.S: 1 if the index of metadata's keys lacks one that `br` asks it for, 0 if not, or NOT_MINE */
uint64_t hurt_ends_write(STR *cause);                            /* behind a change that came to an end: 1 if the one hurt index has to change, and `br` can't make the database anew for this command; 2 if that index is idx_dirty_issues_marked_at; else 0. cause: the engine's words */
int64_t hurt_left(void);                                         /* behind a change: 0, or NOT_MINE where the hurt index would have to lose an entry */
int64_t hurt_unsaved(STR *said);                                 /* behind a command that changed nothing: 1 if `br` can't tell for a hurt index whether anything is unsaved, and says this, else 0 */
int64_t hurt_export(const DB *view, STR *said);                  /* 0, 1 if `br` can't export for a hurt index, and says this, or NOT_MINE */
int64_t damage_write_page_err(const DB *db, int64_t cmd_id);     /* write-time B-tree page error under HOLD_TWO (non-LATE roots + CMD_Q) */
int64_t damage_add_precheck_err(SETUP *setup);                   /* comments add pre-lock comments/deps table corruption under HOLD_TWO */
int64_t damage_comment_add_seek_miss_err(SETUP *setup, const uint8_t *id_p, uint64_t id_n, uint32_t root, int64_t rowid, uint64_t succ_pg);
int64_t row_date_place(int64_t second, uint64_t behind, uint64_t t); /* rows.S: with g_dates_raw, where SQL has a text of this date among the others */
int64_t unread_give(const DB_VAL *stored, DATE *out, STR *text);     /* unread.S: 3 and a stand-in for a date that `br` can't read, or 2 in a run without them */
int64_t unread_waits(const DB_VAL *stored);                          /* the second from which on SQL takes such a defer_until for past */
int64_t unread_write(void);                                          /* before a change is exported and written: 0, or NOT_MINE where `br` has read such a date (its error is kept) or nobody knows */
int64_t unread_export(const ISSUES *changed, STR *err);              /* 0, 1 and what `br` says of the date that stops the export of these issues, or NOT_MINE */
uint64_t unread_met(void);                                            /* not 0 if there is such a date in what was read so far */
void unread_stopped(void);                                             /* the import before the command comes no further, perhaps for such a date */
void unread_over(void);                                                /* the command has its answer: what goes to the disk from now on is the import before it */
uint64_t unread_given(void);                                          /* how many stand-ins there are in this run */
int64_t unread_line(const ISSUE *issue);                              /* 0, or NOT_MINE for an issue with a stand-in: no line can be made of it */
void unread_commit(const PAGER *pager);                              /* the same as unread_write, and no stand-in is in the pages; else the program ends */
int64_t unread_marked(SETUP *setup, const ISSUES *some, const STR_LIST *ids, uint64_t links, STR *err);   /* before an export: these issues, and those with one of the ids, which may be ephemeral ones. As unread_export */
void import_leaves_copy(const SETUP *setup, const STR *lines);           /* import.S: issues.jsonl.PID.tmp with these lines, where `br` leaves it */
int64_t unread_all(SETUP *setup, STR *err, uint64_t lines);            /* the same for all issues, as `sync --merge` reads them, or with lines as an export does that writes them all */
uint64_t unread_is(const STR *text);                                  /* 1 if this is a stand-in */
uint64_t unread_note(const STR *text, const STR *id, uint64_t kind, uint64_t place, const STR *target);   /* an import: `br` reads this date now. 1 if it can't. kind 0 of an issue, 1 of a link, 2 of a comment */
uint64_t unread_dates(const ISSUE *issue);                            /* the same for all dates of an issue: how many it can't read */
int64_t import_reconcile_reads(DB *, const void *lines, uint64_t count, uint64_t plan);   /* `sync --reconcile` with dates that `br` can't read: 0, or NOT_MINE and perhaps br's error */
int64_t unread_noted(uint64_t how);                                   /* 0, or NOT_MINE and perhaps br's error for the first of those. how: 0 to 2 and 4 how they are ordered, 3 if that was all */
void unread_forget(void);                                            /* what was noted so far ends nothing */
int64_t unread_first(STR *err);                                      /* of the dates noted so far, of one kind and one issue, the first one that `br` comes to: 1 and its words, 0 if there is none. None is noted then */
int64_t unread_unkept(const SETUP *setup, const STR *what);          /* `br` refuses to make the database anew for these: NOT_MINE, and its error is kept */
int64_t unread_settle(int64_t status);                               /* main.S: the status, READ_AGAIN or NOT_MINE */
int64_t run_anew(void);                                              /* held.S: READ_AGAIN, or NOT_MINE if it has run often enough */
int64_t row_date_shown(const DB_VAL *, DATE *, STR *);               /* rows.S: the same as row_date_of, and as `br` prints it */
int64_t row_date_of(const DB_VAL *, DATE *); /* rows.S: a column with a date. 0, or something else */
int64_t row_date_usual(DB_VAL *, uint64_t needed); /* rows.S: a number or an empty text becomes the text, or NULL, that `br` makes of it. 0, or something else */
int64_t row_one_unindexed(SETUP *setup, const uint8_t *id, uint64_t n, ISSUE *out, uint64_t is_brief);
int64_t merge_warn_pending_ro(const DB *db);                     /* emit sync_merge_pending warning once for read-only command; 0 or NOT_MINE */
int64_t damage_is_phantom_empty(const DB *db, uint32_t root);    /* 1 if the engine takes this page's kind for an empty table */
int64_t damage_is_zero_page(const DB *db, uint32_t root);
uint64_t damage_pages_seen(const DB *db);          // how many pages the engine takes the database to have
int64_t damage_openread_err(const DB *db, uint32_t root);
int64_t damage_seq_full_err(void);
void recovery_refused(SETUP *setup, const STR *why);              /* damage.S: br's error for a database that it can't open, and so doesn't make anew either */
int64_t open_refused(SETUP *setup, uint64_t how, const STR *inner);   /* the engine's words `inner`, in br's error or its warning for a read */
int64_t open_refused_disposition(void);                          /* 0 this command doesn't look, 1 it must refuse, 2 it reads on and warns */
int64_t open_refused_warned(void);                               /* 1 if that warning is out: nothing is synchronized by itself then */
int64_t file_config_ro_probe(SETUP *setup);                      /* config list/get pre-open probe for opener lease & ns sidecars */
int64_t rows_check_labels_corrupt(void);                         /* rows.S: 0, or the error of a labels table that was found damaged */

/* heal.S: databases of older schemas */
int64_t heal_startup(SETUP *setup, int64_t emit_fault);          /* 0 go on, 1 go on as with --no-db, NOT_MINE */
int64_t heal_on_dir_fail(SETUP *setup, int64_t emit_fault);
uint64_t jsonl_excluded(const uint8_t *p, uint64_t n);              /* setup.S: 1 if br never takes a file of that name for issues.jsonl */
int64_t heal_engine_says(SETUP *setup, STR *said);                /* heal.S: 1 the WAL has lost its index, 2 the engine can't open the schema and why, 0 neither */
uint64_t schema_row_known(const DB_VAL *vals);                    /* doc_write.S: 1 if a row of sqlite_master (5 values) says what br's releases say for schema 19 */
int64_t doc_migrate_startup(SETUP *setup, uint64_t zero, STR *before, STR *reason, uint64_t *from);   /* doc_write.S: a database of schema 13 to 18: 0 migrated, 1 br refuses it, 256 + status, NOT_MINE */
int64_t heal_observed(SETUP *setup, uint32_t *found);                /* 0: an older schema that opens; NOT_MINE. Says nothing */
int64_t heal_open_any_schema(const char *path, DB *out);         /* reads only, and changes nothing. 0 or NOT_MINE */
int64_t schema_text_odd(const uint8_t *text, uint64_t len);     /* db.S: 1 where a text of the schema has the word "without" or "virtual" */
extern uint64_t g_heal_warned;                                   /* heal.S: 1 it has warned of this database, and the command goes on: it takes no write lock for it */
uint64_t heal_mute(SETUP *su);                                   /* heal.S: 1 if br's engine finds a fault in this database's older schema, and answers nothing */
int64_t heal_schema_opens(DB *db);                               /* 0 if br's engine can read each row of the schema. NOT_MINE otherwise, or if that isn't sure */
extern uint64_t g_rc_watched;                                    /* recover.S: 1 once it has looked at the files beside the database, for a command that only looks */
int64_t heal_shm_short(const char *db_path, DB *db);             /* 1 where a -shm that isn't whole lies beside a -wal with a head: br's engine can't open it */
int64_t heal_look_open(SETUP *setup, DB *db);                    /* where and info beside such a -shm: br warns, and reads a copy whose index its engine makes anew. 0, or NOT_MINE: open it as ever */
int64_t heal_doctor_audit(SETUP *setup, void *info);
int64_t heal_file_builds(void *heal);                            /* 0 if a database can be made of issues.jsonl alone, or NOT_MINE. Changes nothing */
int64_t import_carry(PAGER *pager, DB *db, const DATE *now, ISSUE *const *issues, uint64_t n);   /* import.S: issues of an older database into this new one, as they are. 0 or NOT_MINE */
int64_t change_carry(PAGER *pager, const DB *db, const DATE *now, void *rows, uint64_t n);   /* tables.S: the same, of IMPORT_ROWs */
int64_t heal_doctor_rebuild(void *heal, const STR *jsonl, const STR *dirty_ids, uint64_t n_dirty, const DATE *now, ISSUE *const *issues);   /* 0, 1 try again: the tracker changed before the locks, NOT_MINE */
int64_t heal_emit_pending_merge_ro(const DB *db);                /* 0 none, 1 emitted sync_merge_pending warning into g_notice, NOT_MINE */
int64_t heal_emit_pm_unknown_for_db(const char *db_path);        /* 0 emitted sync_merge_pending_unknown warning into g_notice, NOT_MINE */
int64_t projection_counts(const char *db_path, uint64_t out[8]);   /* doctordb.S: for info --projections. 0 or NOT_MINE */

/* mend.S: rows of `metadata` that br puts right whenever it opens a database to write */
uint64_t mend_opens(void);                                       /* 1 this command opens the database to write */
void mend_look(const DB *db, const SETUP *setup);                /* store_ready: keeps what is wrong. It changes nothing */
int64_t unsaved_hold(SETUP *setup, uint64_t kind, HOLD *hold);   /* import.S: hold_take, and beside unsaved changes and a changed issues.jsonl without .transition.lock */
void mend_reads(const DB *db, const SETUP *setup);               /* the same for a command that only reads, where br opens it to write in spite of it */
extern uint64_t g_unsaved_same;                                  /* rows.S: 1 with g_unsaved: the file is as noted, and only the mark of a whole import is missing */
extern uint64_t g_unsaved;                                        /* rows.S: 1 unsaved changes beside a changed issues.jsonl. 2 done what br does then. 3 it couldn't */
int64_t auto_dirty(const DB *db);                                /* import.S: 1 if something is unsaved, 0 if not, NOT_MINE in the middle of a merge */
extern uint64_t g_autosync[3];                                   /* autosync.S: STR the folder, and what became of .sync.lock */
extern uint64_t g_je_line;                                       /* errors.S: the number of the one line that error_jsonl is asked about, where br only wants the id. Else 0 */
void mend_begin(void);                                           /* pager_open: a new pager, which nobody has looked after */
int64_t mend_rows(CHANGE *change, const DB *view);               /* tables.S, before the first change in a pager. 0 or NOT_MINE */
extern uint64_t g_mend_alone;                                    /* 1 while mend_settle writes rows of `metadata` and nothing else */
int64_t mend_settle(uint64_t status);                            /* main.S, behind the command, which ended so: writes them if the command has not. 0 or NOT_MINE */
/* recover.S, main.S */
void recover_startup(const SETUP *setup, uint64_t disabled);     /* a WAL whose index is lost: ends the program if br does. Once in a run, before anything is read */
int64_t recover_unsound(const char *path);                       /* 1 if br's engine takes the file for damaged: pages that nothing uses, or indexes with rows that their condition leaves out */
void command_ends(void);                                         /* ends the program with the error of fault_keep, or as not ported, before the command has begun */

/* wal.S */
int64_t wal_head_good(DB *db);                                  /* 1 where `db` has a -wal, and its head is one */
int64_t wal_index_cut(DB *db);                                  /* 1 where the -shm of `db` fits its -wal and is cut off (96 to 32767 bytes); the head of the -wal has to be good */
int64_t wal_frames_refused(DB *db, STR *why);                   /* 1 where br refuses to index the frames of the -wal of `db`, and why; its head has to be good */
int64_t wal_load(DB *db, uint8_t *page, uint64_t n, uint32_t main_mode);
int64_t wal_not_database(const SETUP *setup, uint64_t beside_log); /* wal.S: 1 if the database's file has bytes and isn't one. beside_log 0: only without a log */
int64_t wal_not_database_words(const char *path, STR *out);    /* the engine's words for such a file, from "Database error: " on; 0 or NOT_MINE */
int64_t wal_not_database_says(SETUP *setup, uint64_t plain);   /* br's words for that, behind the writers' locks, and its status. plain: never about recovery */
int64_t wal_check_no_header(const SETUP *setup);                 /* a file that is no database, beside a -wal */
int64_t wal_take(int64_t fd, uint64_t n);                        /* the file's first n bytes in new memory, and closes it. Their address, or NOT_MINE. Never mapped: somebody else may shorten it */
int64_t wal_settle(void);                                        /* main.S: mends loose namespace sidecars under HOLD_TWO only after the command has its answer. 0 or NOT_MINE */
void    wal_emit_empty_schema_warn(SETUP *setup);                /* write.S: emits sync_merge_pending_unknown schema warning for 0-byte DB read-only open */
int64_t wal_quarantine_torn_locked(SETUP *setup);                /* heal.S: quarantines 1..31B torn -wal (+ -shm) into .br_recovery while caller holds HOLD_ALL_WRITE. 0 or NOT_MINE */

/* tables.S, jsonl.S */
int64_t change_clear_dirty(CHANGE *change);                      /* an export that had only wisps to write */
void    change_set_bypass(const STR *reason);                    /* the next change of a status gets the event of a bypassed policy, too. 0: no more */
void    change_set_unimported(uint64_t mode);                    /* bit 0: set jsonl_unimported_source="true"; bit 1: exact incremental receipts (empty if absent) */
void    change_set_attribution(const STR *attr4);                /* 4 STRs: agent_name, harness, model, session; 0 clears */
void    change_resolve_attr(const LINE *line, uint64_t flags, STR out4[4]); /* bit 0: CLI/BR_* agent,harness,model; bit 1: BR_SESSION */
int64_t change_read_cap_state(const DB *db, POLICY_CAP_OCC **occ_out, uint64_t *nocc_out, POLICY_CAP_EXEMPT **ex_out, uint64_t *nex_out);
uint64_t change_has_leaving_exemption(const POLICY_CAP_EXEMPT *ex, uint64_t nex, const POLICY_CAP_MOVE *moves, uint64_t nmoves);
int64_t change_close_metadata(CHANGE *change, const STR *issue_id, const STR *reason, const STR *gates, uint64_t n);
const uint8_t *json_pass(const uint8_t *p, const uint8_t *end);                  /* behind a JSON value as serde passes over it, or 0 */
const uint8_t *json_skip(const uint8_t *p, const uint8_t *end, uint64_t open);   /* behind one that serde_json::Value takes, or 0 */
int64_t nodb_refused(SETUP *setup, const STR *file, uint64_t locked);             /* import.S: with --no-db, keeps what br says of a file that jsonl_read refused. NOT_MINE */
void bars_read(const STR *file);
void bars_opened(uint64_t finished, uint64_t records);           /* bars.S: with --no-db so many of the import's three bars are finished */
void bars_imported(uint64_t finished, uint64_t records);         /* the same for the import that `sync` was asked for */
void bars_repaired(uint64_t records);                            /* and that of `doctor --repair`. On one terminal it is drawn now, behind what is put out already */
uint64_t one_terminal(void);                                     /* main.S: 1 if standard output and standard error are the same terminal */
void note_here(uint64_t out_len);                                /* out_as_note, but on one terminal it stays where it is */
void bars_exported(uint64_t issues);                             /* `sync` has written issues.jsonl */
void bars_again(void);                                           /* and br has opened that storage once more */
void bars_out(void);                                             /* main.S: they are drawn, if there is a terminal */
int64_t jsonl_no_value(void);                 /* not 0 if the last jsonl_read met a line with IB_NO_VALUE */
int64_t jsonl_seq_full(void);                                    /* 1 if the last jsonl_read met a comment's id at the end of the numbers */

/* cmd_config.S: a tracker that isn't there, and one whose database can't be read, before a command that needs neither */
uint64_t tracker_missing(void);
int64_t  db_precheck(SETUP *setup);

/* the commands that handlers.h names, and those that they call */
int64_t cmd_agents(void);
int64_t cmd_capabilities(void);
int64_t cmd_changelog(void);
int64_t cmd_completions(void);
int64_t cmd_config_get(void);
int64_t cmd_config_list(void);
int64_t cmd_config_path(void);
int64_t cmd_config_schema(void);
int64_t cmd_coordination(void);
int64_t cmd_epic_status(void);
int64_t cmd_gate_list(void);
int64_t cmd_label_list(void);
int64_t cmd_label_list_all(void);
int64_t cmd_query(void);
int64_t cmd_query_list(void);
int64_t cmd_query_run(void);
int64_t cmd_robot_docs(void);
int64_t cmd_scheduler(void);
int64_t cmd_schema(void);

/* parts.S, parts.h: a command whose ids lead to other trackers */
typedef struct PART PART;
int64_t parts_ask(const SETUP *local, const char *const *words, uint64_t nwords, int64_t (*handler)(void), uint64_t before);
                                                                 /* 0: all ids are the line's own tracker's. PARTS_DONE | status: the command has run, once for each
                                                                  * tracker, and its answer is in CTX. Or NOT_MINE */
/* elsewhere.S: a command whose ids all lead to one other tracker runs there, as if it had been given in that folder */
int64_t elsewhere_try(void);                                     /* main.S, behind a NOT_MINE: READ_AGAIN if the command has to run once more, for that tracker; a status; or NOT_MINE */
uint64_t elsewhere_first(void);                                  /* for a command whose own tracker br leaves alone where its id leads elsewhere: 1 if it does */
uint64_t elsewhere_unseen(const SETUP *setup);                   /* 1 if br never looks at the files of the line's own tracker: --no-db, and an id leads elsewhere */
// uint64_t elsewhere_unopened(const SETUP *setup): 1 if br doesn't make the own tracker's database where there is none (elsewhere.S)
uint64_t elsewhere_gated(void);                                  /* 1 if such a run neither imports nor exports */
int64_t elsewhere_locks(const SETUP *setup);                     /* setup.S: br's locks there for a command that only looks, with --no-db. 0, a status, or NOT_MINE */
void elsewhere_hush(void);                                       /* main.S: nothing of a pending merge is said of the other tracker */
int64_t label_words(void);                                       /* what label add and remove say of their words alone: 0, a status, or NOT_MINE */
uint64_t elsewhere_looks(void);                                  /* 1 while elsewhere_try asks whether the line can run in another tracker */
const char *elsewhere_dir(void);                                 /* its folder in such a run, else 0 */
int64_t elsewhere_touched(STR *id, STR *actor);                  /* 1 with what the line's own last-touched says, in such a run, else 0 */
void elsewhere_settle(uint64_t status);                                     /* main.S: what the line's own tracker still has to write */
int64_t part_busy(const char *dir);                              /* parts.S: br's error for a command that came to nothing in that tracker, or NOT_MINE */
int64_t part_says_busy(const char *dir);                         /* parts.S: hold_take's error as br words it for that tracker */
void text_more(STR *text, const uint8_t *p, uint64_t n);         /* parts.S: p goes behind the text, in a new place */
int64_t elsewhere_place(STR *path, STR *actor);                  /* 1 with the line's own last-touched and who writes there, in such a run, else 0 */
int64_t label_id_like(const uint8_t *p, uint64_t n);             /* cmd_label.S: 1 if br's parse_id takes it for an id */
void touched_actor(SETUP *setup, STR *actor);                    /* file.S: whom last_touched writes down */
uint64_t mend_due(void);                                         /* mend.S: 1 if mend_settle would write something */
PART *part_now(void);                                            /* in such a run: the part that it is for. Else 0 */
PART *part_running(void);                                        /* the same, but also if the whole command is one part (projects.S) */
int64_t setup_can_lock(SETUP *setup);                             /* 0 if br gets its locks on this other tracker, 1 if not, or NOT_MINE; they're let go */
void part_fresh(PART *part);                                     /* all is as before the command's first run, for this part */
void part_go(PART *part, int64_t (*handler)(void));              /* runs it */
int64_t part_settle(PART *part, int64_t (*handler)(void));       /* writes what it has to write. 0, 1 if its status is another one now, or NOT_MINE */
int64_t parts_alone(PART *part, int64_t (*handler)(void));       /* the whole command as one part: PARTS_DONE | status, or NOT_MINE */
void part_may_lead(void);                                       /* an id of the line may belong to another tracker */
uint64_t part_leads(void);                                       /* 1 behind that */
uint64_t part_gated(STR *said);                                  /* 1 if br's main has said that a sync merge is or may be pending */
void part_hush(STR *text);                                       /* without the lines about a merge that is or may be pending */
void part_gate_lines(STR *text);                                /* parts.S: only the lines of it that br's main says of the line's own tracker, before the command begins */
uint64_t part_no_sync(void);                                     /* 1 if this run neither imports nor exports, since br has turned that off */

/* projects.S: links to external:PROJECT:CAPABILITY, where the configuration names PROJECT's folder */
uint64_t projects_known(void);                                   /* for a link that keeps an issue waiting: 1 if project_has can answer. 0: not yet. The command goes on as
                                                                  * without that link, and calls projects_ask where br asks */
int64_t projects_ask(SETUP *own, int64_t (*handler)(void));      /* 0: go on, all is known. Else that is the command's status, perhaps with PARTS_DONE, or NOT_MINE */
int64_t projects_links(const SET *set);                          /* calls projects_known if any issue waits for another project. 0 or NOT_MINE */
void project_title(const uint8_t *p, uint64_t n, STR *title, STR *status);   /* how br shows such a link; each of the two may be 0 */
uint64_t project_has(const uint8_t *p, uint64_t n);              /* 1 if this link is satisfied */
int64_t projects_look(PART *part);                               /* parts.S: looks into them. 0 or NOT_MINE */
int64_t projects_settle(PART *part);                             /* parts.S: writes what was imported there. 0, 1 if one says something else now, or NOT_MINE */

uint64_t part_is_abroad(void);                                   /* 1 if that is another tracker than the line's own */
void part_opened(SETUP *setup);                                  /* the command says so once its tracker is open */
void part_piece(uint64_t i);                                     /* what was put out so far is what id i of this part gives */

#endif
