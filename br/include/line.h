/* line.h: generated command & option tables for all 102 commands (1,837 options) of br 0.7.6.
 * Source: beads_rattle docs/surface/br-0.7.6-help.json, shell/src/line.rt, line/more.rt, usage.rt.
 * Include directly in C or .S for CMD_* and OPT_* constants; line.S defines LINE_DEFINE_TABLES. */
#ifndef BR_LINE_H
#define BR_LINE_H

/* ---- Command IDs (0..101 match br-0.7.6-help.json) ---- */
#define CMD_ROOT                             0
#define CMD_AGENTS                           1
#define CMD_AUDIT                            2
#define CMD_BLOCKED                          3
#define CMD_CAPABILITIES                     4
#define CMD_CAPACITY                         5
#define CMD_CHANGELOG                        6
#define CMD_CLOSE                            7
#define CMD_COMMENTS                         8
#define CMD_COMPLETIONS                      9
#define CMD_CONFIG                           10
#define CMD_COORDINATION                     11
#define CMD_COUNT                            12
#define CMD_CREATE                           13
#define CMD_DEFER                            14
#define CMD_DELETE                           15
#define CMD_DEP                              16
#define CMD_DOCTOR                           17
#define CMD_EPIC                             18
#define CMD_GATE                             19
#define CMD_GRAPH                            20
#define CMD_HISTORY                          21
#define CMD_INFO                             22
#define CMD_INIT                             23
#define CMD_LABEL                            24
#define CMD_LINT                             25
#define CMD_LIST                             26
#define CMD_ORPHANS                          27
#define CMD_Q                                28
#define CMD_QUERY                            29
#define CMD_READY                            30
#define CMD_REOPEN                           31
#define CMD_ROBOT_DOCS                       32
#define CMD_SCHEDULER                        33
#define CMD_SCHEMA                           34
#define CMD_SEARCH                           35
#define CMD_SHOW                             36
#define CMD_STALE                            37
#define CMD_STATS                            38
#define CMD_STATUS                           39
#define CMD_SYNC                             40
#define CMD_UNDEFER                          41
#define CMD_UPDATE                           42
#define CMD_VCS_STATUS                       43
#define CMD_UPGRADE                          44
#define CMD_VERSION                          45
#define CMD_WHERE                            46
#define CMD_AUDIT_RECORD                     47
#define CMD_AUDIT_COORDINATION               48
#define CMD_AUDIT_LABEL                      49
#define CMD_AUDIT_LOG                        50
#define CMD_AUDIT_SUMMARY                    51
#define CMD_CAPACITY_EXEMPT                  52
#define CMD_CAPACITY_RENEW                   53
#define CMD_CAPACITY_REVOKE                  54
#define CMD_CAPACITY_EXEMPTIONS              55
#define CMD_COMMENTS_ADD                     56
#define CMD_COMMENTS_LIST                    57
#define CMD_CONFIG_LIST                      58
#define CMD_CONFIG_GET                       59
#define CMD_CONFIG_SCHEMA                    60
#define CMD_CONFIG_SET                       61
#define CMD_CONFIG_DELETE                    62
#define CMD_CONFIG_EDIT                      63
#define CMD_CONFIG_PATH                      64
#define CMD_COORDINATION_STATUS              65
#define CMD_DEP_ADD                          66
#define CMD_DEP_IMPORT                       67
#define CMD_DEP_REMOVE                       68
#define CMD_DEP_LIST                         69
#define CMD_DEP_TREE                         70
#define CMD_DEP_CYCLES                       71
#define CMD_DOCTOR_CAPABILITIES              72
#define CMD_DOCTOR_ROBOT_DOCS                73
#define CMD_DOCTOR_HEALTH                    74
#define CMD_DOCTOR_LS                        75
#define CMD_DOCTOR_UNDO                      76
#define CMD_DOCTOR_MIGRATE_SCHEMA            77
#define CMD_DOCTOR_EXPLAIN                   78
#define CMD_EPIC_STATUS                      79
#define CMD_EPIC_CLOSE_ELIGIBLE              80
#define CMD_GATE_REPORT                      81
#define CMD_GATE_LIST                        82
#define CMD_HISTORY_LIST                     83
#define CMD_HISTORY_DIFF                     84
#define CMD_HISTORY_RESTORE                  85
#define CMD_HISTORY_PRUNE                    86
#define CMD_LABEL_ADD                        87
#define CMD_LABEL_REMOVE                     88
#define CMD_LABEL_LIST                       89
#define CMD_LABEL_LIST_ALL                   90
#define CMD_LABEL_RENAME                     91
#define CMD_QUERY_SAVE                       92
#define CMD_QUERY_RUN                        93
#define CMD_QUERY_LIST                       94
#define CMD_QUERY_DELETE                     95
#define CMD_ROBOT_DOCS_GUIDE                 96
#define CMD_DOCTOR_MIGRATE_SCHEMA_RECOVER    97
#define CMD_DOCTOR_MIGRATE_SCHEMA_PLAN       98
#define CMD_DOCTOR_MIGRATE_SCHEMA_APPLY      99
#define CMD_DOCTOR_MIGRATE_SCHEMA_UNDO       100
#define CMD_DOCTOR_MIGRATE_SCHEMA_HEAL       101
#define LINE_CMD_COUNT                       102
#define CMD_HELP                             102
#define CMD_HELP_SHORT                       103
#define CMD_VERSION_FLAG                     104
#define CMD_ANY                              0xFFFFFFFF

/* ---- Option slot IDs (canonical across commands; globals 1..13) ---- */
#define OPT_DB                                 1   /* --db */
#define OPT_ACTOR                              2   /* --actor */
#define OPT_JSON                               3   /* --json */
#define OPT_NO_DAEMON                          4   /* --no-daemon */
#define OPT_NO_AUTO_FLUSH                      5   /* --no-auto-flush */
#define OPT_NO_AUTO_IMPORT                     6   /* --no-auto-import */
#define OPT_ALLOW_STALE                        7   /* --allow-stale */
#define OPT_LOCK_TIMEOUT                       8   /* --lock-timeout */
#define OPT_NO_DB                              9   /* --no-db */
#define OPT_VERBOSE                           10   /* --verbose, -v */
#define OPT_QUIET                             11   /* --quiet, -q */
#define OPT_NO_COLOR                          12   /* --no-color */
#define OPT_HELP                              13   /* --help, -h */
#define OPT_VERSION                           14   /* --version, -V (root) / --version (upgrade) */
#define OPT_NOW                               15   /* --now (port-only, root) */
#define OPT_PORT_JSONL                        16   /* --jsonl (port-only, root) */
#define OPT_ACCEPTANCE_CRITERIA               17   /* --acceptance-criteria (alias: --acceptance) */
#define OPT_ACTIVITY                          18   /* --activity */
#define OPT_ACTIVITY_HOURS                    19   /* --activity-hours */
#define OPT_ADD                               20   /* --add */
#define OPT_ADD_ACCEPTANCE                    21   /* --add-acceptance */
#define OPT_ADD_LABEL                         22   /* --add-label */
#define OPT_AGENT_CONTEXT                     23   /* --agent-context */
#define OPT_AGENT_NAME                        24   /* --agent-name */
#define OPT_AGENTS                            25   /* --agents */
#define OPT_ALL                               26   /* --all */
#define OPT_ALLOW_EXTERNAL_JSONL              27   /* --allow-external-jsonl */
#define OPT_ALLOW_REPEATED_REPAIR             28   /* --allow-repeated-repair */
#define OPT_APPEND_NOTES                      29   /* --append-notes */
#define OPT_APPLY                             30   /* --apply */
#define OPT_ASSIGNEE                          31   /* --assignee */
#define OPT_AUTHOR                            32   /* --author */
#define OPT_BACKEND                           33   /* --backend */
#define OPT_BLOCKING_ONLY                     34   /* --blocking-only */
#define OPT_BRIEF                             35   /* --brief */
#define OPT_BUNDLE                            36   /* --bundle */
#define OPT_BUNDLE_EVENTS                     37   /* --bundle-events */
#define OPT_BY                                38   /* --by */
#define OPT_BY_ASSIGNEE                       39   /* --by-assignee */
#define OPT_BY_LABEL                          40   /* --by-label */
#define OPT_BY_PRIORITY                       41   /* --by-priority */
#define OPT_BY_STATUS                         42   /* --by-status */
#define OPT_BY_TYPE                           43   /* --by-type */
#define OPT_BYPASS_POLICY                     44   /* --bypass-policy */
#define OPT_BYPASS_REASON                     45   /* --bypass-reason */
#define OPT_CANDIDATE_LIMIT                   46   /* --candidate-limit */
#define OPT_CASCADE                           47   /* --cascade */
#define OPT_CHECK                             48   /* --check */
#define OPT_CHECK_ACCEPTANCE                  49   /* --check-acceptance */
#define OPT_CLAIM                             50   /* --claim */
#define OPT_COMMAND                           51   /* --command (alias: --for) */
#define OPT_COMMENTS                          52   /* --comments */
#define OPT_COMPACT                           53   /* --compact */
#define OPT_DAYS                              54   /* --days */
#define OPT_DEFER                             55   /* --defer */
#define OPT_DEFERRED                          56   /* --deferred */
#define OPT_DEPENDENCIES                      57   /* --dependencies */
#define OPT_DEPS                              58   /* --deps */
#define OPT_DESC_CONTAINS                     59   /* --desc-contains */
#define OPT_DESCRIPTION                       60   /* --description (alias: --body) */
#define OPT_DESCRIPTION_FILE                  61   /* --description-file */
#define OPT_DESIGN                            62   /* --design */
#define OPT_DETAILED                          63   /* --detailed */
#define OPT_DETAILS                           64   /* --details */
#define OPT_DIRECTION                         65   /* --direction */
#define OPT_DISCARD_DB_ONLY                   66   /* --discard-db-only */
#define OPT_DOT                               67   /* --dot */
#define OPT_DRY_RUN                           68   /* --dry-run */
#define OPT_DUE                               69   /* --due */
#define OPT_ELIGIBLE_ONLY                     70   /* --eligible-only */
#define OPT_EPHEMERAL                         71   /* --ephemeral */
#define OPT_EPIC                              72   /* --epic */
#define OPT_ERROR                             73   /* --error */
#define OPT_ERROR_POLICY                      74   /* --error-policy */
#define OPT_ESTIMATE                          75   /* --estimate */
#define OPT_EXCLUDE_LABEL                     76   /* --exclude-label */
#define OPT_EXIT_CODE                         77   /* --exit-code */
#define OPT_EXPECT_PLAN_SHA256                78   /* --expect-plan-sha256 */
#define OPT_EXPIRES                           79   /* --expires */
#define OPT_EXPORT_PARALLELISM                80   /* --export-parallelism */
#define OPT_EXTERNAL_REF                      81   /* --external-ref */
#define OPT_FIELDS                            82   /* --fields */
#define OPT_FILE                              83   /* --file */
#define OPT_FIX                               84   /* --fix */
#define OPT_FLUSH_ONLY                        85   /* --flush-only */
#define OPT_FORCE                             86   /* --force */
#define OPT_FORCE_DB                          87   /* --force-db */
#define OPT_FORCE_JSONL                       88   /* --force-jsonl */
#define OPT_FORMAT                            89   /* --format */
#define OPT_FROM_FILE                         90   /* --from-file */
#define OPT_GATE                              91   /* --gate */
#define OPT_GIT_RUNTIME_FILES                 92   /* --git-runtime-files */
#define OPT_GROUP                             93   /* --group */
#define OPT_HARD                              94   /* --hard */
#define OPT_HARNESS                           95   /* --harness */
#define OPT_HISTORY                           96   /* --history */
#define OPT_ID                                97   /* --id */
#define OPT_IF_UNCHANGED                      98   /* --if-unchanged */
#define OPT_IMPORT_ONLY                       99   /* --import-only */
#define OPT_INCLUDE_CLOSED                   100   /* --include-closed */
#define OPT_INCLUDE_DB                       101   /* --include-db */
#define OPT_INCLUDE_DEFERRED                 102   /* --include-deferred */
#define OPT_INCLUDE_JSONL                    103   /* --include-jsonl */
#define OPT_INCLUDE_TEMPLATES                104   /* --include-templates */
#define OPT_ISSUE_ID                         105   /* --issue-id */
#define OPT_JSONL                            106   /* --jsonl */
#define OPT_KEEP                             107   /* --keep */
#define OPT_KIND                             108   /* --kind */
#define OPT_LABEL                            109   /* --label */
#define OPT_LABEL_ANY                        110   /* --label-any */
#define OPT_LABELS                           111   /* --labels */
#define OPT_LIMIT                            112   /* --limit */
#define OPT_LIST                             113   /* --list */
#define OPT_LONG                             114   /* --long */
#define OPT_MANIFEST                         115   /* --manifest */
#define OPT_MAX_BYTES                        116   /* --max-bytes */
#define OPT_MAX_DEPTH                        117   /* --max-depth */
#define OPT_MERGE                            118   /* --merge */
#define OPT_MESSAGE                          119   /* --message (alias: --content) */
#define OPT_METADATA                         120   /* --metadata */
#define OPT_MIGRATE_SOURCE_REPO_PATH         121   /* --migrate-source-repo-path */
#define OPT_MODEL                            122   /* --model */
#define OPT_NO_ACTIVITY                      123   /* --no-activity */
#define OPT_NO_WRAP                          124   /* --no-wrap */
#define OPT_NOTE                             125   /* --note */
#define OPT_NOTES                            126   /* --notes */
#define OPT_NOTES_CONTAINS                   127   /* --notes-contains */
#define OPT_OFFSET                           128   /* --offset */
#define OPT_OLDER_THAN                       129   /* --older-than */
#define OPT_ONLY                             130   /* --only */
#define OPT_ORPHANS                          131   /* --orphans */
#define OPT_OUTPUT                           132   /* --output */
#define OPT_OVERDUE                          133   /* --overdue */
#define OPT_OWNER                            134   /* --owner */
#define OPT_OWNER_KIND                       135   /* --owner-kind */
#define OPT_PARENT                           136   /* --parent */
#define OPT_PLAN_TOKEN                       137   /* --plan-token */
#define OPT_PREFIX                           138   /* --prefix */
#define OPT_PREREQUISITES                    139   /* --prerequisites */
#define OPT_PRETTY                           140   /* --pretty */
#define OPT_PRIORITY                         141   /* --priority */
#define OPT_PRIORITY_MAX                     142   /* --priority-max */
#define OPT_PRIORITY_MIN                     143   /* --priority-min */
#define OPT_PROJECT                          144   /* --project */
#define OPT_PROJECTIONS                      145   /* --projections */
#define OPT_PROMPT                           146   /* --prompt */
#define OPT_PROVIDER                         147   /* --provider */
#define OPT_QUICK                            148   /* --quick */
#define OPT_REASON                           149   /* --reason */
#define OPT_REBUILD                          150   /* --rebuild */
#define OPT_RECONCILE                        151   /* --reconcile */
#define OPT_RECONCILE_ADDITIVE               152   /* --reconcile-additive */
#define OPT_RECURSIVE                        153   /* --recursive */
#define OPT_REMOVE                           154   /* --remove */
#define OPT_REMOVE_LABEL                     155   /* --remove-label */
#define OPT_RENAME_PREFIX                    156   /* --rename-prefix */
#define OPT_REPAIR                           157   /* --repair (alias: --fix) */
#define OPT_REPAIR_INDEXES                   158   /* --repair-indexes */
#define OPT_RESERVATIONS                     159   /* --reservations */
#define OPT_RESOLVE_SOURCE_ID                160   /* --resolve-source-id */
#define OPT_RESPONSE                         161   /* --response */
#define OPT_REVERSE                          162   /* --reverse */
#define OPT_ROBOT                            163   /* --robot */
#define OPT_ROBOT_TRIAGE                     164   /* --robot-triage */
#define OPT_RUNTIME_FILES                    165   /* --runtime-files */
#define OPT_SCHEMA                           166   /* --schema */
#define OPT_SELFTEST                         167   /* --selftest */
#define OPT_SELFTEST_DIR                     168   /* --selftest-dir */
#define OPT_SESSION                          169   /* --session */
#define OPT_SET_LABELS                       170   /* --set-labels (alias: --labels) */
#define OPT_SHORT                            171   /* --short */
#define OPT_SILENT                           172   /* --silent */
#define OPT_SINCE                            173   /* --since */
#define OPT_SINCE_COMMIT                     174   /* --since-commit */
#define OPT_SINCE_TAG                        175   /* --since-tag */
#define OPT_SKIP                             176   /* --skip */
#define OPT_SKIP_INVALID_RECORDS             177   /* --skip-invalid-records */
#define OPT_SLUG                             178   /* --slug */
#define OPT_SORT                             179   /* --sort */
#define OPT_SOURCE_REPO                      180   /* --source-repo */
#define OPT_SOURCE_REPO_PATH                 181   /* --source-repo-path */
#define OPT_STALE_CLAIM_HOURS                182   /* --stale-claim-hours */
#define OPT_STATS                            183   /* --stats */
#define OPT_STATUS                           184   /* --status */
#define OPT_STDIN                            185   /* --stdin */
#define OPT_SUGGEST_NEXT                     186   /* --suggest-next */
#define OPT_THANKS                           187   /* --thanks */
#define OPT_TIMEOUT_MS                       188   /* --timeout-ms */
#define OPT_TITLE                            189   /* --title */
#define OPT_TITLE_CONTAINS                   190   /* --title-contains */
#define OPT_TO                               191   /* --to */
#define OPT_TOOL_NAME                        192   /* --tool-name */
#define OPT_TRANSITION_COMMENT               193   /* --transition-comment */
#define OPT_TREE                             194   /* --tree */
#define OPT_TYPE                             195   /* --type */
#define OPT_UNASSIGNED                       196   /* --unassigned */
#define OPT_UNCHECK_ACCEPTANCE               197   /* --uncheck-acceptance */
#define OPT_UNSAFE_AUTO_FIX                  198   /* --unsafe-auto-fix */
#define OPT_UNTIL                            199   /* --until */
#define OPT_UPDATE                           200   /* --update */
#define OPT_USER                             201   /* --user */
#define OPT_WHATS_NEW                        202   /* --whats-new */
#define OPT_WITNESS                          203   /* --witness */
#define OPT_WITNESS_CHUNK_LINES              204   /* --witness-chunk-lines */
#define OPT_WITNESS_PARALLELISM              205   /* --witness-parallelism */
#define OPT_WRAP                             206   /* --wrap */
#define OPT_SLOT_COUNT                       207

/* ---- Value parser kinds (TAKES_*) ---- */
#define TAKES_FLAG           0
#define TAKES_COUNT          1
#define TAKES_HELP           2
#define TAKES_TEXT           3
#define TAKES_PATH           4
#define TAKES_HYPHEN         5
#define TAKES_MAYBE          6
#define TAKES_NATURAL        7
#define TAKES_MOMENT         8
#define TAKES_BYTE           9
#define TAKES_MEDIUM         10
#define TAKES_SIGNED         11
#define TAKES_LONG           12
#define TAKES_ONEOF          13
#define TAKES_BASIC          14
#define TAKES_FORMAT         15
#define TAKES_SORT           16

/* ---- Option row flags (OF_*) ---- */
#define OF_MANY              1
#define OF_MULTI_VALS        2
#define OF_REQUIRED          4
#define OF_PORT_ONLY         8

/* ---- Command row flags (CF_*) ---- */
#define CF_IS_GROUP          1
#define CF_SUBCMD_REQ        2
#define CF_POS0_REQ          4
#define CF_POS1_REQ          8
#define CF_POS0_MULTI        16
#define CF_POS1_MULTI        32
#define CF_POS0_PATH         64
#define CF_POS0_MAX2         128
#define CF_POS0_UNLESS_LIST  256
#define CF_LOCAL_JSON        512

/* ---- Table row byte offsets ---- */
#define CR_NAME              0   /* u16 strpool offset */
#define CR_ALIAS             2   /* u16 strpool offset, 0 if none */
#define CR_PARENT            4   /* u16 parent cmd_id, 0xFFFF for root */
#define CR_OPT_START         6   /* u16 index in line_own_opts */
#define CR_OPT_COUNT         8   /* u16 count in line_own_opts */
#define CR_CONF_START        10  /* u16 index in line_conflicts */
#define CR_CONF_COUNT        12  /* u8 */
#define CR_REQ_START         13  /* u8 index in line_requires */
#define CR_REQ_COUNT         14  /* u8 */
#define CR_POS_COUNT         15  /* u8 (0, 1, or 2) */
#define CR_FLAGS             16  /* u16 CF_* */
#define CR_POS0_ENUM         18  /* u16 strpool offset, 0 if none */
#define CR_SIZE              24

#define OR_NAME              0   /* u16 strpool offset (without --) */
#define OR_ALIAS             2   /* u16 strpool offset, 0 if none */
#define OR_ENUM              4   /* u16 strpool offset for TAKES_ONEOF, 0 if none */
#define OR_SLOT              6   /* u16 OPT_* slot */
#define OR_SHORT             8   /* u8 ASCII short letter, 0 if none */
#define OR_TAKES             9   /* u8 TAKES_* */
#define OR_FLAGS             10  /* u8 OF_* */
#define OR_SIZE              16

#define CP_A                 0   /* u16 OPT_* or CONF_POS0 */
#define CP_B                 2   /* u16 OPT_* or CONF_POS0 */
#define CP_SIZE              4
#define CONF_POS0            0xFF00
#define CONF_POS1            0xFF01

#define RP_SRC               0   /* u16 OPT_* */
#define RP_NEED              2   /* u16 OPT_* */
#define RP_SIZE              4

#define LINE_GLOBAL_COUNT    13
#define LINE_OWN_COUNT       464
#define LINE_CONF_COUNT      46
#define LINE_REQ_COUNT       12

#ifdef LINE_DEFINE_TABLES

.macro LINE_STRPOOL
    .byte 0, 100, 98, 0, 97, 99, 116, 111, 114, 0, 106, 115, 111, 110, 0, 110
    .byte 111, 45, 100, 97, 101, 109, 111, 110, 0, 110, 111, 45, 97, 117, 116, 111
    .byte 45, 102, 108, 117, 115, 104, 0, 110, 111, 45, 97, 117, 116, 111, 45, 105
    .byte 109, 112, 111, 114, 116, 0, 97, 108, 108, 111, 119, 45, 115, 116, 97, 108
    .byte 101, 0, 108, 111, 99, 107, 45, 116, 105, 109, 101, 111, 117, 116, 0, 110
    .byte 111, 45, 100, 98, 0, 118, 101, 114, 98, 111, 115, 101, 0, 113, 117, 105
    .byte 101, 116, 0, 110, 111, 45, 99, 111, 108, 111, 114, 0, 104, 101, 108, 112
    .byte 0, 118, 101, 114, 115, 105, 111, 110, 0, 110, 111, 119, 0, 106, 115, 111
    .byte 110, 108, 0, 97, 100, 100, 0, 114, 101, 109, 111, 118, 101, 0, 117, 112
    .byte 100, 97, 116, 101, 0, 99, 104, 101, 99, 107, 0, 100, 114, 121, 45, 114
    .byte 117, 110, 0, 102, 111, 114, 99, 101, 0, 97, 103, 101, 110, 116, 115, 0
    .byte 97, 117, 100, 105, 116, 0, 108, 105, 109, 105, 116, 0, 100, 101, 116, 97
    .byte 105, 108, 101, 100, 0, 119, 114, 97, 112, 0, 116, 121, 112, 101, 0, 112
    .byte 114, 105, 111, 114, 105, 116, 121, 0, 108, 97, 98, 101, 108, 0, 102, 111
    .byte 114, 109, 97, 116, 0, 115, 116, 97, 116, 115, 0, 114, 111, 98, 111, 116
    .byte 0, 98, 108, 111, 99, 107, 101, 100, 0, 99, 111, 109, 109, 97, 110, 100
    .byte 0, 102, 111, 114, 0, 99, 97, 112, 97, 98, 105, 108, 105, 116, 105, 101
    .byte 115, 0, 99, 97, 112, 97, 99, 105, 116, 121, 0, 115, 105, 110, 99, 101
    .byte 0, 115, 105, 110, 99, 101, 45, 116, 97, 103, 0, 115, 105, 110, 99, 101
    .byte 45, 99, 111, 109, 109, 105, 116, 0, 99, 104, 97, 110, 103, 101, 108, 111
    .byte 103, 0, 114, 101, 97, 115, 111, 110, 0, 116, 114, 97, 110, 115, 105, 116
    .byte 105, 111, 110, 45, 99, 111, 109, 109, 101, 110, 116, 0, 115, 117, 103, 103
    .byte 101, 115, 116, 45, 110, 101, 120, 116, 0, 115, 101, 115, 115, 105, 111, 110
    .byte 0, 97, 103, 101, 110, 116, 45, 110, 97, 109, 101, 0, 104, 97, 114, 110
    .byte 101, 115, 115, 0, 109, 111, 100, 101, 108, 0, 98, 121, 112, 97, 115, 115
    .byte 45, 112, 111, 108, 105, 99, 121, 0, 98, 121, 112, 97, 115, 115, 45, 114
    .byte 101, 97, 115, 111, 110, 0, 99, 108, 111, 115, 101, 0, 99, 111, 109, 109
    .byte 101, 110, 116, 115, 0, 99, 111, 109, 109, 101, 110, 116, 0, 111, 117, 116
    .byte 112, 117, 116, 0, 99, 111, 109, 112, 108, 101, 116, 105, 111, 110, 115, 0
    .byte 99, 111, 109, 112, 108, 101, 116, 105, 111, 110, 0, 98, 97, 115, 104, 124
    .byte 122, 115, 104, 124, 102, 105, 115, 104, 124, 112, 111, 119, 101, 114, 115, 104
    .byte 101, 108, 108, 124, 112, 119, 115, 104, 124, 101, 108, 118, 105, 115, 104, 0
    .byte 99, 111, 110, 102, 105, 103, 0, 99, 111, 111, 114, 100, 105, 110, 97, 116
    .byte 105, 111, 110, 0, 99, 111, 111, 114, 100, 0, 98, 121, 0, 115, 116, 97
    .byte 116, 117, 115, 124, 112, 114, 105, 111, 114, 105, 116, 121, 124, 116, 121, 112
    .byte 101, 124, 97, 115, 115, 105, 103, 110, 101, 101, 124, 108, 97, 98, 101, 108
    .byte 0, 98, 121, 45, 115, 116, 97, 116, 117, 115, 0, 98, 121, 45, 112, 114
    .byte 105, 111, 114, 105, 116, 121, 0, 98, 121, 45, 116, 121, 112, 101, 0, 98
    .byte 121, 45, 97, 115, 115, 105, 103, 110, 101, 101, 0, 98, 121, 45, 108, 97
    .byte 98, 101, 108, 0, 115, 116, 97, 116, 117, 115, 0, 97, 115, 115, 105, 103
    .byte 110, 101, 101, 0, 117, 110, 97, 115, 115, 105, 103, 110, 101, 100, 0, 105
    .byte 110, 99, 108, 117, 100, 101, 45, 99, 108, 111, 115, 101, 100, 0, 105, 110
    .byte 99, 108, 117, 100, 101, 45, 116, 101, 109, 112, 108, 97, 116, 101, 115, 0
    .byte 116, 105, 116, 108, 101, 45, 99, 111, 110, 116, 97, 105, 110, 115, 0, 101
    .byte 120, 99, 108, 117, 100, 101, 45, 108, 97, 98, 101, 108, 0, 99, 111, 117
    .byte 110, 116, 0, 116, 105, 116, 108, 101, 0, 115, 108, 117, 103, 0, 100, 101
    .byte 115, 99, 114, 105, 112, 116, 105, 111, 110, 0, 98, 111, 100, 121, 0, 100
    .byte 101, 115, 99, 114, 105, 112, 116, 105, 111, 110, 45, 102, 105, 108, 101, 0
    .byte 111, 119, 110, 101, 114, 0, 108, 97, 98, 101, 108, 115, 0, 112, 97, 114
    .byte 101, 110, 116, 0, 100, 101, 112, 115, 0, 101, 115, 116, 105, 109, 97, 116
    .byte 101, 0, 100, 117, 101, 0, 100, 101, 102, 101, 114, 0, 101, 120, 116, 101
    .byte 114, 110, 97, 108, 45, 114, 101, 102, 0, 101, 112, 104, 101, 109, 101, 114
    .byte 97, 108, 0, 97, 99, 99, 101, 112, 116, 97, 110, 99, 101, 45, 99, 114
    .byte 105, 116, 101, 114, 105, 97, 0, 97, 99, 99, 101, 112, 116, 97, 110, 99
    .byte 101, 0, 112, 114, 101, 114, 101, 113, 117, 105, 115, 105, 116, 101, 115, 0
    .byte 97, 103, 101, 110, 116, 45, 99, 111, 110, 116, 101, 120, 116, 0, 115, 105
    .byte 108, 101, 110, 116, 0, 102, 105, 108, 101, 0, 99, 114, 101, 97, 116, 101
    .byte 0, 117, 110, 116, 105, 108, 0, 102, 114, 111, 109, 45, 102, 105, 108, 101
    .byte 0, 99, 97, 115, 99, 97, 100, 101, 0, 104, 97, 114, 100, 0, 100, 101
    .byte 108, 101, 116, 101, 0, 100, 101, 112, 0, 114, 101, 112, 97, 105, 114, 0
    .byte 102, 105, 120, 0, 114, 101, 112, 97, 105, 114, 45, 105, 110, 100, 101, 120
    .byte 101, 115, 0, 97, 108, 108, 111, 119, 45, 114, 101, 112, 101, 97, 116, 101
    .byte 100, 45, 114, 101, 112, 97, 105, 114, 0, 114, 111, 98, 111, 116, 45, 116
    .byte 114, 105, 97, 103, 101, 0, 113, 117, 105, 99, 107, 0, 103, 105, 116, 45
    .byte 114, 117, 110, 116, 105, 109, 101, 45, 102, 105, 108, 101, 115, 0, 111, 110
    .byte 108, 121, 0, 115, 107, 105, 112, 0, 117, 110, 115, 97, 102, 101, 45, 97
    .byte 117, 116, 111, 45, 102, 105, 120, 0, 115, 101, 108, 102, 116, 101, 115, 116
    .byte 0, 115, 101, 108, 102, 116, 101, 115, 116, 45, 100, 105, 114, 0, 107, 101
    .byte 101, 112, 0, 98, 117, 110, 100, 108, 101, 0, 105, 110, 99, 108, 117, 100
    .byte 101, 45, 100, 98, 0, 105, 110, 99, 108, 117, 100, 101, 45, 106, 115, 111
    .byte 110, 108, 0, 98, 117, 110, 100, 108, 101, 45, 101, 118, 101, 110, 116, 115
    .byte 0, 100, 111, 99, 116, 111, 114, 0, 101, 112, 105, 99, 0, 103, 97, 116
    .byte 101, 0, 97, 108, 108, 0, 100, 101, 112, 101, 110, 100, 101, 110, 99, 105
    .byte 101, 115, 0, 99, 111, 109, 112, 97, 99, 116, 0, 100, 111, 116, 0, 103
    .byte 114, 97, 112, 104, 0, 104, 105, 115, 116, 111, 114, 121, 0, 115, 99, 104
    .byte 101, 109, 97, 0, 112, 114, 111, 106, 101, 99, 116, 105, 111, 110, 115, 0
    .byte 119, 104, 97, 116, 115, 45, 110, 101, 119, 0, 116, 104, 97, 110, 107, 115
    .byte 0, 105, 110, 102, 111, 0, 112, 114, 101, 102, 105, 120, 0, 98, 97, 99
    .byte 107, 101, 110, 100, 0, 105, 110, 105, 116, 0, 108, 105, 110, 116, 0, 105
    .byte 100, 0, 108, 97, 98, 101, 108, 45, 97, 110, 121, 0, 112, 114, 105, 111
    .byte 114, 105, 116, 121, 45, 109, 105, 110, 0, 112, 114, 105, 111, 114, 105, 116
    .byte 121, 45, 109, 97, 120, 0, 100, 101, 115, 99, 45, 99, 111, 110, 116, 97
    .byte 105, 110, 115, 0, 110, 111, 116, 101, 115, 45, 99, 111, 110, 116, 97, 105
    .byte 110, 115, 0, 111, 102, 102, 115, 101, 116, 0, 115, 111, 114, 116, 0, 114
    .byte 101, 118, 101, 114, 115, 101, 0, 100, 101, 102, 101, 114, 114, 101, 100, 0
    .byte 111, 118, 101, 114, 100, 117, 101, 0, 108, 111, 110, 103, 0, 112, 114, 101
    .byte 116, 116, 121, 0, 116, 114, 101, 101, 0, 102, 105, 101, 108, 100, 115, 0
    .byte 108, 105, 115, 116, 0, 100, 101, 116, 97, 105, 108, 115, 0, 111, 114, 112
    .byte 104, 97, 110, 115, 0, 113, 0, 113, 117, 101, 114, 121, 0, 105, 110, 99
    .byte 108, 117, 100, 101, 45, 100, 101, 102, 101, 114, 114, 101, 100, 0, 114, 101
    .byte 99, 117, 114, 115, 105, 118, 101, 0, 98, 114, 105, 101, 102, 0, 114, 101
    .byte 97, 100, 121, 0, 114, 101, 111, 112, 101, 110, 0, 114, 111, 98, 111, 116
    .byte 45, 100, 111, 99, 115, 0, 114, 111, 98, 111, 116, 95, 100, 111, 99, 115
    .byte 0, 99, 97, 110, 100, 105, 100, 97, 116, 101, 45, 108, 105, 109, 105, 116
    .byte 0, 115, 116, 97, 108, 101, 45, 99, 108, 97, 105, 109, 45, 104, 111, 117
    .byte 114, 115, 0, 115, 99, 104, 101, 100, 117, 108, 101, 114, 0, 115, 99, 104
    .byte 101, 100, 117, 108, 101, 0, 97, 108, 108, 124, 105, 115, 115, 117, 101, 124
    .byte 105, 115, 115, 117, 101, 45, 119, 105, 116, 104, 45, 99, 111, 117, 110, 116
    .byte 115, 124, 105, 115, 115, 117, 101, 45, 100, 101, 116, 97, 105, 108, 115, 124
    .byte 114, 101, 97, 100, 121, 45, 105, 115, 115, 117, 101, 124, 115, 116, 97, 108
    .byte 101, 45, 105, 115, 115, 117, 101, 124, 98, 108, 111, 99, 107, 101, 100, 45
    .byte 105, 115, 115, 117, 101, 124, 116, 114, 101, 101, 45, 110, 111, 100, 101, 124
    .byte 115, 116, 97, 116, 105, 115, 116, 105, 99, 115, 124, 99, 111, 111, 114, 100
    .byte 105, 110, 97, 116, 105, 111, 110, 45, 115, 116, 97, 116, 117, 115, 124, 97
    .byte 100, 100, 105, 116, 105, 118, 101, 45, 114, 101, 99, 111, 110, 99, 105, 108
    .byte 105, 97, 116, 105, 111, 110, 124, 118, 99, 115, 45, 115, 116, 97, 116, 117
    .byte 115, 124, 101, 114, 114, 111, 114, 124, 99, 111, 109, 109, 97, 110, 100, 115
    .byte 0, 115, 101, 97, 114, 99, 104, 0, 110, 111, 45, 119, 114, 97, 112, 0
    .byte 115, 104, 111, 119, 0, 100, 97, 121, 115, 0, 115, 116, 97, 108, 101, 0
    .byte 97, 99, 116, 105, 118, 105, 116, 121, 0, 110, 111, 45, 97, 99, 116, 105
    .byte 118, 105, 116, 121, 0, 97, 99, 116, 105, 118, 105, 116, 121, 45, 104, 111
    .byte 117, 114, 115, 0, 102, 108, 117, 115, 104, 45, 111, 110, 108, 121, 0, 105
    .byte 109, 112, 111, 114, 116, 45, 111, 110, 108, 121, 0, 115, 107, 105, 112, 45
    .byte 105, 110, 118, 97, 108, 105, 100, 45, 114, 101, 99, 111, 114, 100, 115, 0
    .byte 109, 101, 114, 103, 101, 0, 114, 101, 99, 111, 110, 99, 105, 108, 101, 0
    .byte 119, 105, 116, 110, 101, 115, 115, 0, 114, 101, 99, 111, 110, 99, 105, 108
    .byte 101, 45, 97, 100, 100, 105, 116, 105, 118, 101, 0, 109, 105, 103, 114, 97
    .byte 116, 101, 45, 115, 111, 117, 114, 99, 101, 45, 114, 101, 112, 111, 45, 112
    .byte 97, 116, 104, 0, 97, 112, 112, 108, 121, 0, 101, 120, 112, 101, 99, 116
    .byte 45, 112, 108, 97, 110, 45, 115, 104, 97, 50, 53, 54, 0, 114, 101, 115
    .byte 111, 108, 118, 101, 45, 115, 111, 117, 114, 99, 101, 45, 105, 100, 0, 119
    .byte 105, 116, 110, 101, 115, 115, 45, 99, 104, 117, 110, 107, 45, 108, 105, 110
    .byte 101, 115, 0, 119, 105, 116, 110, 101, 115, 115, 45, 112, 97, 114, 97, 108
    .byte 108, 101, 108, 105, 115, 109, 0, 101, 120, 112, 111, 114, 116, 45, 112, 97
    .byte 114, 97, 108, 108, 101, 108, 105, 115, 109, 0, 102, 111, 114, 99, 101, 45
    .byte 100, 98, 0, 102, 111, 114, 99, 101, 45, 106, 115, 111, 110, 108, 0, 97
    .byte 108, 108, 111, 119, 45, 101, 120, 116, 101, 114, 110, 97, 108, 45, 106, 115
    .byte 111, 110, 108, 0, 109, 97, 110, 105, 102, 101, 115, 116, 0, 101, 114, 114
    .byte 111, 114, 45, 112, 111, 108, 105, 99, 121, 0, 114, 101, 110, 97, 109, 101
    .byte 45, 112, 114, 101, 102, 105, 120, 0, 114, 101, 98, 117, 105, 108, 100, 0
    .byte 115, 121, 110, 99, 0, 117, 110, 100, 101, 102, 101, 114, 0, 100, 101, 115
    .byte 105, 103, 110, 0, 99, 104, 101, 99, 107, 45, 97, 99, 99, 101, 112, 116
    .byte 97, 110, 99, 101, 0, 117, 110, 99, 104, 101, 99, 107, 45, 97, 99, 99
    .byte 101, 112, 116, 97, 110, 99, 101, 0, 97, 100, 100, 45, 97, 99, 99, 101
    .byte 112, 116, 97, 110, 99, 101, 0, 110, 111, 116, 101, 115, 0, 97, 112, 112
    .byte 101, 110, 100, 45, 110, 111, 116, 101, 115, 0, 99, 108, 97, 105, 109, 0
    .byte 105, 102, 45, 117, 110, 99, 104, 97, 110, 103, 101, 100, 0, 97, 100, 100
    .byte 45, 108, 97, 98, 101, 108, 0, 114, 101, 109, 111, 118, 101, 45, 108, 97
    .byte 98, 101, 108, 0, 115, 101, 116, 45, 108, 97, 98, 101, 108, 115, 0, 115
    .byte 111, 117, 114, 99, 101, 45, 114, 101, 112, 111, 0, 115, 111, 117, 114, 99
    .byte 101, 45, 114, 101, 112, 111, 45, 112, 97, 116, 104, 0, 114, 117, 110, 116
    .byte 105, 109, 101, 45, 102, 105, 108, 101, 115, 0, 116, 105, 109, 101, 111, 117
    .byte 116, 45, 109, 115, 0, 118, 99, 115, 45, 115, 116, 97, 116, 117, 115, 0
    .byte 117, 112, 103, 114, 97, 100, 101, 0, 115, 104, 111, 114, 116, 0, 119, 104
    .byte 101, 114, 101, 0, 107, 105, 110, 100, 0, 105, 115, 115, 117, 101, 45, 105
    .byte 100, 0, 112, 114, 111, 109, 112, 116, 0, 114, 101, 115, 112, 111, 110, 115
    .byte 101, 0, 116, 111, 111, 108, 45, 110, 97, 109, 101, 0, 101, 120, 105, 116
    .byte 45, 99, 111, 100, 101, 0, 101, 114, 114, 111, 114, 0, 115, 116, 100, 105
    .byte 110, 0, 114, 101, 99, 111, 114, 100, 0, 108, 111, 103, 0, 115, 117, 109
    .byte 109, 97, 114, 121, 0, 103, 114, 111, 117, 112, 0, 112, 114, 111, 118, 105
    .byte 100, 101, 114, 0, 101, 120, 112, 105, 114, 101, 115, 0, 101, 120, 101, 109
    .byte 112, 116, 0, 114, 101, 110, 101, 119, 0, 114, 101, 118, 111, 107, 101, 0
    .byte 101, 120, 101, 109, 112, 116, 105, 111, 110, 115, 0, 97, 117, 116, 104, 111
    .byte 114, 0, 109, 101, 115, 115, 97, 103, 101, 0, 99, 111, 110, 116, 101, 110
    .byte 116, 0, 112, 114, 111, 106, 101, 99, 116, 0, 117, 115, 101, 114, 0, 103
    .byte 101, 116, 0, 115, 101, 116, 0, 117, 110, 115, 101, 116, 0, 101, 100, 105
    .byte 116, 0, 112, 97, 116, 104, 0, 111, 119, 110, 101, 114, 45, 107, 105, 110
    .byte 100, 0, 115, 119, 97, 114, 109, 45, 97, 103, 101, 110, 116, 124, 104, 117
    .byte 109, 97, 110, 124, 117, 110, 107, 110, 111, 119, 110, 0, 114, 101, 115, 101
    .byte 114, 118, 97, 116, 105, 111, 110, 115, 0, 109, 101, 116, 97, 100, 97, 116
    .byte 97, 0, 105, 109, 112, 111, 114, 116, 0, 114, 109, 0, 100, 105, 114, 101
    .byte 99, 116, 105, 111, 110, 0, 100, 111, 119, 110, 124, 117, 112, 124, 98, 111
    .byte 116, 104, 0, 109, 97, 120, 45, 100, 101, 112, 116, 104, 0, 98, 108, 111
    .byte 99, 107, 105, 110, 103, 45, 111, 110, 108, 121, 0, 99, 121, 99, 108, 101
    .byte 115, 0, 104, 101, 97, 108, 116, 104, 0, 108, 115, 0, 117, 110, 100, 111
    .byte 0, 109, 105, 103, 114, 97, 116, 101, 45, 115, 99, 104, 101, 109, 97, 0
    .byte 101, 120, 112, 108, 97, 105, 110, 0, 101, 108, 105, 103, 105, 98, 108, 101
    .byte 45, 111, 110, 108, 121, 0, 99, 108, 111, 115, 101, 45, 101, 108, 105, 103
    .byte 105, 98, 108, 101, 0, 112, 97, 115, 115, 124, 102, 97, 105, 108, 0, 116
    .byte 111, 0, 110, 111, 116, 101, 0, 114, 101, 112, 111, 114, 116, 0, 100, 105
    .byte 102, 102, 0, 114, 101, 115, 116, 111, 114, 101, 0, 111, 108, 100, 101, 114
    .byte 45, 116, 104, 97, 110, 0, 109, 97, 120, 45, 98, 121, 116, 101, 115, 0
    .byte 112, 114, 117, 110, 101, 0, 108, 105, 115, 116, 45, 97, 108, 108, 0, 114
    .byte 101, 110, 97, 109, 101, 0, 115, 97, 118, 101, 0, 114, 117, 110, 0, 103
    .byte 117, 105, 100, 101, 0, 114, 101, 99, 111, 118, 101, 114, 0, 112, 108, 97
    .byte 110, 0, 112, 108, 97, 110, 45, 116, 111, 107, 101, 110, 0, 100, 105, 115
    .byte 99, 97, 114, 100, 45, 100, 98, 45, 111, 110, 108, 121, 0, 104, 101, 97
    .byte 108, 0
.endm

.macro LINE_CMD_TABLE
    /* [0] (root) */
    .short 0, 0, 65535, 0, 3, 0
    .byte 0, 0, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [1] agents */
    .short 169, 0, 0, 3, 6, 0
    .byte 6, 0, 0, 0
    .short (0), 0, 0, 0
    /* [2] audit */
    .short 176, 0, 0, 9, 0, 6
    .byte 0, 0, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [3] blocked */
    .short 241, 0, 0, 9, 9, 6
    .byte 0, 0, 0, 0
    .short (0), 0, 0, 0
    /* [4] capabilities */
    .short 261, 0, 0, 18, 3, 6
    .byte 0, 0, 0, 0
    .short (0), 0, 0, 0
    /* [5] capacity */
    .short 274, 0, 0, 21, 0, 6
    .byte 0, 0, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [6] changelog */
    .short 312, 0, 0, 21, 4, 6
    .byte 3, 0, 0, 0
    .short (0), 0, 0, 0
    /* [7] close */
    .short 422, 0, 0, 25, 11, 9
    .byte 0, 0, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [8] comments */
    .short 428, 437, 0, 36, 1, 9
    .byte 0, 0, 0, 1
    .short (CF_IS_GROUP), 0, 0, 0
    /* [9] completions */
    .short 452, 464, 0, 37, 1, 9
    .byte 0, 0, 0, 1
    .short (CF_POS0_REQ), 475, 0, 0
    /* [10] config */
    .short 512, 0, 0, 38, 0, 9
    .byte 0, 0, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [11] coordination */
    .short 519, 532, 0, 38, 0, 9
    .byte 0, 0, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [12] count */
    .short 717, 0, 0, 38, 15, 9
    .byte 0, 0, 0, 0
    .short (0), 0, 0, 0
    /* [13] create */
    .short 906, 0, 0, 53, 26, 9
    .byte 2, 0, 0, 1
    .short (0), 0, 0, 0
    /* [14] defer */
    .short 806, 0, 0, 79, 6, 11
    .byte 0, 0, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [15] delete */
    .short 942, 0, 0, 85, 6, 11
    .byte 1, 0, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [16] dep */
    .short 949, 0, 0, 91, 0, 12
    .byte 0, 0, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [17] doctor */
    .short 1137, 0, 0, 91, 17, 12
    .byte 14, 0, 5, 0
    .short (CF_IS_GROUP), 0, 0, 0
    /* [18] epic */
    .short 1144, 0, 0, 108, 0, 26
    .byte 0, 5, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [19] gate */
    .short 1149, 0, 0, 108, 0, 26
    .byte 0, 5, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [20] graph */
    .short 1183, 0, 0, 108, 4, 26
    .byte 1, 5, 0, 1
    .short (0), 0, 0, 0
    /* [21] history */
    .short 1189, 0, 0, 112, 0, 27
    .byte 0, 5, 0, 0
    .short (CF_IS_GROUP), 0, 0, 0
    /* [22] info */
    .short 1233, 0, 0, 112, 4, 27
    .byte 1, 5, 0, 0
    .short (0), 0, 0, 0
    /* [23] init */
    .short 1253, 0, 0, 116, 3, 28
    .byte 0, 5, 0, 0
    .short (0), 0, 0, 0
    /* [24] label */
    .short 216, 0, 0, 119, 0, 28
    .byte 0, 5, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [25] lint */
    .short 1258, 0, 0, 119, 2, 28
    .byte 0, 5, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [26] list */
    .short 1392, 0, 0, 121, 28, 28
    .byte 0, 5, 0, 0
    .short (0), 0, 0, 0
    /* [27] orphans */
    .short 1405, 0, 0, 149, 3, 28
    .byte 0, 5, 0, 0
    .short (0), 0, 0, 0
    /* [28] q */
    .short 1413, 0, 0, 152, 6, 28
    .byte 0, 5, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [29] query */
    .short 1415, 0, 0, 158, 0, 28
    .byte 0, 5, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [30] ready */
    .short 1454, 0, 0, 158, 18, 28
    .byte 2, 5, 0, 0
    .short (0), 0, 0, 0
    /* [31] reopen */
    .short 1460, 0, 0, 176, 5, 30
    .byte 0, 5, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [32] robot-docs */
    .short 1467, 1478, 0, 181, 0, 30
    .byte 0, 5, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [33] scheduler */
    .short 1523, 1533, 0, 181, 6, 30
    .byte 0, 5, 0, 0
    .short (0), 0, 0, 0
    /* [34] schema */
    .short 1197, 0, 0, 187, 2, 30
    .byte 0, 5, 0, 1
    .short (0), 1542, 0, 0
    /* [35] search */
    .short 1713, 0, 0, 189, 28, 30
    .byte 0, 5, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [36] show */
    .short 1728, 0, 0, 217, 4, 30
    .byte 1, 5, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [37] stale */
    .short 1738, 0, 0, 221, 2, 31
    .byte 0, 5, 0, 0
    .short (0), 0, 0, 0
    /* [38] stats */
    .short 229, 0, 0, 223, 10, 31
    .byte 0, 5, 0, 0
    .short (0), 0, 0, 0
    /* [39] status */
    .short 628, 0, 0, 233, 10, 31
    .byte 0, 5, 0, 0
    .short (0), 0, 0, 0
    /* [40] sync */
    .short 2080, 0, 0, 243, 26, 31
    .byte 4, 5, 7, 0
    .short (0), 0, 0, 0
    /* [41] undefer */
    .short 2085, 0, 0, 269, 5, 35
    .byte 0, 12, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [42] update */
    .short 142, 0, 0, 274, 35, 35
    .byte 5, 12, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [43] vcs-status */
    .short 2277, 0, 0, 309, 5, 40
    .byte 2, 12, 0, 0
    .short (0), 0, 0, 0
    /* [44] upgrade */
    .short 2288, 0, 0, 314, 4, 42
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [45] version */
    .short 113, 0, 0, 318, 2, 42
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [46] where */
    .short 2302, 0, 0, 320, 0, 42
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [47] audit record */
    .short 2370, 0, 2, 320, 9, 42
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [48] audit coordination */
    .short 519, 0, 2, 329, 2, 42
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [49] audit label */
    .short 216, 0, 2, 331, 2, 42
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [50] audit log */
    .short 2377, 0, 2, 333, 0, 42
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [51] audit summary */
    .short 2381, 0, 2, 333, 1, 42
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [52] capacity exempt */
    .short 2412, 0, 5, 334, 6, 42
    .byte 1, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [53] capacity renew */
    .short 2419, 0, 5, 340, 6, 43
    .byte 1, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [54] capacity revoke */
    .short 2425, 0, 5, 346, 5, 44
    .byte 1, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [55] capacity exemptions */
    .short 2432, 0, 5, 351, 2, 45
    .byte 0, 12, 0, 1
    .short (0), 0, 0, 0
    /* [56] comments add */
    .short 131, 0, 8, 353, 3, 45
    .byte 0, 12, 0, 2
    .short (CF_POS0_REQ | CF_POS1_MULTI), 0, 0, 0
    /* [57] comments list */
    .short 1392, 0, 8, 356, 1, 45
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [58] config list */
    .short 1392, 0, 10, 357, 2, 45
    .byte 1, 12, 0, 0
    .short (0), 0, 0, 0
    /* [59] config get */
    .short 2479, 0, 10, 359, 0, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [60] config schema */
    .short 1197, 0, 10, 359, 1, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [61] config set */
    .short 2483, 0, 10, 360, 0, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_MULTI | CF_POS0_MAX2), 0, 0, 0
    /* [62] config delete */
    .short 942, 2487, 10, 360, 0, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [63] config edit */
    .short 2493, 0, 10, 360, 0, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [64] config path */
    .short 2498, 0, 10, 360, 0, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [65] coordination status */
    .short 628, 0, 11, 360, 7, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [66] dep add */
    .short 131, 0, 16, 367, 2, 46
    .byte 0, 12, 0, 2
    .short (CF_POS0_REQ | CF_POS1_REQ), 0, 0, 0
    /* [67] dep import */
    .short 2562, 0, 16, 369, 1, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ | CF_POS0_PATH), 0, 0, 0
    /* [68] dep remove */
    .short 135, 2569, 16, 370, 1, 46
    .byte 0, 12, 0, 2
    .short (CF_POS0_REQ | CF_POS1_REQ), 0, 0, 0
    /* [69] dep list */
    .short 1392, 0, 16, 371, 4, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [70] dep tree */
    .short 1380, 0, 16, 375, 3, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [71] dep cycles */
    .short 2619, 0, 16, 378, 2, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [72] doctor capabilities */
    .short 261, 0, 17, 380, 2, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [73] doctor robot-docs */
    .short 1467, 1478, 17, 382, 1, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [74] doctor health */
    .short 2626, 0, 17, 383, 0, 46
    .byte 0, 12, 0, 0
    .short (CF_LOCAL_JSON), 0, 0, 0
    /* [75] doctor ls */
    .short 2633, 0, 17, 383, 0, 46
    .byte 0, 12, 0, 0
    .short (CF_LOCAL_JSON), 0, 0, 0
    /* [76] doctor undo */
    .short 2636, 0, 17, 383, 1, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ | CF_LOCAL_JSON), 0, 0, 0
    /* [77] doctor migrate-schema */
    .short 2641, 0, 17, 384, 0, 46
    .byte 0, 12, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [78] doctor explain */
    .short 2656, 0, 17, 384, 1, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_UNLESS_LIST | CF_LOCAL_JSON), 0, 0, 0
    /* [79] epic status */
    .short 628, 0, 18, 385, 1, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [80] epic close-eligible */
    .short 2678, 0, 18, 386, 2, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [81] gate report */
    .short 2711, 0, 19, 388, 6, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [82] gate list */
    .short 1392, 0, 19, 394, 1, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [83] history list */
    .short 1392, 0, 21, 395, 0, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [84] history diff */
    .short 2718, 0, 21, 395, 0, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [85] history restore */
    .short 2723, 0, 21, 395, 1, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [86] history prune */
    .short 2752, 0, 21, 396, 3, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [87] label add */
    .short 131, 0, 24, 399, 1, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [88] label remove */
    .short 135, 0, 24, 400, 1, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [89] label list */
    .short 1392, 0, 24, 401, 0, 46
    .byte 0, 12, 0, 1
    .short (0), 0, 0, 0
    /* [90] label list-all */
    .short 2758, 0, 24, 401, 0, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [91] label rename */
    .short 2767, 0, 24, 401, 0, 46
    .byte 0, 12, 0, 2
    .short (CF_POS0_REQ | CF_POS1_REQ), 0, 0, 0
    /* [92] query save */
    .short 2774, 0, 29, 401, 29, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [93] query run */
    .short 2779, 0, 29, 430, 28, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [94] query list */
    .short 1392, 0, 29, 458, 0, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [95] query delete */
    .short 942, 0, 29, 458, 0, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [96] robot-docs guide */
    .short 2783, 0, 32, 458, 2, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [97] doctor migrate-schema recover */
    .short 2789, 0, 77, 460, 0, 46
    .byte 0, 12, 0, 0
    .short (CF_LOCAL_JSON), 0, 0, 0
    /* [98] doctor migrate-schema plan */
    .short 2797, 0, 77, 460, 0, 46
    .byte 0, 12, 0, 0
    .short (CF_LOCAL_JSON), 0, 0, 0
    /* [99] doctor migrate-schema apply */
    .short 1892, 0, 77, 460, 1, 46
    .byte 0, 12, 0, 0
    .short (CF_LOCAL_JSON), 0, 0, 0
    /* [100] doctor migrate-schema undo */
    .short 2636, 0, 77, 461, 1, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ | CF_LOCAL_JSON), 0, 0, 0
    /* [101] doctor migrate-schema heal */
    .short 2829, 0, 77, 462, 2, 46
    .byte 0, 12, 0, 0
    .short (CF_LOCAL_JSON), 0, 0, 0
.endm

.macro LINE_GLOBAL_OPTS
    .short 1, 0, 0, 1
    .byte 0, TAKES_PATH, (0), 0
    .long 0
    .short 4, 0, 0, 2
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 10, 0, 0, 3
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 15, 0, 0, 4
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 25, 0, 0, 5
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 39, 0, 0, 6
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 54, 0, 0, 7
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 66, 0, 0, 8
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 79, 0, 0, 9
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 85, 0, 0, 10
    .byte 118, TAKES_COUNT, (OF_MANY), 0
    .long 0
    .short 93, 0, 0, 11
    .byte 113, TAKES_FLAG, (0), 0
    .long 0
    .short 99, 0, 0, 12
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 108, 0, 0, 13
    .byte 104, TAKES_HELP, (0), 0
    .long 0
.endm

.macro LINE_OWN_OPTS
    .short 113, 0, 0, 14
    .byte 86, TAKES_HELP, (0), 0
    .long 0
    .short 121, 0, 0, 15
    .byte 0, TAKES_MOMENT, (OF_PORT_ONLY), 0
    .long 0
    .short 125, 0, 0, 16
    .byte 0, TAKES_TEXT, (OF_PORT_ONLY), 0
    .long 0
    .short 131, 0, 0, 20
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 135, 0, 0, 154
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 142, 0, 0, 200
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 149, 0, 0, 48
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 155, 0, 0, 68
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 163, 0, 0, 86
    .byte 102, TAKES_FLAG, (0), 0
    .long 0
    .short 182, 0, 0, 112
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 188, 0, 0, 63
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 197, 0, 0, 206
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 202, 0, 0, 195
    .byte 116, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 207, 0, 0, 141
    .byte 112, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 216, 0, 0, 109
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 222, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 229, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 249, 257, 0, 51
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 222, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 229, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 283, 0, 0, 173
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 289, 0, 0, 175
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 299, 0, 0, 174
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 322, 0, 0, 149
    .byte 114, TAKES_HYPHEN, (0), 0
    .long 0
    .short 329, 0, 0, 193
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 163, 0, 0, 86
    .byte 102, TAKES_FLAG, (0), 0
    .long 0
    .short 348, 0, 0, 186
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 361, 0, 0, 169
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 369, 0, 0, 24
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 380, 0, 0, 95
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 388, 0, 0, 122
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 394, 0, 0, 44
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 408, 0, 0, 45
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 197, 0, 0, 206
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 445, 0, 0, 132
    .byte 111, TAKES_PATH, (0), 0
    .long 0
    .short 538, 0, 541, 38
    .byte 0, TAKES_ONEOF, (0), 0
    .long 0
    .short 577, 0, 0, 42
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 587, 0, 0, 41
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 599, 0, 0, 43
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 607, 0, 0, 39
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 619, 0, 0, 40
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 628, 0, 0, 184
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 202, 0, 0, 195
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 207, 0, 0, 141
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 635, 0, 0, 31
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 644, 0, 0, 196
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 655, 0, 0, 100
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 670, 0, 0, 104
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 688, 0, 0, 190
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 703, 0, 0, 76
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 723, 0, 0, 189
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 202, 0, 0, 195
    .byte 116, TAKES_TEXT, (0), 0
    .long 0
    .short 729, 0, 0, 178
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 207, 0, 0, 141
    .byte 112, TAKES_TEXT, (0), 0
    .long 0
    .short 734, 746, 0, 60
    .byte 100, TAKES_HYPHEN, (0), 0
    .long 0
    .short 751, 0, 0, 61
    .byte 0, TAKES_PATH, (0), 0
    .long 0
    .short 635, 0, 0, 31
    .byte 97, TAKES_TEXT, (0), 0
    .long 0
    .short 768, 0, 0, 134
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 774, 0, 0, 111
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 781, 0, 0, 136
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 788, 0, 0, 58
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 793, 0, 0, 75
    .byte 101, TAKES_SIGNED, (0), 0
    .long 0
    .short 802, 0, 0, 69
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 806, 0, 0, 55
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 812, 0, 0, 81
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 825, 0, 0, 71
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 628, 0, 0, 184
    .byte 115, TAKES_TEXT, (0), 0
    .long 0
    .short 835, 855, 0, 17
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 866, 0, 0, 139
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 880, 0, 0, 23
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 155, 0, 0, 68
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 894, 0, 0, 172
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 901, 0, 0, 83
    .byte 102, TAKES_PATH, (0), 0
    .long 0
    .short 369, 0, 0, 24
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 380, 0, 0, 95
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 388, 0, 0, 122
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 913, 0, 0, 199
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 329, 0, 0, 193
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 369, 0, 0, 24
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 380, 0, 0, 95
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 388, 0, 0, 122
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 322, 0, 0, 149
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 919, 0, 0, 90
    .byte 0, TAKES_PATH, (0), 0
    .long 0
    .short 929, 0, 0, 47
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 163, 0, 0, 86
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 937, 0, 0, 94
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 155, 0, 0, 68
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 953, 960, 0, 157
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 964, 0, 0, 158
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 979, 0, 0, 28
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 155, 0, 0, 68
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1001, 0, 0, 164
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1014, 0, 0, 148
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1020, 0, 0, 92
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1038, 0, 0, 130
    .byte 0, TAKES_TEXT, (OF_MANY | OF_MULTI_VALS), 0
    .long 0
    .short 1043, 0, 0, 176
    .byte 0, TAKES_TEXT, (OF_MANY | OF_MULTI_VALS), 0
    .long 0
    .short 1048, 0, 0, 198
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1064, 0, 0, 167
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1073, 0, 0, 168
    .byte 0, TAKES_PATH, (0), 0
    .long 0
    .short 1086, 0, 0, 107
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1091, 0, 0, 36
    .byte 0, TAKES_PATH, (0), 0
    .long 0
    .short 1098, 0, 0, 101
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1109, 0, 0, 103
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1123, 0, 0, 37
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1154, 0, 0, 26
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1158, 0, 0, 57
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1171, 0, 0, 53
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1179, 0, 0, 67
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1197, 0, 0, 166
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1204, 0, 0, 145
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1216, 0, 0, 202
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1226, 0, 0, 187
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1238, 0, 0, 138
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 163, 0, 0, 86
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1245, 0, 0, 33
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 202, 0, 0, 195
    .byte 116, TAKES_TEXT, (0), 0
    .long 0
    .short 628, 0, 0, 184
    .byte 115, TAKES_TEXT, (0), 0
    .long 0
    .short 628, 0, 0, 184
    .byte 115, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 202, 0, 0, 195
    .byte 116, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 635, 0, 0, 31
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 644, 0, 0, 196
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1263, 0, 0, 97
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 216, 0, 0, 109
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1266, 0, 0, 110
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 703, 0, 0, 76
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 207, 0, 0, 141
    .byte 112, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1276, 0, 0, 143
    .byte 0, TAKES_BYTE, (0), 0
    .long 0
    .short 1289, 0, 0, 142
    .byte 0, TAKES_BYTE, (0), 0
    .long 0
    .short 688, 0, 0, 190
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1302, 0, 0, 59
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1316, 0, 0, 127
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1154, 0, 0, 26
    .byte 97, TAKES_FLAG, (0), 0
    .long 0
    .short 182, 0, 0, 112
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1331, 0, 0, 128
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1338, 0, 0, 179
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1343, 0, 0, 162
    .byte 114, TAKES_FLAG, (0), 0
    .long 0
    .short 1351, 0, 0, 56
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1360, 0, 0, 133
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1368, 0, 0, 114
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1373, 0, 0, 140
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1380, 0, 0, 194
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 197, 0, 0, 206
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 222, 0, 0, 89
    .byte 0, TAKES_FORMAT, (0), 0
    .long 0
    .short 229, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1385, 0, 0, 82
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1397, 0, 0, 64
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 960, 0, 0, 84
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 207, 0, 0, 141
    .byte 112, TAKES_TEXT, (0), 0
    .long 0
    .short 202, 0, 0, 195
    .byte 116, TAKES_TEXT, (0), 0
    .long 0
    .short 774, 0, 0, 111
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 734, 746, 0, 60
    .byte 100, TAKES_HYPHEN, (0), 0
    .long 0
    .short 781, 0, 0, 136
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 793, 0, 0, 75
    .byte 101, TAKES_SIGNED, (0), 0
    .long 0
    .short 182, 0, 0, 112
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 635, 0, 0, 31
    .byte 0, TAKES_MAYBE, (0), 0
    .long 0
    .short 644, 0, 0, 196
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 216, 0, 0, 109
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1266, 0, 0, 110
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 703, 0, 0, 76
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 202, 0, 0, 195
    .byte 116, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 207, 0, 0, 141
    .byte 112, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1338, 0, 0, 179
    .byte 0, TAKES_SORT, (0), 0
    .long 0
    .short 1421, 0, 0, 102
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 781, 0, 0, 136
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1438, 0, 0, 153
    .byte 114, TAKES_FLAG, (0), 0
    .long 0
    .short 1144, 0, 0, 72
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 197, 0, 0, 206
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 222, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 229, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1448, 0, 0, 35
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 322, 0, 0, 149
    .byte 114, TAKES_HYPHEN, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 369, 0, 0, 24
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 380, 0, 0, 95
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 388, 0, 0, 122
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 182, 0, 0, 112
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1489, 0, 0, 46
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1505, 0, 0, 182
    .byte 0, TAKES_LONG, (0), 0
    .long 0
    .short 222, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 229, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 222, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 229, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 628, 0, 0, 184
    .byte 115, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 202, 0, 0, 195
    .byte 116, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 635, 0, 0, 31
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 644, 0, 0, 196
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1263, 0, 0, 97
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 216, 0, 0, 109
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1266, 0, 0, 110
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 703, 0, 0, 76
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 207, 0, 0, 141
    .byte 112, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1276, 0, 0, 143
    .byte 0, TAKES_BYTE, (0), 0
    .long 0
    .short 1289, 0, 0, 142
    .byte 0, TAKES_BYTE, (0), 0
    .long 0
    .short 688, 0, 0, 190
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1302, 0, 0, 59
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1316, 0, 0, 127
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1154, 0, 0, 26
    .byte 97, TAKES_FLAG, (0), 0
    .long 0
    .short 182, 0, 0, 112
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1331, 0, 0, 128
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1338, 0, 0, 179
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1343, 0, 0, 162
    .byte 114, TAKES_FLAG, (0), 0
    .long 0
    .short 1351, 0, 0, 56
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1360, 0, 0, 133
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1368, 0, 0, 114
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1373, 0, 0, 140
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1380, 0, 0, 194
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 197, 0, 0, 206
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 222, 0, 0, 89
    .byte 0, TAKES_FORMAT, (0), 0
    .long 0
    .short 229, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1385, 0, 0, 82
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 222, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 197, 0, 0, 206
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1720, 0, 0, 124
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 229, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1733, 0, 0, 54
    .byte 0, TAKES_LONG, (0), 0
    .long 0
    .short 628, 0, 0, 184
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 599, 0, 0, 43
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 587, 0, 0, 41
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 607, 0, 0, 39
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 619, 0, 0, 40
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1744, 0, 0, 18
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1753, 0, 0, 123
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1765, 0, 0, 19
    .byte 0, TAKES_MEDIUM, (0), 0
    .long 0
    .short 222, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 229, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 599, 0, 0, 43
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 587, 0, 0, 41
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 607, 0, 0, 39
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 619, 0, 0, 40
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1744, 0, 0, 18
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1753, 0, 0, 123
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1765, 0, 0, 19
    .byte 0, TAKES_MEDIUM, (0), 0
    .long 0
    .short 222, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 229, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1780, 0, 0, 85
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1791, 0, 0, 99
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1803, 0, 0, 177
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1824, 0, 0, 118
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1830, 0, 0, 151
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 155, 0, 0, 68
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 628, 0, 0, 184
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1840, 0, 0, 203
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1848, 0, 0, 152
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1867, 0, 0, 121
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1892, 0, 0, 30
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1898, 0, 0, 78
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1917, 0, 0, 160
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1935, 0, 0, 204
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1955, 0, 0, 205
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1975, 0, 0, 80
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 163, 0, 0, 86
    .byte 102, TAKES_FLAG, (0), 0
    .long 0
    .short 1994, 0, 0, 87
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2003, 0, 0, 88
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2015, 0, 0, 27
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2036, 0, 0, 115
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2045, 0, 0, 74
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1405, 0, 0, 131
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2058, 0, 0, 156
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2072, 0, 0, 150
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 329, 0, 0, 193
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 369, 0, 0, 24
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 380, 0, 0, 95
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 388, 0, 0, 122
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 723, 0, 0, 189
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 734, 746, 0, 60
    .byte 100, TAKES_HYPHEN, (0), 0
    .long 0
    .short 751, 0, 0, 61
    .byte 0, TAKES_PATH, (0), 0
    .long 0
    .short 2093, 0, 0, 62
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 835, 855, 0, 17
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 866, 0, 0, 139
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 2100, 0, 0, 49
    .byte 0, TAKES_HYPHEN, (OF_MANY), 0
    .long 0
    .short 2117, 0, 0, 197
    .byte 0, TAKES_HYPHEN, (OF_MANY), 0
    .long 0
    .short 2136, 0, 0, 21
    .byte 0, TAKES_HYPHEN, (OF_MANY), 0
    .long 0
    .short 2151, 0, 0, 126
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 2157, 0, 0, 29
    .byte 0, TAKES_HYPHEN, (OF_MANY), 0
    .long 0
    .short 329, 0, 0, 193
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 628, 0, 0, 184
    .byte 115, TAKES_TEXT, (0), 0
    .long 0
    .short 207, 0, 0, 141
    .byte 112, TAKES_TEXT, (0), 0
    .long 0
    .short 202, 0, 0, 195
    .byte 116, TAKES_TEXT, (0), 0
    .long 0
    .short 635, 0, 0, 31
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 768, 0, 0, 134
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2170, 0, 0, 50
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2176, 0, 0, 98
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 163, 0, 0, 86
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 802, 0, 0, 69
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 806, 0, 0, 55
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 793, 0, 0, 75
    .byte 0, TAKES_SIGNED, (0), 0
    .long 0
    .short 2189, 0, 0, 22
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 2199, 0, 0, 155
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 2212, 774, 0, 170
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 781, 0, 0, 136
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 812, 0, 0, 81
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2223, 0, 0, 180
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2235, 0, 0, 181
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 880, 0, 0, 23
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 361, 0, 0, 169
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 369, 0, 0, 24
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 380, 0, 0, 95
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 388, 0, 0, 122
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2252, 0, 0, 165
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 125, 0, 0, 106
    .byte 0, TAKES_PATH, (0), 0
    .long 0
    .short 2015, 0, 0, 27
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2266, 0, 0, 188
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 149, 0, 0, 48
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 163, 0, 0, 86
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 113, 0, 0, 14
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 155, 0, 0, 68
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 149, 0, 0, 48
    .byte 99, TAKES_FLAG, (0), 0
    .long 0
    .short 2296, 0, 0, 171
    .byte 115, TAKES_FLAG, (0), 0
    .long 0
    .short 2308, 0, 0, 108
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2313, 0, 0, 105
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 388, 0, 0, 122
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2322, 0, 0, 146
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2329, 0, 0, 161
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2338, 0, 0, 192
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2348, 0, 0, 77
    .byte 0, TAKES_SIGNED, (0), 0
    .long 0
    .short 2358, 0, 0, 73
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2364, 0, 0, 185
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2364, 0, 0, 185
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 249, 0, 0, 51
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 216, 0, 0, 109
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 322, 0, 0, 149
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1733, 0, 0, 54
    .byte 0, TAKES_MEDIUM, (0), 0
    .long 0
    .short 628, 0, 0, 184
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2389, 0, 0, 93
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2395, 0, 0, 147
    .byte 0, TAKES_TEXT, (OF_REQUIRED), 0
    .long 0
    .short 322, 0, 0, 149
    .byte 0, TAKES_TEXT, (OF_REQUIRED), 0
    .long 0
    .short 2404, 0, 0, 79
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 628, 0, 0, 184
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2389, 0, 0, 93
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2395, 0, 0, 147
    .byte 0, TAKES_TEXT, (OF_REQUIRED), 0
    .long 0
    .short 2404, 0, 0, 79
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 322, 0, 0, 149
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 628, 0, 0, 184
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2389, 0, 0, 93
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2395, 0, 0, 147
    .byte 0, TAKES_TEXT, (OF_REQUIRED), 0
    .long 0
    .short 322, 0, 0, 149
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1189, 0, 0, 96
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 901, 0, 0, 83
    .byte 102, TAKES_PATH, (0), 0
    .long 0
    .short 2443, 0, 0, 32
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2450, 2458, 0, 119
    .byte 109, TAKES_HYPHEN, (0), 0
    .long 0
    .short 197, 0, 0, 206
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2466, 0, 0, 144
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2474, 0, 0, 201
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 222, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 2503, 0, 2514, 135
    .byte 0, TAKES_ONEOF, (0), 0
    .long 0
    .short 428, 0, 0, 52
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 2540, 0, 0, 159
    .byte 0, TAKES_PATH, (0), 0
    .long 0
    .short 169, 0, 0, 25
    .byte 0, TAKES_PATH, (0), 0
    .long 0
    .short 222, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 229, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 202, 0, 0, 195
    .byte 116, TAKES_TEXT, (0), 0
    .long 0
    .short 2553, 0, 0, 120
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 202, 0, 0, 195
    .byte 116, TAKES_TEXT, (0), 0
    .long 0
    .short 2572, 0, 2582, 65
    .byte 0, TAKES_ONEOF, (0), 0
    .long 0
    .short 202, 0, 0, 195
    .byte 116, TAKES_TEXT, (0), 0
    .long 0
    .short 222, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 229, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2572, 0, 2582, 65
    .byte 100, TAKES_ONEOF, (0), 0
    .long 0
    .short 2595, 0, 0, 117
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 222, 0, 0, 89
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2605, 0, 0, 34
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 655, 0, 0, 100
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 222, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 249, 0, 0, 51
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 222, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 155, 0, 0, 68
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1392, 0, 0, 113
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2664, 0, 0, 70
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 155, 0, 0, 68
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 329, 0, 0, 193
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 1149, 0, 0, 91
    .byte 0, TAKES_TEXT, (OF_REQUIRED), 0
    .long 0
    .short 2395, 0, 0, 147
    .byte 0, TAKES_TEXT, (OF_REQUIRED), 0
    .long 0
    .short 628, 0, 2693, 184
    .byte 0, TAKES_ONEOF, (OF_REQUIRED), 0
    .long 0
    .short 2703, 0, 0, 191
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2706, 0, 0, 125
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 235, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 163, 0, 0, 86
    .byte 102, TAKES_FLAG, (0), 0
    .long 0
    .short 1086, 0, 0, 107
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 2731, 0, 0, 129
    .byte 0, TAKES_MEDIUM, (0), 0
    .long 0
    .short 2742, 0, 0, 116
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 216, 0, 0, 109
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 216, 0, 0, 109
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 734, 0, 0, 60
    .byte 100, TAKES_TEXT, (0), 0
    .long 0
    .short 628, 0, 0, 184
    .byte 115, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 202, 0, 0, 195
    .byte 116, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 635, 0, 0, 31
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 644, 0, 0, 196
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1263, 0, 0, 97
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 216, 0, 0, 109
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1266, 0, 0, 110
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 703, 0, 0, 76
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 207, 0, 0, 141
    .byte 112, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1276, 0, 0, 143
    .byte 0, TAKES_BYTE, (0), 0
    .long 0
    .short 1289, 0, 0, 142
    .byte 0, TAKES_BYTE, (0), 0
    .long 0
    .short 688, 0, 0, 190
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1302, 0, 0, 59
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1316, 0, 0, 127
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1154, 0, 0, 26
    .byte 97, TAKES_FLAG, (0), 0
    .long 0
    .short 182, 0, 0, 112
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1331, 0, 0, 128
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1338, 0, 0, 179
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1343, 0, 0, 162
    .byte 114, TAKES_FLAG, (0), 0
    .long 0
    .short 1351, 0, 0, 56
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1360, 0, 0, 133
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1368, 0, 0, 114
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1373, 0, 0, 140
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1380, 0, 0, 194
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 197, 0, 0, 206
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 222, 0, 0, 89
    .byte 0, TAKES_FORMAT, (0), 0
    .long 0
    .short 229, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1385, 0, 0, 82
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 628, 0, 0, 184
    .byte 115, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 202, 0, 0, 195
    .byte 116, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 635, 0, 0, 31
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 644, 0, 0, 196
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1263, 0, 0, 97
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 216, 0, 0, 109
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1266, 0, 0, 110
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 703, 0, 0, 76
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 207, 0, 0, 141
    .byte 112, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1276, 0, 0, 143
    .byte 0, TAKES_BYTE, (0), 0
    .long 0
    .short 1289, 0, 0, 142
    .byte 0, TAKES_BYTE, (0), 0
    .long 0
    .short 688, 0, 0, 190
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1302, 0, 0, 59
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1316, 0, 0, 127
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1154, 0, 0, 26
    .byte 97, TAKES_FLAG, (0), 0
    .long 0
    .short 182, 0, 0, 112
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1331, 0, 0, 128
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1338, 0, 0, 179
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1343, 0, 0, 162
    .byte 114, TAKES_FLAG, (0), 0
    .long 0
    .short 1351, 0, 0, 56
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1360, 0, 0, 133
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1368, 0, 0, 114
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1373, 0, 0, 140
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1380, 0, 0, 194
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 197, 0, 0, 206
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 222, 0, 0, 89
    .byte 0, TAKES_FORMAT, (0), 0
    .long 0
    .short 229, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1385, 0, 0, 82
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 222, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 229, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2802, 0, 0, 137
    .byte 0, TAKES_TEXT, (OF_REQUIRED), 0
    .long 0
    .short 155, 0, 0, 68
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 155, 0, 0, 68
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2813, 0, 0, 66
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
.endm

.macro LINE_CONFLICTS
    .short 20, 154
    .short 20, 200
    .short 20, 48
    .short 154, 200
    .short 154, 48
    .short 200, 48
    .short 175, 173
    .short 174, 173
    .short 174, 175
    .short 189, 65280
    .short 61, 60
    .short 86, 47
    .short 158, 157
    .short 92, 167
    .short 92, 36
    .short 92, 158
    .short 92, 164
    .short 167, 157
    .short 167, 158
    .short 167, 164
    .short 167, 148
    .short 36, 157
    .short 36, 158
    .short 36, 164
    .short 36, 148
    .short 36, 167
    .short 57, 26
    .short 202, 187
    .short 31, 196
    .short 72, 136
    .short 124, 206
    .short 68, 30
    .short 87, 86
    .short 87, 88
    .short 88, 86
    .short 61, 60
    .short 49, 17
    .short 197, 17
    .short 21, 17
    .short 29, 126
    .short 165, 106
    .short 165, 27
    .short 184, 93
    .short 184, 93
    .short 184, 93
    .short 144, 201
.endm

.macro LINE_REQUIRES
    .short 168, 167
    .short 107, 167
    .short 101, 36
    .short 103, 36
    .short 37, 36
    .short 177, 99
    .short 78, 30
    .short 160, 152
    .short 204, 203
    .short 205, 203
    .short 87, 118
    .short 88, 118
.endm

#endif /* LINE_DEFINE_TABLES */
#endif /* BR_LINE_H */
