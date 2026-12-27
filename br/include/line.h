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
#define LINE_OWN_COUNT       463
#define LINE_CONF_COUNT      46
#define LINE_REQ_COUNT       12

/* ---- Usage / error table offsets (fta-fyk.1.1) ---- */
#define UCF_POS_IN_GROUP     1
#define UCF_SUBCMD_REQ       2
#define UCF_HAS_HELP_SUB     4
#define UOF_IN_GROUP         1

#define UCR_USAGE_OFF        0   /* u16 line_ustrpool offset */
#define UCR_BIN_OFF          2   /* u16 line_ustrpool offset */
#define UCR_POS0_RAW         4   /* u16 line_ustrpool offset */
#define UCR_POS1_RAW         6   /* u16 line_ustrpool offset */
#define UCR_POS0_PV_START    8   /* u16 index in line_upvs */
#define UCR_POS0_PV_COUNT    10  /* u8 */
#define UCR_FLAGS            11  /* u8 UCF_* */
#define UCR_SUB_START        12  /* u16 index in line_usubs */
#define UCR_SUB_COUNT        14  /* u16 */
#define UCR_UOPT_START       16  /* u16 index in line_uopts */
#define UCR_UOPT_COUNT       18  /* u16 */
#define UCR_SREQ_START       20  /* u16 index in line_usreqs */
#define UCR_SREQ_COUNT       22  /* u8 */
#define UCR_HELP_GRP         23  /* u8 0..14 or 255 */
#define UCR_HELP_ERR_OFF     24  /* u32 line_errhelp_pool offset */
#define UCR_HELP_ERR_LEN     28  /* u32 length */
#define UCR_SIZE             32

#define UOR_LONG_OFF         0   /* u16 line_ustrpool offset (without --) */
#define UOR_STYL_OFF         2   /* u16 line_ustrpool offset */
#define UOR_SLOT             4   /* u16 OPT_* slot */
#define UOR_PV_START         6   /* u16 index in line_upvs */
#define UOR_PV_COUNT         8   /* u8 */
#define UOR_AL_COUNT         9   /* u8 */
#define UOR_AL_START         10  /* u16 index in line_ualiases */
#define UOR_FLAGS            12  /* u8 UOF_* */
#define UOR_SIZE             16

#define USR_NAME_OFF         0   /* u16 line_ustrpool offset */
#define USR_CHILD_CMD        2   /* u16 0..101 canonical, 0xFFFF help, 0xFFFE alias */
#define USR_SIZE             4
#define USR_CHILD_HELP       0xFFFF
#define USR_CHILD_ALIAS      0xFFFE

#ifdef LINE_DEFINE_TABLES

.macro LINE_STRPOOL
    .byte 0, 100, 98, 0, 97, 99, 116, 111, 114, 0, 106, 115, 111, 110, 0, 110
    .byte 111, 45, 100, 97, 101, 109, 111, 110, 0, 110, 111, 45, 97, 117, 116, 111
    .byte 45, 102, 108, 117, 115, 104, 0, 110, 111, 45, 97, 117, 116, 111, 45, 105
    .byte 109, 112, 111, 114, 116, 0, 97, 108, 108, 111, 119, 45, 115, 116, 97, 108
    .byte 101, 0, 108, 111, 99, 107, 45, 116, 105, 109, 101, 111, 117, 116, 0, 110
    .byte 111, 45, 100, 98, 0, 118, 101, 114, 98, 111, 115, 101, 0, 113, 117, 105
    .byte 101, 116, 0, 110, 111, 45, 99, 111, 108, 111, 114, 0, 104, 101, 108, 112
    .byte 0, 118, 101, 114, 115, 105, 111, 110, 0, 110, 111, 119, 0, 97, 100, 100
    .byte 0, 114, 101, 109, 111, 118, 101, 0, 117, 112, 100, 97, 116, 101, 0, 99
    .byte 104, 101, 99, 107, 0, 100, 114, 121, 45, 114, 117, 110, 0, 102, 111, 114
    .byte 99, 101, 0, 97, 103, 101, 110, 116, 115, 0, 97, 117, 100, 105, 116, 0
    .byte 108, 105, 109, 105, 116, 0, 100, 101, 116, 97, 105, 108, 101, 100, 0, 119
    .byte 114, 97, 112, 0, 116, 121, 112, 101, 0, 112, 114, 105, 111, 114, 105, 116
    .byte 121, 0, 108, 97, 98, 101, 108, 0, 102, 111, 114, 109, 97, 116, 0, 115
    .byte 116, 97, 116, 115, 0, 114, 111, 98, 111, 116, 0, 98, 108, 111, 99, 107
    .byte 101, 100, 0, 99, 111, 109, 109, 97, 110, 100, 0, 102, 111, 114, 0, 99
    .byte 97, 112, 97, 98, 105, 108, 105, 116, 105, 101, 115, 0, 99, 97, 112, 97
    .byte 99, 105, 116, 121, 0, 115, 105, 110, 99, 101, 0, 115, 105, 110, 99, 101
    .byte 45, 116, 97, 103, 0, 115, 105, 110, 99, 101, 45, 99, 111, 109, 109, 105
    .byte 116, 0, 99, 104, 97, 110, 103, 101, 108, 111, 103, 0, 114, 101, 97, 115
    .byte 111, 110, 0, 116, 114, 97, 110, 115, 105, 116, 105, 111, 110, 45, 99, 111
    .byte 109, 109, 101, 110, 116, 0, 115, 117, 103, 103, 101, 115, 116, 45, 110, 101
    .byte 120, 116, 0, 115, 101, 115, 115, 105, 111, 110, 0, 97, 103, 101, 110, 116
    .byte 45, 110, 97, 109, 101, 0, 104, 97, 114, 110, 101, 115, 115, 0, 109, 111
    .byte 100, 101, 108, 0, 98, 121, 112, 97, 115, 115, 45, 112, 111, 108, 105, 99
    .byte 121, 0, 98, 121, 112, 97, 115, 115, 45, 114, 101, 97, 115, 111, 110, 0
    .byte 99, 108, 111, 115, 101, 0, 99, 111, 109, 109, 101, 110, 116, 115, 0, 99
    .byte 111, 109, 109, 101, 110, 116, 0, 111, 117, 116, 112, 117, 116, 0, 99, 111
    .byte 109, 112, 108, 101, 116, 105, 111, 110, 115, 0, 99, 111, 109, 112, 108, 101
    .byte 116, 105, 111, 110, 0, 98, 97, 115, 104, 124, 122, 115, 104, 124, 102, 105
    .byte 115, 104, 124, 112, 111, 119, 101, 114, 115, 104, 101, 108, 108, 124, 112, 119
    .byte 115, 104, 124, 101, 108, 118, 105, 115, 104, 0, 99, 111, 110, 102, 105, 103
    .byte 0, 99, 111, 111, 114, 100, 105, 110, 97, 116, 105, 111, 110, 0, 99, 111
    .byte 111, 114, 100, 0, 98, 121, 0, 115, 116, 97, 116, 117, 115, 124, 112, 114
    .byte 105, 111, 114, 105, 116, 121, 124, 116, 121, 112, 101, 124, 97, 115, 115, 105
    .byte 103, 110, 101, 101, 124, 108, 97, 98, 101, 108, 0, 98, 121, 45, 115, 116
    .byte 97, 116, 117, 115, 0, 98, 121, 45, 112, 114, 105, 111, 114, 105, 116, 121
    .byte 0, 98, 121, 45, 116, 121, 112, 101, 0, 98, 121, 45, 97, 115, 115, 105
    .byte 103, 110, 101, 101, 0, 98, 121, 45, 108, 97, 98, 101, 108, 0, 115, 116
    .byte 97, 116, 117, 115, 0, 97, 115, 115, 105, 103, 110, 101, 101, 0, 117, 110
    .byte 97, 115, 115, 105, 103, 110, 101, 100, 0, 105, 110, 99, 108, 117, 100, 101
    .byte 45, 99, 108, 111, 115, 101, 100, 0, 105, 110, 99, 108, 117, 100, 101, 45
    .byte 116, 101, 109, 112, 108, 97, 116, 101, 115, 0, 116, 105, 116, 108, 101, 45
    .byte 99, 111, 110, 116, 97, 105, 110, 115, 0, 101, 120, 99, 108, 117, 100, 101
    .byte 45, 108, 97, 98, 101, 108, 0, 99, 111, 117, 110, 116, 0, 116, 105, 116
    .byte 108, 101, 0, 115, 108, 117, 103, 0, 100, 101, 115, 99, 114, 105, 112, 116
    .byte 105, 111, 110, 0, 98, 111, 100, 121, 0, 100, 101, 115, 99, 114, 105, 112
    .byte 116, 105, 111, 110, 45, 102, 105, 108, 101, 0, 111, 119, 110, 101, 114, 0
    .byte 108, 97, 98, 101, 108, 115, 0, 112, 97, 114, 101, 110, 116, 0, 100, 101
    .byte 112, 115, 0, 101, 115, 116, 105, 109, 97, 116, 101, 0, 100, 117, 101, 0
    .byte 100, 101, 102, 101, 114, 0, 101, 120, 116, 101, 114, 110, 97, 108, 45, 114
    .byte 101, 102, 0, 101, 112, 104, 101, 109, 101, 114, 97, 108, 0, 97, 99, 99
    .byte 101, 112, 116, 97, 110, 99, 101, 45, 99, 114, 105, 116, 101, 114, 105, 97
    .byte 0, 97, 99, 99, 101, 112, 116, 97, 110, 99, 101, 0, 112, 114, 101, 114
    .byte 101, 113, 117, 105, 115, 105, 116, 101, 115, 0, 97, 103, 101, 110, 116, 45
    .byte 99, 111, 110, 116, 101, 120, 116, 0, 115, 105, 108, 101, 110, 116, 0, 102
    .byte 105, 108, 101, 0, 99, 114, 101, 97, 116, 101, 0, 117, 110, 116, 105, 108
    .byte 0, 102, 114, 111, 109, 45, 102, 105, 108, 101, 0, 99, 97, 115, 99, 97
    .byte 100, 101, 0, 104, 97, 114, 100, 0, 100, 101, 108, 101, 116, 101, 0, 100
    .byte 101, 112, 0, 114, 101, 112, 97, 105, 114, 0, 102, 105, 120, 0, 114, 101
    .byte 112, 97, 105, 114, 45, 105, 110, 100, 101, 120, 101, 115, 0, 97, 108, 108
    .byte 111, 119, 45, 114, 101, 112, 101, 97, 116, 101, 100, 45, 114, 101, 112, 97
    .byte 105, 114, 0, 114, 111, 98, 111, 116, 45, 116, 114, 105, 97, 103, 101, 0
    .byte 113, 117, 105, 99, 107, 0, 103, 105, 116, 45, 114, 117, 110, 116, 105, 109
    .byte 101, 45, 102, 105, 108, 101, 115, 0, 111, 110, 108, 121, 0, 115, 107, 105
    .byte 112, 0, 117, 110, 115, 97, 102, 101, 45, 97, 117, 116, 111, 45, 102, 105
    .byte 120, 0, 115, 101, 108, 102, 116, 101, 115, 116, 0, 115, 101, 108, 102, 116
    .byte 101, 115, 116, 45, 100, 105, 114, 0, 107, 101, 101, 112, 0, 98, 117, 110
    .byte 100, 108, 101, 0, 105, 110, 99, 108, 117, 100, 101, 45, 100, 98, 0, 105
    .byte 110, 99, 108, 117, 100, 101, 45, 106, 115, 111, 110, 108, 0, 98, 117, 110
    .byte 100, 108, 101, 45, 101, 118, 101, 110, 116, 115, 0, 100, 111, 99, 116, 111
    .byte 114, 0, 101, 112, 105, 99, 0, 103, 97, 116, 101, 0, 97, 108, 108, 0
    .byte 100, 101, 112, 101, 110, 100, 101, 110, 99, 105, 101, 115, 0, 99, 111, 109
    .byte 112, 97, 99, 116, 0, 100, 111, 116, 0, 103, 114, 97, 112, 104, 0, 104
    .byte 105, 115, 116, 111, 114, 121, 0, 115, 99, 104, 101, 109, 97, 0, 112, 114
    .byte 111, 106, 101, 99, 116, 105, 111, 110, 115, 0, 119, 104, 97, 116, 115, 45
    .byte 110, 101, 119, 0, 116, 104, 97, 110, 107, 115, 0, 105, 110, 102, 111, 0
    .byte 112, 114, 101, 102, 105, 120, 0, 98, 97, 99, 107, 101, 110, 100, 0, 105
    .byte 110, 105, 116, 0, 108, 105, 110, 116, 0, 105, 100, 0, 108, 97, 98, 101
    .byte 108, 45, 97, 110, 121, 0, 112, 114, 105, 111, 114, 105, 116, 121, 45, 109
    .byte 105, 110, 0, 112, 114, 105, 111, 114, 105, 116, 121, 45, 109, 97, 120, 0
    .byte 100, 101, 115, 99, 45, 99, 111, 110, 116, 97, 105, 110, 115, 0, 110, 111
    .byte 116, 101, 115, 45, 99, 111, 110, 116, 97, 105, 110, 115, 0, 111, 102, 102
    .byte 115, 101, 116, 0, 115, 111, 114, 116, 0, 114, 101, 118, 101, 114, 115, 101
    .byte 0, 100, 101, 102, 101, 114, 114, 101, 100, 0, 111, 118, 101, 114, 100, 117
    .byte 101, 0, 108, 111, 110, 103, 0, 112, 114, 101, 116, 116, 121, 0, 116, 114
    .byte 101, 101, 0, 102, 105, 101, 108, 100, 115, 0, 108, 105, 115, 116, 0, 100
    .byte 101, 116, 97, 105, 108, 115, 0, 111, 114, 112, 104, 97, 110, 115, 0, 113
    .byte 0, 113, 117, 101, 114, 121, 0, 105, 110, 99, 108, 117, 100, 101, 45, 100
    .byte 101, 102, 101, 114, 114, 101, 100, 0, 114, 101, 99, 117, 114, 115, 105, 118
    .byte 101, 0, 98, 114, 105, 101, 102, 0, 114, 101, 97, 100, 121, 0, 114, 101
    .byte 111, 112, 101, 110, 0, 114, 111, 98, 111, 116, 45, 100, 111, 99, 115, 0
    .byte 114, 111, 98, 111, 116, 95, 100, 111, 99, 115, 0, 99, 97, 110, 100, 105
    .byte 100, 97, 116, 101, 45, 108, 105, 109, 105, 116, 0, 115, 116, 97, 108, 101
    .byte 45, 99, 108, 97, 105, 109, 45, 104, 111, 117, 114, 115, 0, 115, 99, 104
    .byte 101, 100, 117, 108, 101, 114, 0, 115, 99, 104, 101, 100, 117, 108, 101, 0
    .byte 97, 108, 108, 124, 105, 115, 115, 117, 101, 124, 105, 115, 115, 117, 101, 45
    .byte 119, 105, 116, 104, 45, 99, 111, 117, 110, 116, 115, 124, 105, 115, 115, 117
    .byte 101, 45, 100, 101, 116, 97, 105, 108, 115, 124, 114, 101, 97, 100, 121, 45
    .byte 105, 115, 115, 117, 101, 124, 115, 116, 97, 108, 101, 45, 105, 115, 115, 117
    .byte 101, 124, 98, 108, 111, 99, 107, 101, 100, 45, 105, 115, 115, 117, 101, 124
    .byte 116, 114, 101, 101, 45, 110, 111, 100, 101, 124, 115, 116, 97, 116, 105, 115
    .byte 116, 105, 99, 115, 124, 99, 111, 111, 114, 100, 105, 110, 97, 116, 105, 111
    .byte 110, 45, 115, 116, 97, 116, 117, 115, 124, 97, 100, 100, 105, 116, 105, 118
    .byte 101, 45, 114, 101, 99, 111, 110, 99, 105, 108, 105, 97, 116, 105, 111, 110
    .byte 124, 118, 99, 115, 45, 115, 116, 97, 116, 117, 115, 124, 101, 114, 114, 111
    .byte 114, 124, 99, 111, 109, 109, 97, 110, 100, 115, 0, 115, 101, 97, 114, 99
    .byte 104, 0, 110, 111, 45, 119, 114, 97, 112, 0, 115, 104, 111, 119, 0, 100
    .byte 97, 121, 115, 0, 115, 116, 97, 108, 101, 0, 97, 99, 116, 105, 118, 105
    .byte 116, 121, 0, 110, 111, 45, 97, 99, 116, 105, 118, 105, 116, 121, 0, 97
    .byte 99, 116, 105, 118, 105, 116, 121, 45, 104, 111, 117, 114, 115, 0, 102, 108
    .byte 117, 115, 104, 45, 111, 110, 108, 121, 0, 105, 109, 112, 111, 114, 116, 45
    .byte 111, 110, 108, 121, 0, 115, 107, 105, 112, 45, 105, 110, 118, 97, 108, 105
    .byte 100, 45, 114, 101, 99, 111, 114, 100, 115, 0, 109, 101, 114, 103, 101, 0
    .byte 114, 101, 99, 111, 110, 99, 105, 108, 101, 0, 119, 105, 116, 110, 101, 115
    .byte 115, 0, 114, 101, 99, 111, 110, 99, 105, 108, 101, 45, 97, 100, 100, 105
    .byte 116, 105, 118, 101, 0, 109, 105, 103, 114, 97, 116, 101, 45, 115, 111, 117
    .byte 114, 99, 101, 45, 114, 101, 112, 111, 45, 112, 97, 116, 104, 0, 97, 112
    .byte 112, 108, 121, 0, 101, 120, 112, 101, 99, 116, 45, 112, 108, 97, 110, 45
    .byte 115, 104, 97, 50, 53, 54, 0, 114, 101, 115, 111, 108, 118, 101, 45, 115
    .byte 111, 117, 114, 99, 101, 45, 105, 100, 0, 119, 105, 116, 110, 101, 115, 115
    .byte 45, 99, 104, 117, 110, 107, 45, 108, 105, 110, 101, 115, 0, 119, 105, 116
    .byte 110, 101, 115, 115, 45, 112, 97, 114, 97, 108, 108, 101, 108, 105, 115, 109
    .byte 0, 101, 120, 112, 111, 114, 116, 45, 112, 97, 114, 97, 108, 108, 101, 108
    .byte 105, 115, 109, 0, 102, 111, 114, 99, 101, 45, 100, 98, 0, 102, 111, 114
    .byte 99, 101, 45, 106, 115, 111, 110, 108, 0, 97, 108, 108, 111, 119, 45, 101
    .byte 120, 116, 101, 114, 110, 97, 108, 45, 106, 115, 111, 110, 108, 0, 109, 97
    .byte 110, 105, 102, 101, 115, 116, 0, 101, 114, 114, 111, 114, 45, 112, 111, 108
    .byte 105, 99, 121, 0, 114, 101, 110, 97, 109, 101, 45, 112, 114, 101, 102, 105
    .byte 120, 0, 114, 101, 98, 117, 105, 108, 100, 0, 115, 121, 110, 99, 0, 117
    .byte 110, 100, 101, 102, 101, 114, 0, 100, 101, 115, 105, 103, 110, 0, 99, 104
    .byte 101, 99, 107, 45, 97, 99, 99, 101, 112, 116, 97, 110, 99, 101, 0, 117
    .byte 110, 99, 104, 101, 99, 107, 45, 97, 99, 99, 101, 112, 116, 97, 110, 99
    .byte 101, 0, 97, 100, 100, 45, 97, 99, 99, 101, 112, 116, 97, 110, 99, 101
    .byte 0, 110, 111, 116, 101, 115, 0, 97, 112, 112, 101, 110, 100, 45, 110, 111
    .byte 116, 101, 115, 0, 99, 108, 97, 105, 109, 0, 105, 102, 45, 117, 110, 99
    .byte 104, 97, 110, 103, 101, 100, 0, 97, 100, 100, 45, 108, 97, 98, 101, 108
    .byte 0, 114, 101, 109, 111, 118, 101, 45, 108, 97, 98, 101, 108, 0, 115, 101
    .byte 116, 45, 108, 97, 98, 101, 108, 115, 0, 115, 111, 117, 114, 99, 101, 45
    .byte 114, 101, 112, 111, 0, 115, 111, 117, 114, 99, 101, 45, 114, 101, 112, 111
    .byte 45, 112, 97, 116, 104, 0, 114, 117, 110, 116, 105, 109, 101, 45, 102, 105
    .byte 108, 101, 115, 0, 106, 115, 111, 110, 108, 0, 116, 105, 109, 101, 111, 117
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
    .short 0, 0, 65535, 0, 2, 0
    .byte 0, 0, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [1] agents */
    .short 163, 0, 0, 2, 6, 0
    .byte 6, 0, 0, 0
    .short (0), 0, 0, 0
    /* [2] audit */
    .short 170, 0, 0, 8, 0, 6
    .byte 0, 0, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [3] blocked */
    .short 235, 0, 0, 8, 9, 6
    .byte 0, 0, 0, 0
    .short (0), 0, 0, 0
    /* [4] capabilities */
    .short 255, 0, 0, 17, 3, 6
    .byte 0, 0, 0, 0
    .short (0), 0, 0, 0
    /* [5] capacity */
    .short 268, 0, 0, 20, 0, 6
    .byte 0, 0, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [6] changelog */
    .short 306, 0, 0, 20, 4, 6
    .byte 3, 0, 0, 0
    .short (0), 0, 0, 0
    /* [7] close */
    .short 416, 0, 0, 24, 11, 9
    .byte 0, 0, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [8] comments */
    .short 422, 431, 0, 35, 1, 9
    .byte 0, 0, 0, 1
    .short (CF_IS_GROUP), 0, 0, 0
    /* [9] completions */
    .short 446, 458, 0, 36, 1, 9
    .byte 0, 0, 0, 1
    .short (CF_POS0_REQ), 469, 0, 0
    /* [10] config */
    .short 506, 0, 0, 37, 0, 9
    .byte 0, 0, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [11] coordination */
    .short 513, 526, 0, 37, 0, 9
    .byte 0, 0, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [12] count */
    .short 711, 0, 0, 37, 15, 9
    .byte 0, 0, 0, 0
    .short (0), 0, 0, 0
    /* [13] create */
    .short 900, 0, 0, 52, 26, 9
    .byte 2, 0, 0, 1
    .short (0), 0, 0, 0
    /* [14] defer */
    .short 800, 0, 0, 78, 6, 11
    .byte 0, 0, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [15] delete */
    .short 936, 0, 0, 84, 6, 11
    .byte 1, 0, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [16] dep */
    .short 943, 0, 0, 90, 0, 12
    .byte 0, 0, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [17] doctor */
    .short 1131, 0, 0, 90, 17, 12
    .byte 14, 0, 5, 0
    .short (CF_IS_GROUP), 0, 0, 0
    /* [18] epic */
    .short 1138, 0, 0, 107, 0, 26
    .byte 0, 5, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [19] gate */
    .short 1143, 0, 0, 107, 0, 26
    .byte 0, 5, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [20] graph */
    .short 1177, 0, 0, 107, 4, 26
    .byte 1, 5, 0, 1
    .short (0), 0, 0, 0
    /* [21] history */
    .short 1183, 0, 0, 111, 0, 27
    .byte 0, 5, 0, 0
    .short (CF_IS_GROUP), 0, 0, 0
    /* [22] info */
    .short 1227, 0, 0, 111, 4, 27
    .byte 1, 5, 0, 0
    .short (0), 0, 0, 0
    /* [23] init */
    .short 1247, 0, 0, 115, 3, 28
    .byte 0, 5, 0, 0
    .short (0), 0, 0, 0
    /* [24] label */
    .short 210, 0, 0, 118, 0, 28
    .byte 0, 5, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [25] lint */
    .short 1252, 0, 0, 118, 2, 28
    .byte 0, 5, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [26] list */
    .short 1386, 0, 0, 120, 28, 28
    .byte 0, 5, 0, 0
    .short (0), 0, 0, 0
    /* [27] orphans */
    .short 1399, 0, 0, 148, 3, 28
    .byte 0, 5, 0, 0
    .short (0), 0, 0, 0
    /* [28] q */
    .short 1407, 0, 0, 151, 6, 28
    .byte 0, 5, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [29] query */
    .short 1409, 0, 0, 157, 0, 28
    .byte 0, 5, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [30] ready */
    .short 1448, 0, 0, 157, 18, 28
    .byte 2, 5, 0, 0
    .short (0), 0, 0, 0
    /* [31] reopen */
    .short 1454, 0, 0, 175, 5, 30
    .byte 0, 5, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [32] robot-docs */
    .short 1461, 1472, 0, 180, 0, 30
    .byte 0, 5, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [33] scheduler */
    .short 1517, 1527, 0, 180, 6, 30
    .byte 0, 5, 0, 0
    .short (0), 0, 0, 0
    /* [34] schema */
    .short 1191, 0, 0, 186, 2, 30
    .byte 0, 5, 0, 1
    .short (0), 1536, 0, 0
    /* [35] search */
    .short 1707, 0, 0, 188, 28, 30
    .byte 0, 5, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [36] show */
    .short 1722, 0, 0, 216, 4, 30
    .byte 1, 5, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [37] stale */
    .short 1732, 0, 0, 220, 2, 31
    .byte 0, 5, 0, 0
    .short (0), 0, 0, 0
    /* [38] stats */
    .short 223, 0, 0, 222, 10, 31
    .byte 0, 5, 0, 0
    .short (0), 0, 0, 0
    /* [39] status */
    .short 622, 0, 0, 232, 10, 31
    .byte 0, 5, 0, 0
    .short (0), 0, 0, 0
    /* [40] sync */
    .short 2074, 0, 0, 242, 26, 31
    .byte 4, 5, 7, 0
    .short (0), 0, 0, 0
    /* [41] undefer */
    .short 2079, 0, 0, 268, 5, 35
    .byte 0, 12, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [42] update */
    .short 136, 0, 0, 273, 35, 35
    .byte 5, 12, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [43] vcs-status */
    .short 2277, 0, 0, 308, 5, 40
    .byte 2, 12, 0, 0
    .short (0), 0, 0, 0
    /* [44] upgrade */
    .short 2288, 0, 0, 313, 4, 42
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [45] version */
    .short 113, 0, 0, 317, 2, 42
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [46] where */
    .short 2302, 0, 0, 319, 0, 42
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [47] audit record */
    .short 2370, 0, 2, 319, 9, 42
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [48] audit coordination */
    .short 513, 0, 2, 328, 2, 42
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [49] audit label */
    .short 210, 0, 2, 330, 2, 42
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [50] audit log */
    .short 2377, 0, 2, 332, 0, 42
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [51] audit summary */
    .short 2381, 0, 2, 332, 1, 42
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [52] capacity exempt */
    .short 2412, 0, 5, 333, 6, 42
    .byte 1, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [53] capacity renew */
    .short 2419, 0, 5, 339, 6, 43
    .byte 1, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [54] capacity revoke */
    .short 2425, 0, 5, 345, 5, 44
    .byte 1, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [55] capacity exemptions */
    .short 2432, 0, 5, 350, 2, 45
    .byte 0, 12, 0, 1
    .short (0), 0, 0, 0
    /* [56] comments add */
    .short 125, 0, 8, 352, 3, 45
    .byte 0, 12, 0, 2
    .short (CF_POS0_REQ | CF_POS1_MULTI), 0, 0, 0
    /* [57] comments list */
    .short 1386, 0, 8, 355, 1, 45
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [58] config list */
    .short 1386, 0, 10, 356, 2, 45
    .byte 1, 12, 0, 0
    .short (0), 0, 0, 0
    /* [59] config get */
    .short 2479, 0, 10, 358, 0, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [60] config schema */
    .short 1191, 0, 10, 358, 1, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [61] config set */
    .short 2483, 0, 10, 359, 0, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_MULTI | CF_POS0_MAX2), 0, 0, 0
    /* [62] config delete */
    .short 936, 2487, 10, 359, 0, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [63] config edit */
    .short 2493, 0, 10, 359, 0, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [64] config path */
    .short 2498, 0, 10, 359, 0, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [65] coordination status */
    .short 622, 0, 11, 359, 7, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [66] dep add */
    .short 125, 0, 16, 366, 2, 46
    .byte 0, 12, 0, 2
    .short (CF_POS0_REQ | CF_POS1_REQ), 0, 0, 0
    /* [67] dep import */
    .short 2562, 0, 16, 368, 1, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ | CF_POS0_PATH), 0, 0, 0
    /* [68] dep remove */
    .short 129, 2569, 16, 369, 1, 46
    .byte 0, 12, 0, 2
    .short (CF_POS0_REQ | CF_POS1_REQ), 0, 0, 0
    /* [69] dep list */
    .short 1386, 0, 16, 370, 4, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [70] dep tree */
    .short 1374, 0, 16, 374, 3, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [71] dep cycles */
    .short 2619, 0, 16, 377, 2, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [72] doctor capabilities */
    .short 255, 0, 17, 379, 2, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [73] doctor robot-docs */
    .short 1461, 1472, 17, 381, 1, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [74] doctor health */
    .short 2626, 0, 17, 382, 0, 46
    .byte 0, 12, 0, 0
    .short (CF_LOCAL_JSON), 0, 0, 0
    /* [75] doctor ls */
    .short 2633, 0, 17, 382, 0, 46
    .byte 0, 12, 0, 0
    .short (CF_LOCAL_JSON), 0, 0, 0
    /* [76] doctor undo */
    .short 2636, 0, 17, 382, 1, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ | CF_LOCAL_JSON), 0, 0, 0
    /* [77] doctor migrate-schema */
    .short 2641, 0, 17, 383, 0, 46
    .byte 0, 12, 0, 0
    .short (CF_IS_GROUP | CF_SUBCMD_REQ), 0, 0, 0
    /* [78] doctor explain */
    .short 2656, 0, 17, 383, 1, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_UNLESS_LIST | CF_LOCAL_JSON), 0, 0, 0
    /* [79] epic status */
    .short 622, 0, 18, 384, 1, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [80] epic close-eligible */
    .short 2678, 0, 18, 385, 2, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [81] gate report */
    .short 2711, 0, 19, 387, 6, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [82] gate list */
    .short 1386, 0, 19, 393, 1, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [83] history list */
    .short 1386, 0, 21, 394, 0, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [84] history diff */
    .short 2718, 0, 21, 394, 0, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [85] history restore */
    .short 2723, 0, 21, 394, 1, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [86] history prune */
    .short 2752, 0, 21, 395, 3, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [87] label add */
    .short 125, 0, 24, 398, 1, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [88] label remove */
    .short 129, 0, 24, 399, 1, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_MULTI), 0, 0, 0
    /* [89] label list */
    .short 1386, 0, 24, 400, 0, 46
    .byte 0, 12, 0, 1
    .short (0), 0, 0, 0
    /* [90] label list-all */
    .short 2758, 0, 24, 400, 0, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [91] label rename */
    .short 2767, 0, 24, 400, 0, 46
    .byte 0, 12, 0, 2
    .short (CF_POS0_REQ | CF_POS1_REQ), 0, 0, 0
    /* [92] query save */
    .short 2774, 0, 29, 400, 29, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [93] query run */
    .short 2779, 0, 29, 429, 28, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [94] query list */
    .short 1386, 0, 29, 457, 0, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [95] query delete */
    .short 936, 0, 29, 457, 0, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ), 0, 0, 0
    /* [96] robot-docs guide */
    .short 2783, 0, 32, 457, 2, 46
    .byte 0, 12, 0, 0
    .short (0), 0, 0, 0
    /* [97] doctor migrate-schema recover */
    .short 2789, 0, 77, 459, 0, 46
    .byte 0, 12, 0, 0
    .short (CF_LOCAL_JSON), 0, 0, 0
    /* [98] doctor migrate-schema plan */
    .short 2797, 0, 77, 459, 0, 46
    .byte 0, 12, 0, 0
    .short (CF_LOCAL_JSON), 0, 0, 0
    /* [99] doctor migrate-schema apply */
    .short 1886, 0, 77, 459, 1, 46
    .byte 0, 12, 0, 0
    .short (CF_LOCAL_JSON), 0, 0, 0
    /* [100] doctor migrate-schema undo */
    .short 2636, 0, 77, 460, 1, 46
    .byte 0, 12, 0, 1
    .short (CF_POS0_REQ | CF_LOCAL_JSON), 0, 0, 0
    /* [101] doctor migrate-schema heal */
    .short 2829, 0, 77, 461, 2, 46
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
    .short 125, 0, 0, 20
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 129, 0, 0, 154
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 136, 0, 0, 200
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 143, 0, 0, 48
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 149, 0, 0, 68
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 157, 0, 0, 86
    .byte 102, TAKES_FLAG, (0), 0
    .long 0
    .short 176, 0, 0, 112
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 182, 0, 0, 63
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 191, 0, 0, 206
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 196, 0, 0, 195
    .byte 116, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 201, 0, 0, 141
    .byte 112, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 210, 0, 0, 109
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 216, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 223, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 243, 251, 0, 51
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 216, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 223, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 277, 0, 0, 173
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 283, 0, 0, 175
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 293, 0, 0, 174
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 316, 0, 0, 149
    .byte 114, TAKES_HYPHEN, (0), 0
    .long 0
    .short 323, 0, 0, 193
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 157, 0, 0, 86
    .byte 102, TAKES_FLAG, (0), 0
    .long 0
    .short 342, 0, 0, 186
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 355, 0, 0, 169
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 363, 0, 0, 24
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 374, 0, 0, 95
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 382, 0, 0, 122
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 388, 0, 0, 44
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 402, 0, 0, 45
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 191, 0, 0, 206
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 439, 0, 0, 132
    .byte 111, TAKES_PATH, (0), 0
    .long 0
    .short 532, 0, 535, 38
    .byte 0, TAKES_ONEOF, (0), 0
    .long 0
    .short 571, 0, 0, 42
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 581, 0, 0, 41
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 593, 0, 0, 43
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 601, 0, 0, 39
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 613, 0, 0, 40
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 622, 0, 0, 184
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 196, 0, 0, 195
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 201, 0, 0, 141
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 629, 0, 0, 31
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 638, 0, 0, 196
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 649, 0, 0, 100
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 664, 0, 0, 104
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 682, 0, 0, 190
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 697, 0, 0, 76
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 717, 0, 0, 189
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 196, 0, 0, 195
    .byte 116, TAKES_TEXT, (0), 0
    .long 0
    .short 723, 0, 0, 178
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 201, 0, 0, 141
    .byte 112, TAKES_TEXT, (0), 0
    .long 0
    .short 728, 740, 0, 60
    .byte 100, TAKES_HYPHEN, (0), 0
    .long 0
    .short 745, 0, 0, 61
    .byte 0, TAKES_PATH, (0), 0
    .long 0
    .short 629, 0, 0, 31
    .byte 97, TAKES_TEXT, (0), 0
    .long 0
    .short 762, 0, 0, 134
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 768, 0, 0, 111
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 775, 0, 0, 136
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 782, 0, 0, 58
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 787, 0, 0, 75
    .byte 101, TAKES_SIGNED, (0), 0
    .long 0
    .short 796, 0, 0, 69
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 800, 0, 0, 55
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 806, 0, 0, 81
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 819, 0, 0, 71
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 622, 0, 0, 184
    .byte 115, TAKES_TEXT, (0), 0
    .long 0
    .short 829, 849, 0, 17
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 860, 0, 0, 139
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 874, 0, 0, 23
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 149, 0, 0, 68
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 888, 0, 0, 172
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 895, 0, 0, 83
    .byte 102, TAKES_PATH, (0), 0
    .long 0
    .short 363, 0, 0, 24
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 374, 0, 0, 95
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 382, 0, 0, 122
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 907, 0, 0, 199
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 323, 0, 0, 193
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 363, 0, 0, 24
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 374, 0, 0, 95
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 382, 0, 0, 122
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 316, 0, 0, 149
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 913, 0, 0, 90
    .byte 0, TAKES_PATH, (0), 0
    .long 0
    .short 923, 0, 0, 47
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 157, 0, 0, 86
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 931, 0, 0, 94
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 149, 0, 0, 68
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 947, 954, 0, 157
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 958, 0, 0, 158
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 973, 0, 0, 28
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 149, 0, 0, 68
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 995, 0, 0, 164
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1008, 0, 0, 148
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1014, 0, 0, 92
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1032, 0, 0, 130
    .byte 0, TAKES_TEXT, (OF_MANY | OF_MULTI_VALS), 0
    .long 0
    .short 1037, 0, 0, 176
    .byte 0, TAKES_TEXT, (OF_MANY | OF_MULTI_VALS), 0
    .long 0
    .short 1042, 0, 0, 198
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1058, 0, 0, 167
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1067, 0, 0, 168
    .byte 0, TAKES_PATH, (0), 0
    .long 0
    .short 1080, 0, 0, 107
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1085, 0, 0, 36
    .byte 0, TAKES_PATH, (0), 0
    .long 0
    .short 1092, 0, 0, 101
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1103, 0, 0, 103
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1117, 0, 0, 37
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1148, 0, 0, 26
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1152, 0, 0, 57
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1165, 0, 0, 53
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1173, 0, 0, 67
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1191, 0, 0, 166
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1198, 0, 0, 145
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1210, 0, 0, 202
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1220, 0, 0, 187
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1232, 0, 0, 138
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 157, 0, 0, 86
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1239, 0, 0, 33
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 196, 0, 0, 195
    .byte 116, TAKES_TEXT, (0), 0
    .long 0
    .short 622, 0, 0, 184
    .byte 115, TAKES_TEXT, (0), 0
    .long 0
    .short 622, 0, 0, 184
    .byte 115, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 196, 0, 0, 195
    .byte 116, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 629, 0, 0, 31
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 638, 0, 0, 196
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1257, 0, 0, 97
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 210, 0, 0, 109
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1260, 0, 0, 110
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 697, 0, 0, 76
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 201, 0, 0, 141
    .byte 112, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1270, 0, 0, 143
    .byte 0, TAKES_BYTE, (0), 0
    .long 0
    .short 1283, 0, 0, 142
    .byte 0, TAKES_BYTE, (0), 0
    .long 0
    .short 682, 0, 0, 190
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1296, 0, 0, 59
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1310, 0, 0, 127
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1148, 0, 0, 26
    .byte 97, TAKES_FLAG, (0), 0
    .long 0
    .short 176, 0, 0, 112
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1325, 0, 0, 128
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1332, 0, 0, 179
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1337, 0, 0, 162
    .byte 114, TAKES_FLAG, (0), 0
    .long 0
    .short 1345, 0, 0, 56
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1354, 0, 0, 133
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1362, 0, 0, 114
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1367, 0, 0, 140
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1374, 0, 0, 194
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 191, 0, 0, 206
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 216, 0, 0, 89
    .byte 0, TAKES_FORMAT, (0), 0
    .long 0
    .short 223, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1379, 0, 0, 82
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1391, 0, 0, 64
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 954, 0, 0, 84
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 201, 0, 0, 141
    .byte 112, TAKES_TEXT, (0), 0
    .long 0
    .short 196, 0, 0, 195
    .byte 116, TAKES_TEXT, (0), 0
    .long 0
    .short 768, 0, 0, 111
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 728, 740, 0, 60
    .byte 100, TAKES_HYPHEN, (0), 0
    .long 0
    .short 775, 0, 0, 136
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 787, 0, 0, 75
    .byte 101, TAKES_SIGNED, (0), 0
    .long 0
    .short 176, 0, 0, 112
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 629, 0, 0, 31
    .byte 0, TAKES_MAYBE, (0), 0
    .long 0
    .short 638, 0, 0, 196
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 210, 0, 0, 109
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1260, 0, 0, 110
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 697, 0, 0, 76
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 196, 0, 0, 195
    .byte 116, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 201, 0, 0, 141
    .byte 112, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1332, 0, 0, 179
    .byte 0, TAKES_SORT, (0), 0
    .long 0
    .short 1415, 0, 0, 102
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 775, 0, 0, 136
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1432, 0, 0, 153
    .byte 114, TAKES_FLAG, (0), 0
    .long 0
    .short 1138, 0, 0, 72
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 191, 0, 0, 206
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 216, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 223, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1442, 0, 0, 35
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 316, 0, 0, 149
    .byte 114, TAKES_HYPHEN, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 363, 0, 0, 24
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 374, 0, 0, 95
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 382, 0, 0, 122
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 176, 0, 0, 112
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1483, 0, 0, 46
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1499, 0, 0, 182
    .byte 0, TAKES_LONG, (0), 0
    .long 0
    .short 216, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 223, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 216, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 223, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 622, 0, 0, 184
    .byte 115, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 196, 0, 0, 195
    .byte 116, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 629, 0, 0, 31
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 638, 0, 0, 196
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1257, 0, 0, 97
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 210, 0, 0, 109
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1260, 0, 0, 110
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 697, 0, 0, 76
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 201, 0, 0, 141
    .byte 112, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1270, 0, 0, 143
    .byte 0, TAKES_BYTE, (0), 0
    .long 0
    .short 1283, 0, 0, 142
    .byte 0, TAKES_BYTE, (0), 0
    .long 0
    .short 682, 0, 0, 190
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1296, 0, 0, 59
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1310, 0, 0, 127
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1148, 0, 0, 26
    .byte 97, TAKES_FLAG, (0), 0
    .long 0
    .short 176, 0, 0, 112
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1325, 0, 0, 128
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1332, 0, 0, 179
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1337, 0, 0, 162
    .byte 114, TAKES_FLAG, (0), 0
    .long 0
    .short 1345, 0, 0, 56
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1354, 0, 0, 133
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1362, 0, 0, 114
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1367, 0, 0, 140
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1374, 0, 0, 194
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 191, 0, 0, 206
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 216, 0, 0, 89
    .byte 0, TAKES_FORMAT, (0), 0
    .long 0
    .short 223, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1379, 0, 0, 82
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 216, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 191, 0, 0, 206
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1714, 0, 0, 124
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 223, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1727, 0, 0, 54
    .byte 0, TAKES_LONG, (0), 0
    .long 0
    .short 622, 0, 0, 184
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 593, 0, 0, 43
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 581, 0, 0, 41
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 601, 0, 0, 39
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 613, 0, 0, 40
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1738, 0, 0, 18
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1747, 0, 0, 123
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1759, 0, 0, 19
    .byte 0, TAKES_MEDIUM, (0), 0
    .long 0
    .short 216, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 223, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 593, 0, 0, 43
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 581, 0, 0, 41
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 601, 0, 0, 39
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 613, 0, 0, 40
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1738, 0, 0, 18
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1747, 0, 0, 123
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1759, 0, 0, 19
    .byte 0, TAKES_MEDIUM, (0), 0
    .long 0
    .short 216, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 223, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1774, 0, 0, 85
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1785, 0, 0, 99
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1797, 0, 0, 177
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1818, 0, 0, 118
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1824, 0, 0, 151
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 149, 0, 0, 68
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 622, 0, 0, 184
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1834, 0, 0, 203
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1842, 0, 0, 152
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1861, 0, 0, 121
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1886, 0, 0, 30
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1892, 0, 0, 78
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1911, 0, 0, 160
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1929, 0, 0, 204
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1949, 0, 0, 205
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1969, 0, 0, 80
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 157, 0, 0, 86
    .byte 102, TAKES_FLAG, (0), 0
    .long 0
    .short 1988, 0, 0, 87
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1997, 0, 0, 88
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2009, 0, 0, 27
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2030, 0, 0, 115
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2039, 0, 0, 74
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1399, 0, 0, 131
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2052, 0, 0, 156
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2066, 0, 0, 150
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 323, 0, 0, 193
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 363, 0, 0, 24
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 374, 0, 0, 95
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 382, 0, 0, 122
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 717, 0, 0, 189
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 728, 740, 0, 60
    .byte 100, TAKES_HYPHEN, (0), 0
    .long 0
    .short 745, 0, 0, 61
    .byte 0, TAKES_PATH, (0), 0
    .long 0
    .short 2087, 0, 0, 62
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 829, 849, 0, 17
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 860, 0, 0, 139
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 2094, 0, 0, 49
    .byte 0, TAKES_HYPHEN, (OF_MANY), 0
    .long 0
    .short 2111, 0, 0, 197
    .byte 0, TAKES_HYPHEN, (OF_MANY), 0
    .long 0
    .short 2130, 0, 0, 21
    .byte 0, TAKES_HYPHEN, (OF_MANY), 0
    .long 0
    .short 2145, 0, 0, 126
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 2151, 0, 0, 29
    .byte 0, TAKES_HYPHEN, (OF_MANY), 0
    .long 0
    .short 323, 0, 0, 193
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 622, 0, 0, 184
    .byte 115, TAKES_TEXT, (0), 0
    .long 0
    .short 201, 0, 0, 141
    .byte 112, TAKES_TEXT, (0), 0
    .long 0
    .short 196, 0, 0, 195
    .byte 116, TAKES_TEXT, (0), 0
    .long 0
    .short 629, 0, 0, 31
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 762, 0, 0, 134
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2164, 0, 0, 50
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2170, 0, 0, 98
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 157, 0, 0, 86
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 796, 0, 0, 69
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 800, 0, 0, 55
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 787, 0, 0, 75
    .byte 0, TAKES_SIGNED, (0), 0
    .long 0
    .short 2183, 0, 0, 22
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 2193, 0, 0, 155
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 2206, 768, 0, 170
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 775, 0, 0, 136
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 806, 0, 0, 81
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2217, 0, 0, 180
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2229, 0, 0, 181
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 874, 0, 0, 23
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 355, 0, 0, 169
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 363, 0, 0, 24
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 374, 0, 0, 95
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 382, 0, 0, 122
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2246, 0, 0, 165
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2260, 0, 0, 106
    .byte 0, TAKES_PATH, (0), 0
    .long 0
    .short 2009, 0, 0, 27
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2266, 0, 0, 188
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 143, 0, 0, 48
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 157, 0, 0, 86
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 113, 0, 0, 14
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 149, 0, 0, 68
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 143, 0, 0, 48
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
    .short 382, 0, 0, 122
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
    .short 243, 0, 0, 51
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 210, 0, 0, 109
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 316, 0, 0, 149
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1727, 0, 0, 54
    .byte 0, TAKES_MEDIUM, (0), 0
    .long 0
    .short 622, 0, 0, 184
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2389, 0, 0, 93
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2395, 0, 0, 147
    .byte 0, TAKES_TEXT, (OF_REQUIRED), 0
    .long 0
    .short 316, 0, 0, 149
    .byte 0, TAKES_TEXT, (OF_REQUIRED), 0
    .long 0
    .short 2404, 0, 0, 79
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 622, 0, 0, 184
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
    .short 316, 0, 0, 149
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 622, 0, 0, 184
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2389, 0, 0, 93
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2395, 0, 0, 147
    .byte 0, TAKES_TEXT, (OF_REQUIRED), 0
    .long 0
    .short 316, 0, 0, 149
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1183, 0, 0, 96
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 895, 0, 0, 83
    .byte 102, TAKES_PATH, (0), 0
    .long 0
    .short 2443, 0, 0, 32
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2450, 2458, 0, 119
    .byte 109, TAKES_HYPHEN, (0), 0
    .long 0
    .short 191, 0, 0, 206
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2466, 0, 0, 144
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2474, 0, 0, 201
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 216, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 2503, 0, 2514, 135
    .byte 0, TAKES_ONEOF, (0), 0
    .long 0
    .short 422, 0, 0, 52
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 2540, 0, 0, 159
    .byte 0, TAKES_PATH, (0), 0
    .long 0
    .short 163, 0, 0, 25
    .byte 0, TAKES_PATH, (0), 0
    .long 0
    .short 216, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 223, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 196, 0, 0, 195
    .byte 116, TAKES_TEXT, (0), 0
    .long 0
    .short 2553, 0, 0, 120
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 196, 0, 0, 195
    .byte 116, TAKES_TEXT, (0), 0
    .long 0
    .short 2572, 0, 2582, 65
    .byte 0, TAKES_ONEOF, (0), 0
    .long 0
    .short 196, 0, 0, 195
    .byte 116, TAKES_TEXT, (0), 0
    .long 0
    .short 216, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 223, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2572, 0, 2582, 65
    .byte 100, TAKES_ONEOF, (0), 0
    .long 0
    .short 2595, 0, 0, 117
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 216, 0, 0, 89
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2605, 0, 0, 34
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 649, 0, 0, 100
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 216, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 243, 0, 0, 51
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 216, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 149, 0, 0, 68
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1386, 0, 0, 113
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2664, 0, 0, 70
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 149, 0, 0, 68
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 323, 0, 0, 193
    .byte 0, TAKES_HYPHEN, (0), 0
    .long 0
    .short 1143, 0, 0, 91
    .byte 0, TAKES_TEXT, (OF_REQUIRED), 0
    .long 0
    .short 2395, 0, 0, 147
    .byte 0, TAKES_TEXT, (OF_REQUIRED), 0
    .long 0
    .short 622, 0, 2693, 184
    .byte 0, TAKES_ONEOF, (OF_REQUIRED), 0
    .long 0
    .short 2703, 0, 0, 191
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 2706, 0, 0, 125
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 229, 0, 0, 163
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 157, 0, 0, 86
    .byte 102, TAKES_FLAG, (0), 0
    .long 0
    .short 1080, 0, 0, 107
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 2731, 0, 0, 129
    .byte 0, TAKES_MEDIUM, (0), 0
    .long 0
    .short 2742, 0, 0, 116
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 210, 0, 0, 109
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 210, 0, 0, 109
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 728, 0, 0, 60
    .byte 100, TAKES_TEXT, (0), 0
    .long 0
    .short 622, 0, 0, 184
    .byte 115, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 196, 0, 0, 195
    .byte 116, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 629, 0, 0, 31
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 638, 0, 0, 196
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1257, 0, 0, 97
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 210, 0, 0, 109
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1260, 0, 0, 110
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 697, 0, 0, 76
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 201, 0, 0, 141
    .byte 112, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1270, 0, 0, 143
    .byte 0, TAKES_BYTE, (0), 0
    .long 0
    .short 1283, 0, 0, 142
    .byte 0, TAKES_BYTE, (0), 0
    .long 0
    .short 682, 0, 0, 190
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1296, 0, 0, 59
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1310, 0, 0, 127
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1148, 0, 0, 26
    .byte 97, TAKES_FLAG, (0), 0
    .long 0
    .short 176, 0, 0, 112
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1325, 0, 0, 128
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1332, 0, 0, 179
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1337, 0, 0, 162
    .byte 114, TAKES_FLAG, (0), 0
    .long 0
    .short 1345, 0, 0, 56
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1354, 0, 0, 133
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1362, 0, 0, 114
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1367, 0, 0, 140
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1374, 0, 0, 194
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 191, 0, 0, 206
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 216, 0, 0, 89
    .byte 0, TAKES_FORMAT, (0), 0
    .long 0
    .short 223, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1379, 0, 0, 82
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 622, 0, 0, 184
    .byte 115, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 196, 0, 0, 195
    .byte 116, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 629, 0, 0, 31
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 638, 0, 0, 196
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1257, 0, 0, 97
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 210, 0, 0, 109
    .byte 108, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1260, 0, 0, 110
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 697, 0, 0, 76
    .byte 0, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 201, 0, 0, 141
    .byte 112, TAKES_TEXT, (OF_MANY), 0
    .long 0
    .short 1270, 0, 0, 143
    .byte 0, TAKES_BYTE, (0), 0
    .long 0
    .short 1283, 0, 0, 142
    .byte 0, TAKES_BYTE, (0), 0
    .long 0
    .short 682, 0, 0, 190
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1296, 0, 0, 59
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1310, 0, 0, 127
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1148, 0, 0, 26
    .byte 97, TAKES_FLAG, (0), 0
    .long 0
    .short 176, 0, 0, 112
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1325, 0, 0, 128
    .byte 0, TAKES_NATURAL, (0), 0
    .long 0
    .short 1332, 0, 0, 179
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 1337, 0, 0, 162
    .byte 114, TAKES_FLAG, (0), 0
    .long 0
    .short 1345, 0, 0, 56
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1354, 0, 0, 133
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1362, 0, 0, 114
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1367, 0, 0, 140
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1374, 0, 0, 194
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 191, 0, 0, 206
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 216, 0, 0, 89
    .byte 0, TAKES_FORMAT, (0), 0
    .long 0
    .short 223, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 1379, 0, 0, 82
    .byte 0, TAKES_TEXT, (0), 0
    .long 0
    .short 216, 0, 0, 89
    .byte 0, TAKES_BASIC, (0), 0
    .long 0
    .short 223, 0, 0, 183
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 2802, 0, 0, 137
    .byte 0, TAKES_TEXT, (OF_REQUIRED), 0
    .long 0
    .short 149, 0, 0, 68
    .byte 0, TAKES_FLAG, (0), 0
    .long 0
    .short 149, 0, 0, 68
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

.macro LINE_USTRPOOL
    .byte 0, 97, 103, 101, 110, 116, 115, 0, 97, 117, 100, 105, 116, 0, 98, 108
    .byte 111, 99, 107, 101, 100, 0, 99, 97, 112, 97, 98, 105, 108, 105, 116, 105
    .byte 101, 115, 0, 99, 97, 112, 97, 99, 105, 116, 121, 0, 99, 104, 97, 110
    .byte 103, 101, 108, 111, 103, 0, 99, 108, 111, 115, 101, 0, 99, 111, 109, 109
    .byte 101, 110, 116, 115, 0, 99, 111, 109, 109, 101, 110, 116, 0, 99, 111, 109
    .byte 112, 108, 101, 116, 105, 111, 110, 115, 0, 99, 111, 109, 112, 108, 101, 116
    .byte 105, 111, 110, 0, 99, 111, 110, 102, 105, 103, 0, 99, 111, 111, 114, 100
    .byte 105, 110, 97, 116, 105, 111, 110, 0, 99, 111, 111, 114, 100, 0, 99, 111
    .byte 117, 110, 116, 0, 99, 114, 101, 97, 116, 101, 0, 100, 101, 102, 101, 114
    .byte 0, 100, 101, 108, 101, 116, 101, 0, 100, 101, 112, 0, 100, 111, 99, 116
    .byte 111, 114, 0, 101, 112, 105, 99, 0, 103, 97, 116, 101, 0, 103, 114, 97
    .byte 112, 104, 0, 104, 105, 115, 116, 111, 114, 121, 0, 105, 110, 102, 111, 0
    .byte 105, 110, 105, 116, 0, 108, 97, 98, 101, 108, 0, 108, 105, 110, 116, 0
    .byte 108, 105, 115, 116, 0, 111, 114, 112, 104, 97, 110, 115, 0, 113, 0, 113
    .byte 117, 101, 114, 121, 0, 114, 101, 97, 100, 121, 0, 114, 101, 111, 112, 101
    .byte 110, 0, 114, 111, 98, 111, 116, 45, 100, 111, 99, 115, 0, 114, 111, 98
    .byte 111, 116, 95, 100, 111, 99, 115, 0, 115, 99, 104, 101, 100, 117, 108, 101
    .byte 114, 0, 115, 99, 104, 101, 100, 117, 108, 101, 0, 115, 99, 104, 101, 109
    .byte 97, 0, 115, 101, 97, 114, 99, 104, 0, 115, 104, 111, 119, 0, 115, 116
    .byte 97, 108, 101, 0, 115, 116, 97, 116, 115, 0, 115, 116, 97, 116, 117, 115
    .byte 0, 115, 121, 110, 99, 0, 117, 110, 100, 101, 102, 101, 114, 0, 117, 112
    .byte 100, 97, 116, 101, 0, 118, 99, 115, 45, 115, 116, 97, 116, 117, 115, 0
    .byte 117, 112, 103, 114, 97, 100, 101, 0, 118, 101, 114, 115, 105, 111, 110, 0
    .byte 119, 104, 101, 114, 101, 0, 104, 101, 108, 112, 0, 100, 98, 0, 45, 45
    .byte 100, 98, 32, 60, 68, 66, 62, 0, 97, 99, 116, 111, 114, 0, 45, 45
    .byte 97, 99, 116, 111, 114, 32, 60, 65, 67, 84, 79, 82, 62, 0, 106, 115
    .byte 111, 110, 0, 45, 45, 106, 115, 111, 110, 0, 110, 111, 45, 100, 97, 101
    .byte 109, 111, 110, 0, 45, 45, 110, 111, 45, 100, 97, 101, 109, 111, 110, 0
    .byte 110, 111, 45, 97, 117, 116, 111, 45, 102, 108, 117, 115, 104, 0, 45, 45
    .byte 110, 111, 45, 97, 117, 116, 111, 45, 102, 108, 117, 115, 104, 0, 110, 111
    .byte 45, 97, 117, 116, 111, 45, 105, 109, 112, 111, 114, 116, 0, 45, 45, 110
    .byte 111, 45, 97, 117, 116, 111, 45, 105, 109, 112, 111, 114, 116, 0, 97, 108
    .byte 108, 111, 119, 45, 115, 116, 97, 108, 101, 0, 45, 45, 97, 108, 108, 111
    .byte 119, 45, 115, 116, 97, 108, 101, 0, 108, 111, 99, 107, 45, 116, 105, 109
    .byte 101, 111, 117, 116, 0, 45, 45, 108, 111, 99, 107, 45, 116, 105, 109, 101
    .byte 111, 117, 116, 32, 60, 76, 79, 67, 75, 95, 84, 73, 77, 69, 79, 85
    .byte 84, 62, 0, 110, 111, 45, 100, 98, 0, 45, 45, 110, 111, 45, 100, 98
    .byte 0, 118, 101, 114, 98, 111, 115, 101, 0, 45, 45, 118, 101, 114, 98, 111
    .byte 115, 101, 46, 46, 46, 0, 113, 117, 105, 101, 116, 0, 45, 45, 113, 117
    .byte 105, 101, 116, 0, 110, 111, 45, 99, 111, 108, 111, 114, 0, 45, 45, 110
    .byte 111, 45, 99, 111, 108, 111, 114, 0, 45, 45, 104, 101, 108, 112, 0, 45
    .byte 45, 118, 101, 114, 115, 105, 111, 110, 0, 98, 114, 32, 91, 79, 80, 84
    .byte 73, 79, 78, 83, 93, 32, 60, 67, 79, 77, 77, 65, 78, 68, 62, 0
    .byte 98, 114, 0, 97, 100, 100, 0, 45, 45, 97, 100, 100, 0, 114, 101, 109
    .byte 111, 118, 101, 0, 45, 45, 114, 101, 109, 111, 118, 101, 0, 45, 45, 117
    .byte 112, 100, 97, 116, 101, 0, 99, 104, 101, 99, 107, 0, 45, 45, 99, 104
    .byte 101, 99, 107, 0, 100, 114, 121, 45, 114, 117, 110, 0, 45, 45, 100, 114
    .byte 121, 45, 114, 117, 110, 0, 102, 111, 114, 99, 101, 0, 45, 45, 102, 111
    .byte 114, 99, 101, 0, 98, 114, 32, 97, 103, 101, 110, 116, 115, 32, 91, 79
    .byte 80, 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 97, 103, 101, 110, 116
    .byte 115, 0, 114, 101, 99, 111, 114, 100, 0, 108, 111, 103, 0, 115, 117, 109
    .byte 109, 97, 114, 121, 0, 98, 114, 32, 97, 117, 100, 105, 116, 32, 91, 79
    .byte 80, 84, 73, 79, 78, 83, 93, 32, 60, 67, 79, 77, 77, 65, 78, 68
    .byte 62, 0, 98, 114, 32, 97, 117, 100, 105, 116, 0, 108, 105, 109, 105, 116
    .byte 0, 45, 45, 108, 105, 109, 105, 116, 32, 60, 76, 73, 77, 73, 84, 62
    .byte 0, 100, 101, 116, 97, 105, 108, 101, 100, 0, 45, 45, 100, 101, 116, 97
    .byte 105, 108, 101, 100, 0, 119, 114, 97, 112, 0, 45, 45, 119, 114, 97, 112
    .byte 0, 116, 121, 112, 101, 0, 45, 45, 116, 121, 112, 101, 32, 60, 84, 89
    .byte 80, 69, 62, 0, 112, 114, 105, 111, 114, 105, 116, 121, 0, 45, 45, 112
    .byte 114, 105, 111, 114, 105, 116, 121, 32, 60, 80, 82, 73, 79, 82, 73, 84
    .byte 89, 62, 0, 45, 45, 108, 97, 98, 101, 108, 32, 60, 76, 65, 66, 69
    .byte 76, 62, 0, 116, 101, 120, 116, 0, 116, 111, 111, 110, 0, 102, 111, 114
    .byte 109, 97, 116, 0, 45, 45, 102, 111, 114, 109, 97, 116, 32, 60, 70, 79
    .byte 82, 77, 65, 84, 62, 0, 45, 45, 115, 116, 97, 116, 115, 0, 114, 111
    .byte 98, 111, 116, 0, 45, 45, 114, 111, 98, 111, 116, 0, 98, 114, 32, 98
    .byte 108, 111, 99, 107, 101, 100, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93
    .byte 0, 98, 114, 32, 98, 108, 111, 99, 107, 101, 100, 0, 102, 111, 114, 0
    .byte 99, 111, 109, 109, 97, 110, 100, 0, 45, 45, 99, 111, 109, 109, 97, 110
    .byte 100, 32, 60, 67, 79, 77, 77, 65, 78, 68, 95, 80, 65, 84, 72, 62
    .byte 0, 98, 114, 32, 99, 97, 112, 97, 98, 105, 108, 105, 116, 105, 101, 115
    .byte 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 99, 97
    .byte 112, 97, 98, 105, 108, 105, 116, 105, 101, 115, 0, 101, 120, 101, 109, 112
    .byte 116, 0, 114, 101, 110, 101, 119, 0, 114, 101, 118, 111, 107, 101, 0, 101
    .byte 120, 101, 109, 112, 116, 105, 111, 110, 115, 0, 98, 114, 32, 99, 97, 112
    .byte 97, 99, 105, 116, 121, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32
    .byte 60, 67, 79, 77, 77, 65, 78, 68, 62, 0, 98, 114, 32, 99, 97, 112
    .byte 97, 99, 105, 116, 121, 0, 115, 105, 110, 99, 101, 0, 45, 45, 115, 105
    .byte 110, 99, 101, 32, 60, 83, 73, 78, 67, 69, 62, 0, 115, 105, 110, 99
    .byte 101, 45, 116, 97, 103, 0, 45, 45, 115, 105, 110, 99, 101, 45, 116, 97
    .byte 103, 32, 60, 83, 73, 78, 67, 69, 95, 84, 65, 71, 62, 0, 115, 105
    .byte 110, 99, 101, 45, 99, 111, 109, 109, 105, 116, 0, 45, 45, 115, 105, 110
    .byte 99, 101, 45, 99, 111, 109, 109, 105, 116, 32, 60, 83, 73, 78, 67, 69
    .byte 95, 67, 79, 77, 77, 73, 84, 62, 0, 98, 114, 32, 99, 104, 97, 110
    .byte 103, 101, 108, 111, 103, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 0
    .byte 98, 114, 32, 99, 104, 97, 110, 103, 101, 108, 111, 103, 0, 114, 101, 97
    .byte 115, 111, 110, 0, 45, 45, 114, 101, 97, 115, 111, 110, 32, 60, 82, 69
    .byte 65, 83, 79, 78, 62, 0, 116, 114, 97, 110, 115, 105, 116, 105, 111, 110
    .byte 45, 99, 111, 109, 109, 101, 110, 116, 0, 45, 45, 116, 114, 97, 110, 115
    .byte 105, 116, 105, 111, 110, 45, 99, 111, 109, 109, 101, 110, 116, 32, 60, 67
    .byte 79, 77, 77, 69, 78, 84, 62, 0, 115, 117, 103, 103, 101, 115, 116, 45
    .byte 110, 101, 120, 116, 0, 45, 45, 115, 117, 103, 103, 101, 115, 116, 45, 110
    .byte 101, 120, 116, 0, 115, 101, 115, 115, 105, 111, 110, 0, 45, 45, 115, 101
    .byte 115, 115, 105, 111, 110, 32, 60, 83, 69, 83, 83, 73, 79, 78, 62, 0
    .byte 97, 103, 101, 110, 116, 45, 110, 97, 109, 101, 0, 45, 45, 97, 103, 101
    .byte 110, 116, 45, 110, 97, 109, 101, 32, 60, 78, 65, 77, 69, 62, 0, 104
    .byte 97, 114, 110, 101, 115, 115, 0, 45, 45, 104, 97, 114, 110, 101, 115, 115
    .byte 32, 60, 72, 65, 82, 78, 69, 83, 83, 62, 0, 109, 111, 100, 101, 108
    .byte 0, 45, 45, 109, 111, 100, 101, 108, 32, 60, 77, 79, 68, 69, 76, 62
    .byte 0, 98, 121, 112, 97, 115, 115, 45, 112, 111, 108, 105, 99, 121, 0, 45
    .byte 45, 98, 121, 112, 97, 115, 115, 45, 112, 111, 108, 105, 99, 121, 0, 98
    .byte 121, 112, 97, 115, 115, 45, 114, 101, 97, 115, 111, 110, 0, 45, 45, 98
    .byte 121, 112, 97, 115, 115, 45, 114, 101, 97, 115, 111, 110, 32, 60, 82, 69
    .byte 65, 83, 79, 78, 62, 0, 91, 73, 68, 83, 93, 46, 46, 46, 0, 98
    .byte 114, 32, 99, 108, 111, 115, 101, 32, 91, 79, 80, 84, 73, 79, 78, 83
    .byte 93, 32, 91, 73, 68, 83, 93, 46, 46, 46, 0, 98, 114, 32, 99, 108
    .byte 111, 115, 101, 0, 91, 73, 68, 93, 0, 98, 114, 32, 99, 111, 109, 109
    .byte 101, 110, 116, 115, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 91
    .byte 73, 68, 93, 32, 91, 67, 79, 77, 77, 65, 78, 68, 93, 0, 98, 114
    .byte 32, 99, 111, 109, 109, 101, 110, 116, 115, 0, 111, 117, 116, 112, 117, 116
    .byte 0, 45, 45, 111, 117, 116, 112, 117, 116, 32, 60, 79, 85, 84, 80, 85
    .byte 84, 62, 0, 60, 83, 72, 69, 76, 76, 62, 0, 98, 97, 115, 104, 0
    .byte 122, 115, 104, 0, 102, 105, 115, 104, 0, 112, 111, 119, 101, 114, 115, 104
    .byte 101, 108, 108, 0, 101, 108, 118, 105, 115, 104, 0, 98, 114, 32, 99, 111
    .byte 109, 112, 108, 101, 116, 105, 111, 110, 115, 32, 91, 79, 80, 84, 73, 79
    .byte 78, 83, 93, 32, 60, 83, 72, 69, 76, 76, 62, 0, 98, 114, 32, 99
    .byte 111, 109, 112, 108, 101, 116, 105, 111, 110, 115, 0, 103, 101, 116, 0, 115
    .byte 101, 116, 0, 117, 110, 115, 101, 116, 0, 101, 100, 105, 116, 0, 112, 97
    .byte 116, 104, 0, 98, 114, 32, 99, 111, 110, 102, 105, 103, 32, 91, 79, 80
    .byte 84, 73, 79, 78, 83, 93, 32, 60, 67, 79, 77, 77, 65, 78, 68, 62
    .byte 0, 98, 114, 32, 99, 111, 110, 102, 105, 103, 0, 98, 114, 32, 99, 111
    .byte 111, 114, 100, 105, 110, 97, 116, 105, 111, 110, 32, 91, 79, 80, 84, 73
    .byte 79, 78, 83, 93, 32, 60, 67, 79, 77, 77, 65, 78, 68, 62, 0, 98
    .byte 114, 32, 99, 111, 111, 114, 100, 105, 110, 97, 116, 105, 111, 110, 0, 97
    .byte 115, 115, 105, 103, 110, 101, 101, 0, 98, 121, 0, 45, 45, 98, 121, 32
    .byte 60, 66, 89, 62, 0, 98, 121, 45, 115, 116, 97, 116, 117, 115, 0, 45
    .byte 45, 98, 121, 45, 115, 116, 97, 116, 117, 115, 0, 98, 121, 45, 112, 114
    .byte 105, 111, 114, 105, 116, 121, 0, 45, 45, 98, 121, 45, 112, 114, 105, 111
    .byte 114, 105, 116, 121, 0, 98, 121, 45, 116, 121, 112, 101, 0, 45, 45, 98
    .byte 121, 45, 116, 121, 112, 101, 0, 98, 121, 45, 97, 115, 115, 105, 103, 110
    .byte 101, 101, 0, 45, 45, 98, 121, 45, 97, 115, 115, 105, 103, 110, 101, 101
    .byte 0, 98, 121, 45, 108, 97, 98, 101, 108, 0, 45, 45, 98, 121, 45, 108
    .byte 97, 98, 101, 108, 0, 45, 45, 115, 116, 97, 116, 117, 115, 32, 60, 83
    .byte 84, 65, 84, 85, 83, 62, 0, 45, 45, 116, 121, 112, 101, 32, 60, 84
    .byte 89, 80, 69, 83, 62, 0, 45, 45, 97, 115, 115, 105, 103, 110, 101, 101
    .byte 32, 60, 65, 83, 83, 73, 71, 78, 69, 69, 62, 0, 117, 110, 97, 115
    .byte 115, 105, 103, 110, 101, 100, 0, 45, 45, 117, 110, 97, 115, 115, 105, 103
    .byte 110, 101, 100, 0, 105, 110, 99, 108, 117, 100, 101, 45, 99, 108, 111, 115
    .byte 101, 100, 0, 45, 45, 105, 110, 99, 108, 117, 100, 101, 45, 99, 108, 111
    .byte 115, 101, 100, 0, 105, 110, 99, 108, 117, 100, 101, 45, 116, 101, 109, 112
    .byte 108, 97, 116, 101, 115, 0, 45, 45, 105, 110, 99, 108, 117, 100, 101, 45
    .byte 116, 101, 109, 112, 108, 97, 116, 101, 115, 0, 116, 105, 116, 108, 101, 45
    .byte 99, 111, 110, 116, 97, 105, 110, 115, 0, 45, 45, 116, 105, 116, 108, 101
    .byte 45, 99, 111, 110, 116, 97, 105, 110, 115, 32, 60, 84, 73, 84, 76, 69
    .byte 95, 67, 79, 78, 84, 65, 73, 78, 83, 62, 0, 101, 120, 99, 108, 117
    .byte 100, 101, 45, 108, 97, 98, 101, 108, 0, 45, 45, 101, 120, 99, 108, 117
    .byte 100, 101, 45, 108, 97, 98, 101, 108, 32, 60, 76, 65, 66, 69, 76, 62
    .byte 0, 98, 114, 32, 99, 111, 117, 110, 116, 32, 91, 79, 80, 84, 73, 79
    .byte 78, 83, 93, 0, 98, 114, 32, 99, 111, 117, 110, 116, 0, 116, 105, 116
    .byte 108, 101, 0, 45, 45, 116, 105, 116, 108, 101, 32, 60, 84, 73, 84, 76
    .byte 69, 95, 70, 76, 65, 71, 62, 0, 115, 108, 117, 103, 0, 45, 45, 115
    .byte 108, 117, 103, 32, 60, 83, 76, 85, 71, 62, 0, 98, 111, 100, 121, 0
    .byte 100, 101, 115, 99, 114, 105, 112, 116, 105, 111, 110, 0, 45, 45, 100, 101
    .byte 115, 99, 114, 105, 112, 116, 105, 111, 110, 32, 60, 68, 69, 83, 67, 82
    .byte 73, 80, 84, 73, 79, 78, 62, 0, 100, 101, 115, 99, 114, 105, 112, 116
    .byte 105, 111, 110, 45, 102, 105, 108, 101, 0, 45, 45, 100, 101, 115, 99, 114
    .byte 105, 112, 116, 105, 111, 110, 45, 102, 105, 108, 101, 32, 60, 80, 65, 84
    .byte 72, 62, 0, 111, 119, 110, 101, 114, 0, 45, 45, 111, 119, 110, 101, 114
    .byte 32, 60, 79, 87, 78, 69, 82, 62, 0, 108, 97, 98, 101, 108, 115, 0
    .byte 45, 45, 108, 97, 98, 101, 108, 115, 32, 60, 76, 65, 66, 69, 76, 83
    .byte 62, 0, 112, 97, 114, 101, 110, 116, 0, 45, 45, 112, 97, 114, 101, 110
    .byte 116, 32, 60, 80, 65, 82, 69, 78, 84, 62, 0, 100, 101, 112, 115, 0
    .byte 45, 45, 100, 101, 112, 115, 32, 60, 68, 69, 80, 83, 62, 0, 101, 115
    .byte 116, 105, 109, 97, 116, 101, 0, 45, 45, 101, 115, 116, 105, 109, 97, 116
    .byte 101, 32, 60, 69, 83, 84, 73, 77, 65, 84, 69, 62, 0, 100, 117, 101
    .byte 0, 45, 45, 100, 117, 101, 32, 60, 68, 85, 69, 62, 0, 45, 45, 100
    .byte 101, 102, 101, 114, 32, 60, 68, 69, 70, 69, 82, 62, 0, 101, 120, 116
    .byte 101, 114, 110, 97, 108, 45, 114, 101, 102, 0, 45, 45, 101, 120, 116, 101
    .byte 114, 110, 97, 108, 45, 114, 101, 102, 32, 60, 69, 88, 84, 69, 82, 78
    .byte 65, 76, 95, 82, 69, 70, 62, 0, 101, 112, 104, 101, 109, 101, 114, 97
    .byte 108, 0, 45, 45, 101, 112, 104, 101, 109, 101, 114, 97, 108, 0, 97, 99
    .byte 99, 101, 112, 116, 97, 110, 99, 101, 0, 97, 99, 99, 101, 112, 116, 97
    .byte 110, 99, 101, 45, 99, 114, 105, 116, 101, 114, 105, 97, 0, 45, 45, 97
    .byte 99, 99, 101, 112, 116, 97, 110, 99, 101, 45, 99, 114, 105, 116, 101, 114
    .byte 105, 97, 32, 60, 65, 67, 67, 69, 80, 84, 65, 78, 67, 69, 95, 67
    .byte 82, 73, 84, 69, 82, 73, 65, 62, 0, 112, 114, 101, 114, 101, 113, 117
    .byte 105, 115, 105, 116, 101, 115, 0, 45, 45, 112, 114, 101, 114, 101, 113, 117
    .byte 105, 115, 105, 116, 101, 115, 32, 60, 80, 82, 69, 82, 69, 81, 85, 73
    .byte 83, 73, 84, 69, 83, 62, 0, 97, 103, 101, 110, 116, 45, 99, 111, 110
    .byte 116, 101, 120, 116, 0, 45, 45, 97, 103, 101, 110, 116, 45, 99, 111, 110
    .byte 116, 101, 120, 116, 32, 60, 65, 71, 69, 78, 84, 95, 67, 79, 78, 84
    .byte 69, 88, 84, 62, 0, 115, 105, 108, 101, 110, 116, 0, 45, 45, 115, 105
    .byte 108, 101, 110, 116, 0, 102, 105, 108, 101, 0, 45, 45, 102, 105, 108, 101
    .byte 32, 60, 70, 73, 76, 69, 62, 0, 91, 84, 73, 84, 76, 69, 93, 0
    .byte 98, 114, 32, 99, 114, 101, 97, 116, 101, 32, 91, 79, 80, 84, 73, 79
    .byte 78, 83, 93, 32, 91, 84, 73, 84, 76, 69, 93, 0, 98, 114, 32, 99
    .byte 114, 101, 97, 116, 101, 0, 117, 110, 116, 105, 108, 0, 45, 45, 117, 110
    .byte 116, 105, 108, 32, 60, 85, 78, 84, 73, 76, 62, 0, 98, 114, 32, 100
    .byte 101, 102, 101, 114, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 91
    .byte 73, 68, 83, 93, 46, 46, 46, 0, 98, 114, 32, 100, 101, 102, 101, 114
    .byte 0, 102, 114, 111, 109, 45, 102, 105, 108, 101, 0, 45, 45, 102, 114, 111
    .byte 109, 45, 102, 105, 108, 101, 32, 60, 70, 82, 79, 77, 95, 70, 73, 76
    .byte 69, 62, 0, 99, 97, 115, 99, 97, 100, 101, 0, 45, 45, 99, 97, 115
    .byte 99, 97, 100, 101, 0, 104, 97, 114, 100, 0, 45, 45, 104, 97, 114, 100
    .byte 0, 98, 114, 32, 100, 101, 108, 101, 116, 101, 32, 91, 79, 80, 84, 73
    .byte 79, 78, 83, 93, 32, 91, 73, 68, 83, 93, 46, 46, 46, 0, 98, 114
    .byte 32, 100, 101, 108, 101, 116, 101, 0, 105, 109, 112, 111, 114, 116, 0, 114
    .byte 109, 0, 116, 114, 101, 101, 0, 99, 121, 99, 108, 101, 115, 0, 98, 114
    .byte 32, 100, 101, 112, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 60
    .byte 67, 79, 77, 77, 65, 78, 68, 62, 0, 98, 114, 32, 100, 101, 112, 0
    .byte 104, 101, 97, 108, 116, 104, 0, 108, 115, 0, 117, 110, 100, 111, 0, 109
    .byte 105, 103, 114, 97, 116, 101, 45, 115, 99, 104, 101, 109, 97, 0, 101, 120
    .byte 112, 108, 97, 105, 110, 0, 102, 105, 120, 0, 114, 101, 112, 97, 105, 114
    .byte 0, 45, 45, 114, 101, 112, 97, 105, 114, 0, 114, 101, 112, 97, 105, 114
    .byte 45, 105, 110, 100, 101, 120, 101, 115, 0, 45, 45, 114, 101, 112, 97, 105
    .byte 114, 45, 105, 110, 100, 101, 120, 101, 115, 0, 97, 108, 108, 111, 119, 45
    .byte 114, 101, 112, 101, 97, 116, 101, 100, 45, 114, 101, 112, 97, 105, 114, 0
    .byte 45, 45, 97, 108, 108, 111, 119, 45, 114, 101, 112, 101, 97, 116, 101, 100
    .byte 45, 114, 101, 112, 97, 105, 114, 0, 114, 111, 98, 111, 116, 45, 116, 114
    .byte 105, 97, 103, 101, 0, 45, 45, 114, 111, 98, 111, 116, 45, 116, 114, 105
    .byte 97, 103, 101, 0, 113, 117, 105, 99, 107, 0, 45, 45, 113, 117, 105, 99
    .byte 107, 0, 103, 105, 116, 45, 114, 117, 110, 116, 105, 109, 101, 45, 102, 105
    .byte 108, 101, 115, 0, 45, 45, 103, 105, 116, 45, 114, 117, 110, 116, 105, 109
    .byte 101, 45, 102, 105, 108, 101, 115, 0, 111, 110, 108, 121, 0, 45, 45, 111
    .byte 110, 108, 121, 32, 60, 79, 78, 76, 89, 62, 46, 46, 46, 0, 115, 107
    .byte 105, 112, 0, 45, 45, 115, 107, 105, 112, 32, 60, 83, 75, 73, 80, 62
    .byte 46, 46, 46, 0, 117, 110, 115, 97, 102, 101, 45, 97, 117, 116, 111, 45
    .byte 102, 105, 120, 0, 45, 45, 117, 110, 115, 97, 102, 101, 45, 97, 117, 116
    .byte 111, 45, 102, 105, 120, 0, 115, 101, 108, 102, 116, 101, 115, 116, 0, 45
    .byte 45, 115, 101, 108, 102, 116, 101, 115, 116, 0, 115, 101, 108, 102, 116, 101
    .byte 115, 116, 45, 100, 105, 114, 0, 45, 45, 115, 101, 108, 102, 116, 101, 115
    .byte 116, 45, 100, 105, 114, 32, 60, 68, 73, 82, 62, 0, 107, 101, 101, 112
    .byte 0, 45, 45, 107, 101, 101, 112, 0, 98, 117, 110, 100, 108, 101, 0, 45
    .byte 45, 98, 117, 110, 100, 108, 101, 32, 60, 79, 85, 84, 46, 116, 97, 114
    .byte 46, 103, 122, 62, 0, 105, 110, 99, 108, 117, 100, 101, 45, 100, 98, 0
    .byte 45, 45, 105, 110, 99, 108, 117, 100, 101, 45, 100, 98, 0, 105, 110, 99
    .byte 108, 117, 100, 101, 45, 106, 115, 111, 110, 108, 0, 45, 45, 105, 110, 99
    .byte 108, 117, 100, 101, 45, 106, 115, 111, 110, 108, 0, 98, 117, 110, 100, 108
    .byte 101, 45, 101, 118, 101, 110, 116, 115, 0, 45, 45, 98, 117, 110, 100, 108
    .byte 101, 45, 101, 118, 101, 110, 116, 115, 32, 60, 78, 62, 0, 98, 114, 32
    .byte 100, 111, 99, 116, 111, 114, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93
    .byte 32, 91, 67, 79, 77, 77, 65, 78, 68, 93, 0, 98, 114, 32, 100, 111
    .byte 99, 116, 111, 114, 0, 99, 108, 111, 115, 101, 45, 101, 108, 105, 103, 105
    .byte 98, 108, 101, 0, 98, 114, 32, 101, 112, 105, 99, 32, 91, 79, 80, 84
    .byte 73, 79, 78, 83, 93, 32, 60, 67, 79, 77, 77, 65, 78, 68, 62, 0
    .byte 98, 114, 32, 101, 112, 105, 99, 0, 114, 101, 112, 111, 114, 116, 0, 98
    .byte 114, 32, 103, 97, 116, 101, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93
    .byte 32, 60, 67, 79, 77, 77, 65, 78, 68, 62, 0, 98, 114, 32, 103, 97
    .byte 116, 101, 0, 97, 108, 108, 0, 45, 45, 97, 108, 108, 0, 100, 101, 112
    .byte 101, 110, 100, 101, 110, 99, 105, 101, 115, 0, 45, 45, 100, 101, 112, 101
    .byte 110, 100, 101, 110, 99, 105, 101, 115, 0, 99, 111, 109, 112, 97, 99, 116
    .byte 0, 45, 45, 99, 111, 109, 112, 97, 99, 116, 0, 100, 111, 116, 0, 45
    .byte 45, 100, 111, 116, 0, 91, 73, 83, 83, 85, 69, 93, 0, 98, 114, 32
    .byte 103, 114, 97, 112, 104, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32
    .byte 91, 73, 83, 83, 85, 69, 93, 0, 98, 114, 32, 103, 114, 97, 112, 104
    .byte 0, 100, 105, 102, 102, 0, 114, 101, 115, 116, 111, 114, 101, 0, 112, 114
    .byte 117, 110, 101, 0, 98, 114, 32, 104, 105, 115, 116, 111, 114, 121, 32, 91
    .byte 79, 80, 84, 73, 79, 78, 83, 93, 32, 91, 67, 79, 77, 77, 65, 78
    .byte 68, 93, 0, 98, 114, 32, 104, 105, 115, 116, 111, 114, 121, 0, 45, 45
    .byte 115, 99, 104, 101, 109, 97, 0, 112, 114, 111, 106, 101, 99, 116, 105, 111
    .byte 110, 115, 0, 45, 45, 112, 114, 111, 106, 101, 99, 116, 105, 111, 110, 115
    .byte 0, 119, 104, 97, 116, 115, 45, 110, 101, 119, 0, 45, 45, 119, 104, 97
    .byte 116, 115, 45, 110, 101, 119, 0, 116, 104, 97, 110, 107, 115, 0, 45, 45
    .byte 116, 104, 97, 110, 107, 115, 0, 98, 114, 32, 105, 110, 102, 111, 32, 91
    .byte 79, 80, 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 105, 110, 102, 111
    .byte 0, 112, 114, 101, 102, 105, 120, 0, 45, 45, 112, 114, 101, 102, 105, 120
    .byte 32, 60, 80, 82, 69, 70, 73, 88, 62, 0, 98, 97, 99, 107, 101, 110
    .byte 100, 0, 45, 45, 98, 97, 99, 107, 101, 110, 100, 32, 60, 66, 65, 67
    .byte 75, 69, 78, 68, 62, 0, 98, 114, 32, 105, 110, 105, 116, 32, 91, 79
    .byte 80, 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 105, 110, 105, 116, 0
    .byte 108, 105, 115, 116, 45, 97, 108, 108, 0, 114, 101, 110, 97, 109, 101, 0
    .byte 98, 114, 32, 108, 97, 98, 101, 108, 32, 91, 79, 80, 84, 73, 79, 78
    .byte 83, 93, 32, 60, 67, 79, 77, 77, 65, 78, 68, 62, 0, 98, 114, 32
    .byte 108, 97, 98, 101, 108, 0, 98, 114, 32, 108, 105, 110, 116, 32, 91, 79
    .byte 80, 84, 73, 79, 78, 83, 93, 32, 91, 73, 68, 83, 93, 46, 46, 46
    .byte 0, 98, 114, 32, 108, 105, 110, 116, 0, 105, 100, 0, 45, 45, 105, 100
    .byte 32, 60, 73, 68, 62, 0, 108, 97, 98, 101, 108, 45, 97, 110, 121, 0
    .byte 45, 45, 108, 97, 98, 101, 108, 45, 97, 110, 121, 32, 60, 76, 65, 66
    .byte 69, 76, 95, 65, 78, 89, 62, 0, 112, 114, 105, 111, 114, 105, 116, 121
    .byte 45, 109, 105, 110, 0, 45, 45, 112, 114, 105, 111, 114, 105, 116, 121, 45
    .byte 109, 105, 110, 32, 60, 80, 82, 73, 79, 82, 73, 84, 89, 95, 77, 73
    .byte 78, 62, 0, 112, 114, 105, 111, 114, 105, 116, 121, 45, 109, 97, 120, 0
    .byte 45, 45, 112, 114, 105, 111, 114, 105, 116, 121, 45, 109, 97, 120, 32, 60
    .byte 80, 82, 73, 79, 82, 73, 84, 89, 95, 77, 65, 88, 62, 0, 100, 101
    .byte 115, 99, 45, 99, 111, 110, 116, 97, 105, 110, 115, 0, 45, 45, 100, 101
    .byte 115, 99, 45, 99, 111, 110, 116, 97, 105, 110, 115, 32, 60, 68, 69, 83
    .byte 67, 95, 67, 79, 78, 84, 65, 73, 78, 83, 62, 0, 110, 111, 116, 101
    .byte 115, 45, 99, 111, 110, 116, 97, 105, 110, 115, 0, 45, 45, 110, 111, 116
    .byte 101, 115, 45, 99, 111, 110, 116, 97, 105, 110, 115, 32, 60, 78, 79, 84
    .byte 69, 83, 95, 67, 79, 78, 84, 65, 73, 78, 83, 62, 0, 111, 102, 102
    .byte 115, 101, 116, 0, 45, 45, 111, 102, 102, 115, 101, 116, 32, 60, 79, 70
    .byte 70, 83, 69, 84, 62, 0, 115, 111, 114, 116, 0, 45, 45, 115, 111, 114
    .byte 116, 32, 60, 83, 79, 82, 84, 62, 0, 114, 101, 118, 101, 114, 115, 101
    .byte 0, 45, 45, 114, 101, 118, 101, 114, 115, 101, 0, 100, 101, 102, 101, 114
    .byte 114, 101, 100, 0, 45, 45, 100, 101, 102, 101, 114, 114, 101, 100, 0, 111
    .byte 118, 101, 114, 100, 117, 101, 0, 45, 45, 111, 118, 101, 114, 100, 117, 101
    .byte 0, 108, 111, 110, 103, 0, 45, 45, 108, 111, 110, 103, 0, 112, 114, 101
    .byte 116, 116, 121, 0, 45, 45, 112, 114, 101, 116, 116, 121, 0, 45, 45, 116
    .byte 114, 101, 101, 0, 99, 115, 118, 0, 102, 105, 101, 108, 100, 115, 0, 45
    .byte 45, 102, 105, 101, 108, 100, 115, 32, 60, 70, 73, 69, 76, 68, 83, 62
    .byte 0, 98, 114, 32, 108, 105, 115, 116, 32, 91, 79, 80, 84, 73, 79, 78
    .byte 83, 93, 0, 98, 114, 32, 108, 105, 115, 116, 0, 100, 101, 116, 97, 105
    .byte 108, 115, 0, 45, 45, 100, 101, 116, 97, 105, 108, 115, 0, 45, 45, 102
    .byte 105, 120, 0, 98, 114, 32, 111, 114, 112, 104, 97, 110, 115, 32, 91, 79
    .byte 80, 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 111, 114, 112, 104, 97
    .byte 110, 115, 0, 91, 84, 73, 84, 76, 69, 93, 46, 46, 46, 0, 98, 114
    .byte 32, 113, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 91, 84, 73
    .byte 84, 76, 69, 93, 46, 46, 46, 0, 98, 114, 32, 113, 0, 115, 97, 118
    .byte 101, 0, 114, 117, 110, 0, 98, 114, 32, 113, 117, 101, 114, 121, 32, 91
    .byte 79, 80, 84, 73, 79, 78, 83, 93, 32, 60, 67, 79, 77, 77, 65, 78
    .byte 68, 62, 0, 98, 114, 32, 113, 117, 101, 114, 121, 0, 45, 45, 97, 115
    .byte 115, 105, 103, 110, 101, 101, 32, 91, 60, 65, 83, 83, 73, 71, 78, 69
    .byte 69, 62, 93, 0, 104, 121, 98, 114, 105, 100, 0, 111, 108, 100, 101, 115
    .byte 116, 0, 105, 110, 99, 108, 117, 100, 101, 45, 100, 101, 102, 101, 114, 114
    .byte 101, 100, 0, 45, 45, 105, 110, 99, 108, 117, 100, 101, 45, 100, 101, 102
    .byte 101, 114, 114, 101, 100, 0, 114, 101, 99, 117, 114, 115, 105, 118, 101, 0
    .byte 45, 45, 114, 101, 99, 117, 114, 115, 105, 118, 101, 0, 45, 45, 101, 112
    .byte 105, 99, 32, 60, 69, 80, 73, 67, 62, 0, 98, 114, 105, 101, 102, 0
    .byte 45, 45, 98, 114, 105, 101, 102, 0, 98, 114, 32, 114, 101, 97, 100, 121
    .byte 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 114, 101
    .byte 97, 100, 121, 0, 98, 114, 32, 114, 101, 111, 112, 101, 110, 32, 91, 79
    .byte 80, 84, 73, 79, 78, 83, 93, 32, 91, 73, 68, 83, 93, 46, 46, 46
    .byte 0, 98, 114, 32, 114, 101, 111, 112, 101, 110, 0, 103, 117, 105, 100, 101
    .byte 0, 98, 114, 32, 114, 111, 98, 111, 116, 45, 100, 111, 99, 115, 32, 91
    .byte 79, 80, 84, 73, 79, 78, 83, 93, 32, 60, 67, 79, 77, 77, 65, 78
    .byte 68, 62, 0, 98, 114, 32, 114, 111, 98, 111, 116, 45, 100, 111, 99, 115
    .byte 0, 99, 97, 110, 100, 105, 100, 97, 116, 101, 45, 108, 105, 109, 105, 116
    .byte 0, 45, 45, 99, 97, 110, 100, 105, 100, 97, 116, 101, 45, 108, 105, 109
    .byte 105, 116, 32, 60, 67, 65, 78, 68, 73, 68, 65, 84, 69, 95, 76, 73
    .byte 77, 73, 84, 62, 0, 115, 116, 97, 108, 101, 45, 99, 108, 97, 105, 109
    .byte 45, 104, 111, 117, 114, 115, 0, 45, 45, 115, 116, 97, 108, 101, 45, 99
    .byte 108, 97, 105, 109, 45, 104, 111, 117, 114, 115, 32, 60, 83, 84, 65, 76
    .byte 69, 95, 67, 76, 65, 73, 77, 95, 72, 79, 85, 82, 83, 62, 0, 98
    .byte 114, 32, 115, 99, 104, 101, 100, 117, 108, 101, 114, 32, 91, 79, 80, 84
    .byte 73, 79, 78, 83, 93, 0, 98, 114, 32, 115, 99, 104, 101, 100, 117, 108
    .byte 101, 114, 0, 91, 84, 65, 82, 71, 69, 84, 93, 0, 105, 115, 115, 117
    .byte 101, 0, 105, 115, 115, 117, 101, 45, 119, 105, 116, 104, 45, 99, 111, 117
    .byte 110, 116, 115, 0, 105, 115, 115, 117, 101, 45, 100, 101, 116, 97, 105, 108
    .byte 115, 0, 114, 101, 97, 100, 121, 45, 105, 115, 115, 117, 101, 0, 115, 116
    .byte 97, 108, 101, 45, 105, 115, 115, 117, 101, 0, 98, 108, 111, 99, 107, 101
    .byte 100, 45, 105, 115, 115, 117, 101, 0, 116, 114, 101, 101, 45, 110, 111, 100
    .byte 101, 0, 115, 116, 97, 116, 105, 115, 116, 105, 99, 115, 0, 99, 111, 111
    .byte 114, 100, 105, 110, 97, 116, 105, 111, 110, 45, 115, 116, 97, 116, 117, 115
    .byte 0, 97, 100, 100, 105, 116, 105, 118, 101, 45, 114, 101, 99, 111, 110, 99
    .byte 105, 108, 105, 97, 116, 105, 111, 110, 0, 101, 114, 114, 111, 114, 0, 99
    .byte 111, 109, 109, 97, 110, 100, 115, 0, 98, 114, 32, 115, 99, 104, 101, 109
    .byte 97, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 91, 84, 65, 82
    .byte 71, 69, 84, 93, 0, 98, 114, 32, 115, 99, 104, 101, 109, 97, 0, 60
    .byte 81, 85, 69, 82, 89, 62, 0, 98, 114, 32, 115, 101, 97, 114, 99, 104
    .byte 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 60, 81, 85, 69, 82
    .byte 89, 62, 0, 98, 114, 32, 115, 101, 97, 114, 99, 104, 0, 110, 111, 45
    .byte 119, 114, 97, 112, 0, 45, 45, 110, 111, 45, 119, 114, 97, 112, 0, 98
    .byte 114, 32, 115, 104, 111, 119, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93
    .byte 32, 91, 73, 68, 83, 93, 46, 46, 46, 0, 98, 114, 32, 115, 104, 111
    .byte 119, 0, 100, 97, 121, 115, 0, 45, 45, 100, 97, 121, 115, 32, 60, 68
    .byte 65, 89, 83, 62, 0, 98, 114, 32, 115, 116, 97, 108, 101, 32, 91, 79
    .byte 80, 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 115, 116, 97, 108, 101
    .byte 0, 97, 99, 116, 105, 118, 105, 116, 121, 0, 45, 45, 97, 99, 116, 105
    .byte 118, 105, 116, 121, 0, 110, 111, 45, 97, 99, 116, 105, 118, 105, 116, 121
    .byte 0, 45, 45, 110, 111, 45, 97, 99, 116, 105, 118, 105, 116, 121, 0, 97
    .byte 99, 116, 105, 118, 105, 116, 121, 45, 104, 111, 117, 114, 115, 0, 45, 45
    .byte 97, 99, 116, 105, 118, 105, 116, 121, 45, 104, 111, 117, 114, 115, 32, 60
    .byte 65, 67, 84, 73, 86, 73, 84, 89, 95, 72, 79, 85, 82, 83, 62, 0
    .byte 98, 114, 32, 115, 116, 97, 116, 115, 32, 91, 79, 80, 84, 73, 79, 78
    .byte 83, 93, 0, 98, 114, 32, 115, 116, 97, 116, 115, 0, 98, 114, 32, 115
    .byte 116, 97, 116, 117, 115, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 0
    .byte 98, 114, 32, 115, 116, 97, 116, 117, 115, 0, 102, 108, 117, 115, 104, 45
    .byte 111, 110, 108, 121, 0, 45, 45, 102, 108, 117, 115, 104, 45, 111, 110, 108
    .byte 121, 0, 105, 109, 112, 111, 114, 116, 45, 111, 110, 108, 121, 0, 45, 45
    .byte 105, 109, 112, 111, 114, 116, 45, 111, 110, 108, 121, 0, 115, 107, 105, 112
    .byte 45, 105, 110, 118, 97, 108, 105, 100, 45, 114, 101, 99, 111, 114, 100, 115
    .byte 0, 45, 45, 115, 107, 105, 112, 45, 105, 110, 118, 97, 108, 105, 100, 45
    .byte 114, 101, 99, 111, 114, 100, 115, 0, 109, 101, 114, 103, 101, 0, 45, 45
    .byte 109, 101, 114, 103, 101, 0, 114, 101, 99, 111, 110, 99, 105, 108, 101, 0
    .byte 45, 45, 114, 101, 99, 111, 110, 99, 105, 108, 101, 0, 45, 45, 115, 116
    .byte 97, 116, 117, 115, 0, 119, 105, 116, 110, 101, 115, 115, 0, 45, 45, 119
    .byte 105, 116, 110, 101, 115, 115, 0, 114, 101, 99, 111, 110, 99, 105, 108, 101
    .byte 45, 97, 100, 100, 105, 116, 105, 118, 101, 0, 45, 45, 114, 101, 99, 111
    .byte 110, 99, 105, 108, 101, 45, 97, 100, 100, 105, 116, 105, 118, 101, 0, 109
    .byte 105, 103, 114, 97, 116, 101, 45, 115, 111, 117, 114, 99, 101, 45, 114, 101
    .byte 112, 111, 45, 112, 97, 116, 104, 0, 45, 45, 109, 105, 103, 114, 97, 116
    .byte 101, 45, 115, 111, 117, 114, 99, 101, 45, 114, 101, 112, 111, 45, 112, 97
    .byte 116, 104, 0, 97, 112, 112, 108, 121, 0, 45, 45, 97, 112, 112, 108, 121
    .byte 0, 101, 120, 112, 101, 99, 116, 45, 112, 108, 97, 110, 45, 115, 104, 97
    .byte 50, 53, 54, 0, 45, 45, 101, 120, 112, 101, 99, 116, 45, 112, 108, 97
    .byte 110, 45, 115, 104, 97, 50, 53, 54, 32, 60, 83, 72, 65, 50, 53, 54
    .byte 62, 0, 114, 101, 115, 111, 108, 118, 101, 45, 115, 111, 117, 114, 99, 101
    .byte 45, 105, 100, 0, 45, 45, 114, 101, 115, 111, 108, 118, 101, 45, 115, 111
    .byte 117, 114, 99, 101, 45, 105, 100, 32, 60, 73, 83, 83, 85, 69, 95, 73
    .byte 68, 62, 0, 119, 105, 116, 110, 101, 115, 115, 45, 99, 104, 117, 110, 107
    .byte 45, 108, 105, 110, 101, 115, 0, 45, 45, 119, 105, 116, 110, 101, 115, 115
    .byte 45, 99, 104, 117, 110, 107, 45, 108, 105, 110, 101, 115, 32, 60, 76, 73
    .byte 78, 69, 83, 62, 0, 119, 105, 116, 110, 101, 115, 115, 45, 112, 97, 114
    .byte 97, 108, 108, 101, 108, 105, 115, 109, 0, 45, 45, 119, 105, 116, 110, 101
    .byte 115, 115, 45, 112, 97, 114, 97, 108, 108, 101, 108, 105, 115, 109, 32, 60
    .byte 87, 79, 82, 75, 69, 82, 83, 62, 0, 101, 120, 112, 111, 114, 116, 45
    .byte 112, 97, 114, 97, 108, 108, 101, 108, 105, 115, 109, 0, 45, 45, 101, 120
    .byte 112, 111, 114, 116, 45, 112, 97, 114, 97, 108, 108, 101, 108, 105, 115, 109
    .byte 32, 60, 87, 79, 82, 75, 69, 82, 83, 62, 0, 102, 111, 114, 99, 101
    .byte 45, 100, 98, 0, 45, 45, 102, 111, 114, 99, 101, 45, 100, 98, 0, 102
    .byte 111, 114, 99, 101, 45, 106, 115, 111, 110, 108, 0, 45, 45, 102, 111, 114
    .byte 99, 101, 45, 106, 115, 111, 110, 108, 0, 97, 108, 108, 111, 119, 45, 101
    .byte 120, 116, 101, 114, 110, 97, 108, 45, 106, 115, 111, 110, 108, 0, 45, 45
    .byte 97, 108, 108, 111, 119, 45, 101, 120, 116, 101, 114, 110, 97, 108, 45, 106
    .byte 115, 111, 110, 108, 0, 109, 97, 110, 105, 102, 101, 115, 116, 0, 45, 45
    .byte 109, 97, 110, 105, 102, 101, 115, 116, 0, 101, 114, 114, 111, 114, 45, 112
    .byte 111, 108, 105, 99, 121, 0, 45, 45, 101, 114, 114, 111, 114, 45, 112, 111
    .byte 108, 105, 99, 121, 32, 60, 69, 82, 82, 79, 82, 95, 80, 79, 76, 73
    .byte 67, 89, 62, 0, 45, 45, 111, 114, 112, 104, 97, 110, 115, 32, 60, 79
    .byte 82, 80, 72, 65, 78, 83, 62, 0, 114, 101, 110, 97, 109, 101, 45, 112
    .byte 114, 101, 102, 105, 120, 0, 45, 45, 114, 101, 110, 97, 109, 101, 45, 112
    .byte 114, 101, 102, 105, 120, 0, 114, 101, 98, 117, 105, 108, 100, 0, 45, 45
    .byte 114, 101, 98, 117, 105, 108, 100, 0, 98, 114, 32, 115, 121, 110, 99, 32
    .byte 91, 79, 80, 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 115, 121, 110
    .byte 99, 0, 98, 114, 32, 117, 110, 100, 101, 102, 101, 114, 32, 91, 79, 80
    .byte 84, 73, 79, 78, 83, 93, 32, 91, 73, 68, 83, 93, 46, 46, 46, 0
    .byte 98, 114, 32, 117, 110, 100, 101, 102, 101, 114, 0, 45, 45, 116, 105, 116
    .byte 108, 101, 32, 60, 84, 73, 84, 76, 69, 62, 0, 100, 101, 115, 105, 103
    .byte 110, 0, 45, 45, 100, 101, 115, 105, 103, 110, 32, 60, 68, 69, 83, 73
    .byte 71, 78, 62, 0, 99, 104, 101, 99, 107, 45, 97, 99, 99, 101, 112, 116
    .byte 97, 110, 99, 101, 0, 45, 45, 99, 104, 101, 99, 107, 45, 97, 99, 99
    .byte 101, 112, 116, 97, 110, 99, 101, 32, 60, 73, 84, 69, 77, 83, 62, 0
    .byte 117, 110, 99, 104, 101, 99, 107, 45, 97, 99, 99, 101, 112, 116, 97, 110
    .byte 99, 101, 0, 45, 45, 117, 110, 99, 104, 101, 99, 107, 45, 97, 99, 99
    .byte 101, 112, 116, 97, 110, 99, 101, 32, 60, 73, 84, 69, 77, 83, 62, 0
    .byte 97, 100, 100, 45, 97, 99, 99, 101, 112, 116, 97, 110, 99, 101, 0, 45
    .byte 45, 97, 100, 100, 45, 97, 99, 99, 101, 112, 116, 97, 110, 99, 101, 32
    .byte 60, 84, 69, 88, 84, 62, 0, 110, 111, 116, 101, 115, 0, 45, 45, 110
    .byte 111, 116, 101, 115, 32, 60, 78, 79, 84, 69, 83, 62, 0, 97, 112, 112
    .byte 101, 110, 100, 45, 110, 111, 116, 101, 115, 0, 45, 45, 97, 112, 112, 101
    .byte 110, 100, 45, 110, 111, 116, 101, 115, 32, 60, 84, 69, 88, 84, 62, 0
    .byte 99, 108, 97, 105, 109, 0, 45, 45, 99, 108, 97, 105, 109, 0, 105, 102
    .byte 45, 117, 110, 99, 104, 97, 110, 103, 101, 100, 0, 45, 45, 105, 102, 45
    .byte 117, 110, 99, 104, 97, 110, 103, 101, 100, 32, 60, 85, 80, 68, 65, 84
    .byte 69, 68, 95, 65, 84, 62, 0, 97, 100, 100, 45, 108, 97, 98, 101, 108
    .byte 0, 45, 45, 97, 100, 100, 45, 108, 97, 98, 101, 108, 32, 60, 65, 68
    .byte 68, 95, 76, 65, 66, 69, 76, 62, 0, 114, 101, 109, 111, 118, 101, 45
    .byte 108, 97, 98, 101, 108, 0, 45, 45, 114, 101, 109, 111, 118, 101, 45, 108
    .byte 97, 98, 101, 108, 32, 60, 82, 69, 77, 79, 86, 69, 95, 76, 65, 66
    .byte 69, 76, 62, 0, 115, 101, 116, 45, 108, 97, 98, 101, 108, 115, 0, 45
    .byte 45, 115, 101, 116, 45, 108, 97, 98, 101, 108, 115, 32, 60, 83, 69, 84
    .byte 95, 76, 65, 66, 69, 76, 83, 62, 0, 115, 111, 117, 114, 99, 101, 45
    .byte 114, 101, 112, 111, 0, 45, 45, 115, 111, 117, 114, 99, 101, 45, 114, 101
    .byte 112, 111, 32, 60, 83, 79, 85, 82, 67, 69, 95, 82, 69, 80, 79, 62
    .byte 0, 115, 111, 117, 114, 99, 101, 45, 114, 101, 112, 111, 45, 112, 97, 116
    .byte 104, 0, 45, 45, 115, 111, 117, 114, 99, 101, 45, 114, 101, 112, 111, 45
    .byte 112, 97, 116, 104, 32, 60, 83, 79, 85, 82, 67, 69, 95, 82, 69, 80
    .byte 79, 95, 80, 65, 84, 72, 62, 0, 98, 114, 32, 117, 112, 100, 97, 116
    .byte 101, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 91, 73, 68, 83
    .byte 93, 46, 46, 46, 0, 98, 114, 32, 117, 112, 100, 97, 116, 101, 0, 114
    .byte 117, 110, 116, 105, 109, 101, 45, 102, 105, 108, 101, 115, 0, 45, 45, 114
    .byte 117, 110, 116, 105, 109, 101, 45, 102, 105, 108, 101, 115, 0, 106, 115, 111
    .byte 110, 108, 0, 45, 45, 106, 115, 111, 110, 108, 32, 60, 80, 65, 84, 72
    .byte 62, 0, 116, 105, 109, 101, 111, 117, 116, 45, 109, 115, 0, 45, 45, 116
    .byte 105, 109, 101, 111, 117, 116, 45, 109, 115, 32, 60, 77, 73, 76, 76, 73
    .byte 83, 69, 67, 79, 78, 68, 83, 62, 0, 98, 114, 32, 118, 99, 115, 45
    .byte 115, 116, 97, 116, 117, 115, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93
    .byte 0, 98, 114, 32, 118, 99, 115, 45, 115, 116, 97, 116, 117, 115, 0, 45
    .byte 45, 118, 101, 114, 115, 105, 111, 110, 32, 60, 86, 69, 82, 83, 73, 79
    .byte 78, 62, 0, 98, 114, 32, 117, 112, 103, 114, 97, 100, 101, 32, 91, 79
    .byte 80, 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 117, 112, 103, 114, 97
    .byte 100, 101, 0, 115, 104, 111, 114, 116, 0, 45, 45, 115, 104, 111, 114, 116
    .byte 0, 98, 114, 32, 118, 101, 114, 115, 105, 111, 110, 32, 91, 79, 80, 84
    .byte 73, 79, 78, 83, 93, 0, 98, 114, 32, 118, 101, 114, 115, 105, 111, 110
    .byte 0, 98, 114, 32, 119, 104, 101, 114, 101, 32, 91, 79, 80, 84, 73, 79
    .byte 78, 83, 93, 0, 98, 114, 32, 119, 104, 101, 114, 101, 0, 107, 105, 110
    .byte 100, 0, 45, 45, 107, 105, 110, 100, 32, 60, 75, 73, 78, 68, 62, 0
    .byte 105, 115, 115, 117, 101, 45, 105, 100, 0, 45, 45, 105, 115, 115, 117, 101
    .byte 45, 105, 100, 32, 60, 73, 83, 83, 85, 69, 95, 73, 68, 62, 0, 112
    .byte 114, 111, 109, 112, 116, 0, 45, 45, 112, 114, 111, 109, 112, 116, 32, 60
    .byte 80, 82, 79, 77, 80, 84, 62, 0, 114, 101, 115, 112, 111, 110, 115, 101
    .byte 0, 45, 45, 114, 101, 115, 112, 111, 110, 115, 101, 32, 60, 82, 69, 83
    .byte 80, 79, 78, 83, 69, 62, 0, 116, 111, 111, 108, 45, 110, 97, 109, 101
    .byte 0, 45, 45, 116, 111, 111, 108, 45, 110, 97, 109, 101, 32, 60, 84, 79
    .byte 79, 76, 95, 78, 65, 77, 69, 62, 0, 101, 120, 105, 116, 45, 99, 111
    .byte 100, 101, 0, 45, 45, 101, 120, 105, 116, 45, 99, 111, 100, 101, 32, 60
    .byte 69, 88, 73, 84, 95, 67, 79, 68, 69, 62, 0, 45, 45, 101, 114, 114
    .byte 111, 114, 32, 60, 69, 82, 82, 79, 82, 62, 0, 115, 116, 100, 105, 110
    .byte 0, 45, 45, 115, 116, 100, 105, 110, 0, 98, 114, 32, 97, 117, 100, 105
    .byte 116, 32, 114, 101, 99, 111, 114, 100, 32, 91, 79, 80, 84, 73, 79, 78
    .byte 83, 93, 0, 98, 114, 32, 97, 117, 100, 105, 116, 32, 114, 101, 99, 111
    .byte 114, 100, 0, 45, 45, 99, 111, 109, 109, 97, 110, 100, 32, 60, 67, 79
    .byte 77, 77, 65, 78, 68, 62, 0, 98, 114, 32, 97, 117, 100, 105, 116, 32
    .byte 99, 111, 111, 114, 100, 105, 110, 97, 116, 105, 111, 110, 32, 91, 79, 80
    .byte 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 97, 117, 100, 105, 116, 32
    .byte 99, 111, 111, 114, 100, 105, 110, 97, 116, 105, 111, 110, 0, 60, 69, 78
    .byte 84, 82, 89, 95, 73, 68, 62, 0, 98, 114, 32, 97, 117, 100, 105, 116
    .byte 32, 108, 97, 98, 101, 108, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93
    .byte 32, 60, 69, 78, 84, 82, 89, 95, 73, 68, 62, 0, 98, 114, 32, 97
    .byte 117, 100, 105, 116, 32, 108, 97, 98, 101, 108, 0, 60, 73, 68, 62, 0
    .byte 98, 114, 32, 97, 117, 100, 105, 116, 32, 108, 111, 103, 32, 91, 79, 80
    .byte 84, 73, 79, 78, 83, 93, 32, 60, 73, 68, 62, 0, 98, 114, 32, 97
    .byte 117, 100, 105, 116, 32, 108, 111, 103, 0, 98, 114, 32, 97, 117, 100, 105
    .byte 116, 32, 115, 117, 109, 109, 97, 114, 121, 32, 91, 79, 80, 84, 73, 79
    .byte 78, 83, 93, 0, 98, 114, 32, 97, 117, 100, 105, 116, 32, 115, 117, 109
    .byte 109, 97, 114, 121, 0, 103, 114, 111, 117, 112, 0, 45, 45, 103, 114, 111
    .byte 117, 112, 32, 60, 71, 82, 79, 85, 80, 62, 0, 112, 114, 111, 118, 105
    .byte 100, 101, 114, 0, 45, 45, 112, 114, 111, 118, 105, 100, 101, 114, 32, 60
    .byte 80, 82, 79, 86, 73, 68, 69, 82, 62, 0, 101, 120, 112, 105, 114, 101
    .byte 115, 0, 45, 45, 101, 120, 112, 105, 114, 101, 115, 32, 60, 87, 72, 69
    .byte 78, 62, 0, 98, 114, 32, 99, 97, 112, 97, 99, 105, 116, 121, 32, 101
    .byte 120, 101, 109, 112, 116, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32
    .byte 45, 45, 112, 114, 111, 118, 105, 100, 101, 114, 32, 60, 80, 82, 79, 86
    .byte 73, 68, 69, 82, 62, 32, 45, 45, 114, 101, 97, 115, 111, 110, 32, 60
    .byte 82, 69, 65, 83, 79, 78, 62, 32, 60, 73, 68, 62, 0, 98, 114, 32
    .byte 99, 97, 112, 97, 99, 105, 116, 121, 32, 101, 120, 101, 109, 112, 116, 0
    .byte 98, 114, 32, 99, 97, 112, 97, 99, 105, 116, 121, 32, 114, 101, 110, 101
    .byte 119, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 45, 45, 112, 114
    .byte 111, 118, 105, 100, 101, 114, 32, 60, 80, 82, 79, 86, 73, 68, 69, 82
    .byte 62, 32, 60, 73, 68, 62, 0, 98, 114, 32, 99, 97, 112, 97, 99, 105
    .byte 116, 121, 32, 114, 101, 110, 101, 119, 0, 98, 114, 32, 99, 97, 112, 97
    .byte 99, 105, 116, 121, 32, 114, 101, 118, 111, 107, 101, 32, 91, 79, 80, 84
    .byte 73, 79, 78, 83, 93, 32, 45, 45, 112, 114, 111, 118, 105, 100, 101, 114
    .byte 32, 60, 80, 82, 79, 86, 73, 68, 69, 82, 62, 32, 60, 73, 68, 62
    .byte 0, 98, 114, 32, 99, 97, 112, 97, 99, 105, 116, 121, 32, 114, 101, 118
    .byte 111, 107, 101, 0, 45, 45, 104, 105, 115, 116, 111, 114, 121, 0, 98, 114
    .byte 32, 99, 97, 112, 97, 99, 105, 116, 121, 32, 101, 120, 101, 109, 112, 116
    .byte 105, 111, 110, 115, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 91
    .byte 73, 68, 93, 0, 98, 114, 32, 99, 97, 112, 97, 99, 105, 116, 121, 32
    .byte 101, 120, 101, 109, 112, 116, 105, 111, 110, 115, 0, 97, 117, 116, 104, 111
    .byte 114, 0, 45, 45, 97, 117, 116, 104, 111, 114, 32, 60, 65, 85, 84, 72
    .byte 79, 82, 62, 0, 99, 111, 110, 116, 101, 110, 116, 0, 109, 101, 115, 115
    .byte 97, 103, 101, 0, 45, 45, 109, 101, 115, 115, 97, 103, 101, 32, 60, 77
    .byte 69, 83, 83, 65, 71, 69, 62, 0, 91, 84, 69, 88, 84, 93, 46, 46
    .byte 46, 0, 98, 114, 32, 99, 111, 109, 109, 101, 110, 116, 115, 32, 97, 100
    .byte 100, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 60, 73, 68, 62
    .byte 32, 91, 84, 69, 88, 84, 93, 46, 46, 46, 0, 98, 114, 32, 99, 111
    .byte 109, 109, 101, 110, 116, 115, 32, 97, 100, 100, 0, 98, 114, 32, 99, 111
    .byte 109, 109, 101, 110, 116, 115, 32, 108, 105, 115, 116, 32, 91, 79, 80, 84
    .byte 73, 79, 78, 83, 93, 32, 60, 73, 68, 62, 0, 98, 114, 32, 99, 111
    .byte 109, 109, 101, 110, 116, 115, 32, 108, 105, 115, 116, 0, 112, 114, 111, 106
    .byte 101, 99, 116, 0, 45, 45, 112, 114, 111, 106, 101, 99, 116, 0, 117, 115
    .byte 101, 114, 0, 45, 45, 117, 115, 101, 114, 0, 98, 114, 32, 99, 111, 110
    .byte 102, 105, 103, 32, 108, 105, 115, 116, 32, 91, 79, 80, 84, 73, 79, 78
    .byte 83, 93, 0, 98, 114, 32, 99, 111, 110, 102, 105, 103, 32, 108, 105, 115
    .byte 116, 0, 60, 75, 69, 89, 62, 0, 98, 114, 32, 99, 111, 110, 102, 105
    .byte 103, 32, 103, 101, 116, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32
    .byte 60, 75, 69, 89, 62, 0, 98, 114, 32, 99, 111, 110, 102, 105, 103, 32
    .byte 103, 101, 116, 0, 98, 114, 32, 99, 111, 110, 102, 105, 103, 32, 115, 99
    .byte 104, 101, 109, 97, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 0, 98
    .byte 114, 32, 99, 111, 110, 102, 105, 103, 32, 115, 99, 104, 101, 109, 97, 0
    .byte 91, 75, 86, 93, 46, 46, 46, 0, 98, 114, 32, 99, 111, 110, 102, 105
    .byte 103, 32, 115, 101, 116, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32
    .byte 91, 75, 86, 93, 46, 46, 46, 0, 98, 114, 32, 99, 111, 110, 102, 105
    .byte 103, 32, 115, 101, 116, 0, 98, 114, 32, 99, 111, 110, 102, 105, 103, 32
    .byte 100, 101, 108, 101, 116, 101, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93
    .byte 32, 60, 75, 69, 89, 62, 0, 98, 114, 32, 99, 111, 110, 102, 105, 103
    .byte 32, 100, 101, 108, 101, 116, 101, 0, 98, 114, 32, 99, 111, 110, 102, 105
    .byte 103, 32, 101, 100, 105, 116, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93
    .byte 0, 98, 114, 32, 99, 111, 110, 102, 105, 103, 32, 101, 100, 105, 116, 0
    .byte 98, 114, 32, 99, 111, 110, 102, 105, 103, 32, 112, 97, 116, 104, 32, 91
    .byte 79, 80, 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 99, 111, 110, 102
    .byte 105, 103, 32, 112, 97, 116, 104, 0, 115, 119, 97, 114, 109, 45, 97, 103
    .byte 101, 110, 116, 0, 104, 117, 109, 97, 110, 0, 117, 110, 107, 110, 111, 119
    .byte 110, 0, 111, 119, 110, 101, 114, 45, 107, 105, 110, 100, 0, 45, 45, 111
    .byte 119, 110, 101, 114, 45, 107, 105, 110, 100, 32, 60, 79, 87, 78, 69, 82
    .byte 95, 75, 73, 78, 68, 62, 0, 45, 45, 99, 111, 109, 109, 101, 110, 116
    .byte 115, 32, 60, 67, 79, 77, 77, 69, 78, 84, 83, 62, 0, 114, 101, 115
    .byte 101, 114, 118, 97, 116, 105, 111, 110, 115, 0, 45, 45, 114, 101, 115, 101
    .byte 114, 118, 97, 116, 105, 111, 110, 115, 32, 60, 82, 69, 83, 69, 82, 86
    .byte 65, 84, 73, 79, 78, 83, 62, 0, 45, 45, 97, 103, 101, 110, 116, 115
    .byte 32, 60, 65, 71, 69, 78, 84, 83, 62, 0, 98, 114, 32, 99, 111, 111
    .byte 114, 100, 105, 110, 97, 116, 105, 111, 110, 32, 115, 116, 97, 116, 117, 115
    .byte 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 99, 111
    .byte 111, 114, 100, 105, 110, 97, 116, 105, 111, 110, 32, 115, 116, 97, 116, 117
    .byte 115, 0, 45, 45, 116, 121, 112, 101, 32, 60, 68, 69, 80, 95, 84, 89
    .byte 80, 69, 62, 0, 109, 101, 116, 97, 100, 97, 116, 97, 0, 45, 45, 109
    .byte 101, 116, 97, 100, 97, 116, 97, 32, 60, 77, 69, 84, 65, 68, 65, 84
    .byte 65, 62, 0, 60, 73, 83, 83, 85, 69, 62, 0, 60, 68, 69, 80, 69
    .byte 78, 68, 83, 95, 79, 78, 62, 0, 98, 114, 32, 100, 101, 112, 32, 97
    .byte 100, 100, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 60, 73, 83
    .byte 83, 85, 69, 62, 32, 60, 68, 69, 80, 69, 78, 68, 83, 95, 79, 78
    .byte 62, 0, 98, 114, 32, 100, 101, 112, 32, 97, 100, 100, 0, 60, 80, 65
    .byte 84, 72, 62, 0, 98, 114, 32, 100, 101, 112, 32, 105, 109, 112, 111, 114
    .byte 116, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 60, 80, 65, 84
    .byte 72, 62, 0, 98, 114, 32, 100, 101, 112, 32, 105, 109, 112, 111, 114, 116
    .byte 0, 98, 114, 32, 100, 101, 112, 32, 114, 101, 109, 111, 118, 101, 32, 91
    .byte 79, 80, 84, 73, 79, 78, 83, 93, 32, 60, 73, 83, 83, 85, 69, 62
    .byte 32, 60, 68, 69, 80, 69, 78, 68, 83, 95, 79, 78, 62, 0, 98, 114
    .byte 32, 100, 101, 112, 32, 114, 101, 109, 111, 118, 101, 0, 100, 111, 119, 110
    .byte 0, 117, 112, 0, 98, 111, 116, 104, 0, 100, 105, 114, 101, 99, 116, 105
    .byte 111, 110, 0, 45, 45, 100, 105, 114, 101, 99, 116, 105, 111, 110, 32, 60
    .byte 68, 73, 82, 69, 67, 84, 73, 79, 78, 62, 0, 98, 114, 32, 100, 101
    .byte 112, 32, 108, 105, 115, 116, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93
    .byte 32, 60, 73, 83, 83, 85, 69, 62, 0, 98, 114, 32, 100, 101, 112, 32
    .byte 108, 105, 115, 116, 0, 109, 97, 120, 45, 100, 101, 112, 116, 104, 0, 45
    .byte 45, 109, 97, 120, 45, 100, 101, 112, 116, 104, 32, 60, 77, 65, 88, 95
    .byte 68, 69, 80, 84, 72, 62, 0, 98, 114, 32, 100, 101, 112, 32, 116, 114
    .byte 101, 101, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 60, 73, 83
    .byte 83, 85, 69, 62, 0, 98, 114, 32, 100, 101, 112, 32, 116, 114, 101, 101
    .byte 0, 98, 108, 111, 99, 107, 105, 110, 103, 45, 111, 110, 108, 121, 0, 45
    .byte 45, 98, 108, 111, 99, 107, 105, 110, 103, 45, 111, 110, 108, 121, 0, 98
    .byte 114, 32, 100, 101, 112, 32, 99, 121, 99, 108, 101, 115, 32, 91, 79, 80
    .byte 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 100, 101, 112, 32, 99, 121
    .byte 99, 108, 101, 115, 0, 98, 114, 32, 100, 111, 99, 116, 111, 114, 32, 99
    .byte 97, 112, 97, 98, 105, 108, 105, 116, 105, 101, 115, 32, 91, 79, 80, 84
    .byte 73, 79, 78, 83, 93, 0, 98, 114, 32, 100, 111, 99, 116, 111, 114, 32
    .byte 99, 97, 112, 97, 98, 105, 108, 105, 116, 105, 101, 115, 0, 98, 114, 32
    .byte 100, 111, 99, 116, 111, 114, 32, 114, 111, 98, 111, 116, 45, 100, 111, 99
    .byte 115, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 100
    .byte 111, 99, 116, 111, 114, 32, 114, 111, 98, 111, 116, 45, 100, 111, 99, 115
    .byte 0, 98, 114, 32, 100, 111, 99, 116, 111, 114, 32, 104, 101, 97, 108, 116
    .byte 104, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 100
    .byte 111, 99, 116, 111, 114, 32, 104, 101, 97, 108, 116, 104, 0, 98, 114, 32
    .byte 100, 111, 99, 116, 111, 114, 32, 108, 115, 32, 91, 79, 80, 84, 73, 79
    .byte 78, 83, 93, 0, 98, 114, 32, 100, 111, 99, 116, 111, 114, 32, 108, 115
    .byte 0, 60, 82, 85, 78, 95, 73, 68, 62, 0, 98, 114, 32, 100, 111, 99
    .byte 116, 111, 114, 32, 117, 110, 100, 111, 32, 91, 79, 80, 84, 73, 79, 78
    .byte 83, 93, 32, 60, 82, 85, 78, 95, 73, 68, 62, 0, 98, 114, 32, 100
    .byte 111, 99, 116, 111, 114, 32, 117, 110, 100, 111, 0, 114, 101, 99, 111, 118
    .byte 101, 114, 0, 112, 108, 97, 110, 0, 104, 101, 97, 108, 0, 98, 114, 32
    .byte 100, 111, 99, 116, 111, 114, 32, 109, 105, 103, 114, 97, 116, 101, 45, 115
    .byte 99, 104, 101, 109, 97, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32
    .byte 60, 67, 79, 77, 77, 65, 78, 68, 62, 0, 98, 114, 32, 100, 111, 99
    .byte 116, 111, 114, 32, 109, 105, 103, 114, 97, 116, 101, 45, 115, 99, 104, 101
    .byte 109, 97, 0, 45, 45, 108, 105, 115, 116, 0, 91, 70, 73, 78, 68, 73
    .byte 78, 71, 95, 73, 68, 93, 0, 98, 114, 32, 100, 111, 99, 116, 111, 114
    .byte 32, 101, 120, 112, 108, 97, 105, 110, 32, 91, 79, 80, 84, 73, 79, 78
    .byte 83, 93, 32, 91, 70, 73, 78, 68, 73, 78, 71, 95, 73, 68, 93, 0
    .byte 98, 114, 32, 100, 111, 99, 116, 111, 114, 32, 101, 120, 112, 108, 97, 105
    .byte 110, 0, 101, 108, 105, 103, 105, 98, 108, 101, 45, 111, 110, 108, 121, 0
    .byte 45, 45, 101, 108, 105, 103, 105, 98, 108, 101, 45, 111, 110, 108, 121, 0
    .byte 98, 114, 32, 101, 112, 105, 99, 32, 115, 116, 97, 116, 117, 115, 32, 91
    .byte 79, 80, 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 101, 112, 105, 99
    .byte 32, 115, 116, 97, 116, 117, 115, 0, 98, 114, 32, 101, 112, 105, 99, 32
    .byte 99, 108, 111, 115, 101, 45, 101, 108, 105, 103, 105, 98, 108, 101, 32, 91
    .byte 79, 80, 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 101, 112, 105, 99
    .byte 32, 99, 108, 111, 115, 101, 45, 101, 108, 105, 103, 105, 98, 108, 101, 0
    .byte 45, 45, 103, 97, 116, 101, 32, 60, 71, 65, 84, 69, 62, 0, 112, 97
    .byte 115, 115, 0, 102, 97, 105, 108, 0, 116, 111, 0, 45, 45, 116, 111, 32
    .byte 60, 83, 84, 65, 84, 85, 83, 62, 0, 110, 111, 116, 101, 0, 45, 45
    .byte 110, 111, 116, 101, 32, 60, 78, 79, 84, 69, 62, 0, 98, 114, 32, 103
    .byte 97, 116, 101, 32, 114, 101, 112, 111, 114, 116, 32, 91, 79, 80, 84, 73
    .byte 79, 78, 83, 93, 32, 45, 45, 103, 97, 116, 101, 32, 60, 71, 65, 84
    .byte 69, 62, 32, 45, 45, 112, 114, 111, 118, 105, 100, 101, 114, 32, 60, 80
    .byte 82, 79, 86, 73, 68, 69, 82, 62, 32, 45, 45, 115, 116, 97, 116, 117
    .byte 115, 32, 60, 83, 84, 65, 84, 85, 83, 62, 32, 60, 73, 68, 62, 0
    .byte 98, 114, 32, 103, 97, 116, 101, 32, 114, 101, 112, 111, 114, 116, 0, 98
    .byte 114, 32, 103, 97, 116, 101, 32, 108, 105, 115, 116, 32, 91, 79, 80, 84
    .byte 73, 79, 78, 83, 93, 32, 60, 73, 68, 62, 0, 98, 114, 32, 103, 97
    .byte 116, 101, 32, 108, 105, 115, 116, 0, 98, 114, 32, 104, 105, 115, 116, 111
    .byte 114, 121, 32, 108, 105, 115, 116, 32, 91, 79, 80, 84, 73, 79, 78, 83
    .byte 93, 0, 98, 114, 32, 104, 105, 115, 116, 111, 114, 121, 32, 108, 105, 115
    .byte 116, 0, 60, 70, 73, 76, 69, 62, 0, 98, 114, 32, 104, 105, 115, 116
    .byte 111, 114, 121, 32, 100, 105, 102, 102, 32, 91, 79, 80, 84, 73, 79, 78
    .byte 83, 93, 32, 60, 70, 73, 76, 69, 62, 0, 98, 114, 32, 104, 105, 115
    .byte 116, 111, 114, 121, 32, 100, 105, 102, 102, 0, 98, 114, 32, 104, 105, 115
    .byte 116, 111, 114, 121, 32, 114, 101, 115, 116, 111, 114, 101, 32, 91, 79, 80
    .byte 84, 73, 79, 78, 83, 93, 32, 60, 70, 73, 76, 69, 62, 0, 98, 114
    .byte 32, 104, 105, 115, 116, 111, 114, 121, 32, 114, 101, 115, 116, 111, 114, 101
    .byte 0, 45, 45, 107, 101, 101, 112, 32, 60, 75, 69, 69, 80, 62, 0, 111
    .byte 108, 100, 101, 114, 45, 116, 104, 97, 110, 0, 45, 45, 111, 108, 100, 101
    .byte 114, 45, 116, 104, 97, 110, 32, 60, 79, 76, 68, 69, 82, 95, 84, 72
    .byte 65, 78, 62, 0, 109, 97, 120, 45, 98, 121, 116, 101, 115, 0, 45, 45
    .byte 109, 97, 120, 45, 98, 121, 116, 101, 115, 32, 60, 66, 89, 84, 69, 83
    .byte 62, 0, 98, 114, 32, 104, 105, 115, 116, 111, 114, 121, 32, 112, 114, 117
    .byte 110, 101, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 0, 98, 114, 32
    .byte 104, 105, 115, 116, 111, 114, 121, 32, 112, 114, 117, 110, 101, 0, 91, 73
    .byte 83, 83, 85, 69, 83, 93, 46, 46, 46, 0, 98, 114, 32, 108, 97, 98
    .byte 101, 108, 32, 97, 100, 100, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93
    .byte 32, 91, 73, 83, 83, 85, 69, 83, 93, 46, 46, 46, 0, 98, 114, 32
    .byte 108, 97, 98, 101, 108, 32, 97, 100, 100, 0, 98, 114, 32, 108, 97, 98
    .byte 101, 108, 32, 114, 101, 109, 111, 118, 101, 32, 91, 79, 80, 84, 73, 79
    .byte 78, 83, 93, 32, 91, 73, 83, 83, 85, 69, 83, 93, 46, 46, 46, 0
    .byte 98, 114, 32, 108, 97, 98, 101, 108, 32, 114, 101, 109, 111, 118, 101, 0
    .byte 98, 114, 32, 108, 97, 98, 101, 108, 32, 108, 105, 115, 116, 32, 91, 79
    .byte 80, 84, 73, 79, 78, 83, 93, 32, 91, 73, 83, 83, 85, 69, 93, 0
    .byte 98, 114, 32, 108, 97, 98, 101, 108, 32, 108, 105, 115, 116, 0, 98, 114
    .byte 32, 108, 97, 98, 101, 108, 32, 108, 105, 115, 116, 45, 97, 108, 108, 32
    .byte 91, 79, 80, 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 108, 97, 98
    .byte 101, 108, 32, 108, 105, 115, 116, 45, 97, 108, 108, 0, 60, 79, 76, 68
    .byte 95, 78, 65, 77, 69, 62, 0, 60, 78, 69, 87, 95, 78, 65, 77, 69
    .byte 62, 0, 98, 114, 32, 108, 97, 98, 101, 108, 32, 114, 101, 110, 97, 109
    .byte 101, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 60, 79, 76, 68
    .byte 95, 78, 65, 77, 69, 62, 32, 60, 78, 69, 87, 95, 78, 65, 77, 69
    .byte 62, 0, 98, 114, 32, 108, 97, 98, 101, 108, 32, 114, 101, 110, 97, 109
    .byte 101, 0, 60, 78, 65, 77, 69, 62, 0, 98, 114, 32, 113, 117, 101, 114
    .byte 121, 32, 115, 97, 118, 101, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93
    .byte 32, 60, 78, 65, 77, 69, 62, 0, 98, 114, 32, 113, 117, 101, 114, 121
    .byte 32, 115, 97, 118, 101, 0, 98, 114, 32, 113, 117, 101, 114, 121, 32, 114
    .byte 117, 110, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 60, 78, 65
    .byte 77, 69, 62, 0, 98, 114, 32, 113, 117, 101, 114, 121, 32, 114, 117, 110
    .byte 0, 98, 114, 32, 113, 117, 101, 114, 121, 32, 108, 105, 115, 116, 32, 91
    .byte 79, 80, 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 113, 117, 101, 114
    .byte 121, 32, 108, 105, 115, 116, 0, 98, 114, 32, 113, 117, 101, 114, 121, 32
    .byte 100, 101, 108, 101, 116, 101, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93
    .byte 32, 60, 78, 65, 77, 69, 62, 0, 98, 114, 32, 113, 117, 101, 114, 121
    .byte 32, 100, 101, 108, 101, 116, 101, 0, 98, 114, 32, 114, 111, 98, 111, 116
    .byte 45, 100, 111, 99, 115, 32, 103, 117, 105, 100, 101, 32, 91, 79, 80, 84
    .byte 73, 79, 78, 83, 93, 0, 98, 114, 32, 114, 111, 98, 111, 116, 45, 100
    .byte 111, 99, 115, 32, 103, 117, 105, 100, 101, 0, 98, 114, 32, 100, 111, 99
    .byte 116, 111, 114, 32, 109, 105, 103, 114, 97, 116, 101, 45, 115, 99, 104, 101
    .byte 109, 97, 32, 114, 101, 99, 111, 118, 101, 114, 32, 91, 79, 80, 84, 73
    .byte 79, 78, 83, 93, 0, 98, 114, 32, 100, 111, 99, 116, 111, 114, 32, 109
    .byte 105, 103, 114, 97, 116, 101, 45, 115, 99, 104, 101, 109, 97, 32, 114, 101
    .byte 99, 111, 118, 101, 114, 0, 98, 114, 32, 100, 111, 99, 116, 111, 114, 32
    .byte 109, 105, 103, 114, 97, 116, 101, 45, 115, 99, 104, 101, 109, 97, 32, 112
    .byte 108, 97, 110, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 0, 98, 114
    .byte 32, 100, 111, 99, 116, 111, 114, 32, 109, 105, 103, 114, 97, 116, 101, 45
    .byte 115, 99, 104, 101, 109, 97, 32, 112, 108, 97, 110, 0, 112, 108, 97, 110
    .byte 45, 116, 111, 107, 101, 110, 0, 45, 45, 112, 108, 97, 110, 45, 116, 111
    .byte 107, 101, 110, 32, 60, 80, 76, 65, 78, 95, 84, 79, 75, 69, 78, 62
    .byte 0, 98, 114, 32, 100, 111, 99, 116, 111, 114, 32, 109, 105, 103, 114, 97
    .byte 116, 101, 45, 115, 99, 104, 101, 109, 97, 32, 97, 112, 112, 108, 121, 32
    .byte 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 45, 45, 112, 108, 97, 110
    .byte 45, 116, 111, 107, 101, 110, 32, 60, 80, 76, 65, 78, 95, 84, 79, 75
    .byte 69, 78, 62, 0, 98, 114, 32, 100, 111, 99, 116, 111, 114, 32, 109, 105
    .byte 103, 114, 97, 116, 101, 45, 115, 99, 104, 101, 109, 97, 32, 97, 112, 112
    .byte 108, 121, 0, 98, 114, 32, 100, 111, 99, 116, 111, 114, 32, 109, 105, 103
    .byte 114, 97, 116, 101, 45, 115, 99, 104, 101, 109, 97, 32, 117, 110, 100, 111
    .byte 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 60, 82, 85, 78, 95
    .byte 73, 68, 62, 0, 98, 114, 32, 100, 111, 99, 116, 111, 114, 32, 109, 105
    .byte 103, 114, 97, 116, 101, 45, 115, 99, 104, 101, 109, 97, 32, 117, 110, 100
    .byte 111, 0, 100, 105, 115, 99, 97, 114, 100, 45, 100, 98, 45, 111, 110, 108
    .byte 121, 0, 45, 45, 100, 105, 115, 99, 97, 114, 100, 45, 100, 98, 45, 111
    .byte 110, 108, 121, 0, 98, 114, 32, 100, 111, 99, 116, 111, 114, 32, 109, 105
    .byte 103, 114, 97, 116, 101, 45, 115, 99, 104, 101, 109, 97, 32, 104, 101, 97
    .byte 108, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 0, 98, 114, 32, 100
    .byte 111, 99, 116, 111, 114, 32, 109, 105, 103, 114, 97, 116, 101, 45, 115, 99
    .byte 104, 101, 109, 97, 32, 104, 101, 97, 108, 0, 98, 114, 32, 104, 101, 108
    .byte 112, 32, 91, 67, 79, 77, 77, 65, 78, 68, 93, 46, 46, 46, 0, 98
    .byte 114, 32, 97, 117, 100, 105, 116, 32, 104, 101, 108, 112, 32, 91, 67, 79
    .byte 77, 77, 65, 78, 68, 93, 46, 46, 46, 0, 98, 114, 32, 99, 97, 112
    .byte 97, 99, 105, 116, 121, 32, 104, 101, 108, 112, 32, 91, 67, 79, 77, 77
    .byte 65, 78, 68, 93, 46, 46, 46, 0, 98, 114, 32, 99, 111, 109, 109, 101
    .byte 110, 116, 115, 32, 104, 101, 108, 112, 32, 91, 67, 79, 77, 77, 65, 78
    .byte 68, 93, 46, 46, 46, 0, 98, 114, 32, 99, 111, 110, 102, 105, 103, 32
    .byte 104, 101, 108, 112, 32, 91, 67, 79, 77, 77, 65, 78, 68, 93, 46, 46
    .byte 46, 0, 98, 114, 32, 99, 111, 111, 114, 100, 105, 110, 97, 116, 105, 111
    .byte 110, 32, 104, 101, 108, 112, 32, 91, 67, 79, 77, 77, 65, 78, 68, 93
    .byte 46, 46, 46, 0, 98, 114, 32, 100, 101, 112, 32, 104, 101, 108, 112, 32
    .byte 91, 67, 79, 77, 77, 65, 78, 68, 93, 46, 46, 46, 0, 98, 114, 32
    .byte 100, 111, 99, 116, 111, 114, 32, 104, 101, 108, 112, 32, 91, 67, 79, 77
    .byte 77, 65, 78, 68, 93, 46, 46, 46, 0, 98, 114, 32, 100, 111, 99, 116
    .byte 111, 114, 32, 109, 105, 103, 114, 97, 116, 101, 45, 115, 99, 104, 101, 109
    .byte 97, 32, 104, 101, 108, 112, 32, 91, 67, 79, 77, 77, 65, 78, 68, 93
    .byte 46, 46, 46, 0, 98, 114, 32, 101, 112, 105, 99, 32, 104, 101, 108, 112
    .byte 32, 91, 67, 79, 77, 77, 65, 78, 68, 93, 46, 46, 46, 0, 98, 114
    .byte 32, 103, 97, 116, 101, 32, 104, 101, 108, 112, 32, 91, 67, 79, 77, 77
    .byte 65, 78, 68, 93, 46, 46, 46, 0, 98, 114, 32, 104, 105, 115, 116, 111
    .byte 114, 121, 32, 104, 101, 108, 112, 32, 91, 67, 79, 77, 77, 65, 78, 68
    .byte 93, 46, 46, 46, 0, 98, 114, 32, 108, 97, 98, 101, 108, 32, 104, 101
    .byte 108, 112, 32, 91, 67, 79, 77, 77, 65, 78, 68, 93, 46, 46, 46, 0
    .byte 98, 114, 32, 113, 117, 101, 114, 121, 32, 104, 101, 108, 112, 32, 91, 67
    .byte 79, 77, 77, 65, 78, 68, 93, 46, 46, 46, 0, 98, 114, 32, 114, 111
    .byte 98, 111, 116, 45, 100, 111, 99, 115, 32, 104, 101, 108, 112, 32, 91, 67
    .byte 79, 77, 77, 65, 78, 68, 93, 46, 46, 46, 0
.endm

.macro LINE_ERRHELP_POOL
    .byte 65, 103, 101, 110, 116, 45, 102, 105, 114, 115, 116, 32, 105, 115, 115, 117
    .byte 101, 32, 116, 114, 97, 99, 107, 101, 114, 32, 40, 83, 81, 76, 105, 116
    .byte 101, 32, 43, 32, 74, 83, 79, 78, 76, 41, 10, 10, 85, 115, 97, 103
    .byte 101, 58, 32, 98, 114, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32
    .byte 60, 67, 79, 77, 77, 65, 78, 68, 62, 10, 10, 67, 111, 109, 109, 97
    .byte 110, 100, 115, 58, 10, 32, 32, 97, 103, 101, 110, 116, 115, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 77, 97, 110, 97, 103, 101, 32, 65, 71, 69, 78
    .byte 84, 83, 46, 109, 100, 32, 119, 111, 114, 107, 102, 108, 111, 119, 32, 105
    .byte 110, 115, 116, 114, 117, 99, 116, 105, 111, 110, 115, 10, 32, 32, 97, 117
    .byte 100, 105, 116, 32, 32, 32, 32, 32, 32, 32, 32, 32, 82, 101, 99, 111
    .byte 114, 100, 32, 97, 110, 100, 32, 108, 97, 98, 101, 108, 32, 97, 103, 101
    .byte 110, 116, 32, 105, 110, 116, 101, 114, 97, 99, 116, 105, 111, 110, 115, 32
    .byte 40, 97, 112, 112, 101, 110, 100, 45, 111, 110, 108, 121, 32, 74, 83, 79
    .byte 78, 76, 41, 10, 32, 32, 98, 108, 111, 99, 107, 101, 100, 32, 32, 32
    .byte 32, 32, 32, 32, 76, 105, 115, 116, 32, 98, 108, 111, 99, 107, 101, 100
    .byte 32, 105, 115, 115, 117, 101, 115, 10, 32, 32, 99, 97, 112, 97, 98, 105
    .byte 108, 105, 116, 105, 101, 115, 32, 32, 68, 101, 115, 99, 114, 105, 98, 101
    .byte 32, 98, 114, 39, 115, 32, 109, 97, 99, 104, 105, 110, 101, 45, 114, 101
    .byte 97, 100, 97, 98, 108, 101, 32, 99, 111, 110, 116, 114, 97, 99, 116, 115
    .byte 32, 97, 110, 100, 32, 115, 97, 102, 101, 116, 121, 32, 103, 117, 97, 114
    .byte 97, 110, 116, 101, 101, 115, 10, 32, 32, 99, 97, 112, 97, 99, 105, 116
    .byte 121, 32, 32, 32, 32, 32, 32, 87, 111, 114, 107, 102, 108, 111, 119, 32
    .byte 99, 97, 112, 97, 99, 105, 116, 121, 32, 109, 97, 110, 97, 103, 101, 109
    .byte 101, 110, 116, 58, 32, 97, 117, 100, 105, 116, 101, 100, 32, 105, 115, 115
    .byte 117, 101, 45, 115, 112, 101, 99, 105, 102, 105, 99, 32, 101, 120, 101, 109
    .byte 112, 116, 105, 111, 110, 115, 32, 40, 71, 105, 116, 72, 117, 98, 32, 35
    .byte 51, 56, 52, 41, 10, 32, 32, 99, 104, 97, 110, 103, 101, 108, 111, 103
    .byte 32, 32, 32, 32, 32, 71, 101, 110, 101, 114, 97, 116, 101, 32, 99, 104
    .byte 97, 110, 103, 101, 108, 111, 103, 32, 102, 114, 111, 109, 32, 99, 108, 111
    .byte 115, 101, 100, 32, 105, 115, 115, 117, 101, 115, 10, 32, 32, 99, 108, 111
    .byte 115, 101, 32, 32, 32, 32, 32, 32, 32, 32, 32, 67, 108, 111, 115, 101
    .byte 32, 97, 110, 32, 105, 115, 115, 117, 101, 10, 32, 32, 99, 111, 109, 109
    .byte 101, 110, 116, 115, 32, 32, 32, 32, 32, 32, 77, 97, 110, 97, 103, 101
    .byte 32, 99, 111, 109, 109, 101, 110, 116, 115, 10, 32, 32, 99, 111, 109, 112
    .byte 108, 101, 116, 105, 111, 110, 115, 32, 32, 32, 71, 101, 110, 101, 114, 97
    .byte 116, 101, 32, 115, 104, 101, 108, 108, 32, 99, 111, 109, 112, 108, 101, 116
    .byte 105, 111, 110, 115, 10, 32, 32, 99, 111, 110, 102, 105, 103, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 67, 111, 110, 102, 105, 103, 117, 114, 97, 116, 105
    .byte 111, 110, 32, 109, 97, 110, 97, 103, 101, 109, 101, 110, 116, 10, 32, 32
    .byte 99, 111, 111, 114, 100, 105, 110, 97, 116, 105, 111, 110, 32, 32, 68, 105
    .byte 97, 103, 110, 111, 115, 101, 32, 115, 119, 97, 114, 109, 32, 99, 111, 111
    .byte 114, 100, 105, 110, 97, 116, 105, 111, 110, 32, 115, 116, 97, 116, 101, 32
    .byte 119, 105, 116, 104, 111, 117, 116, 32, 109, 117, 116, 97, 116, 105, 110, 103
    .byte 32, 99, 108, 97, 105, 109, 115, 10, 32, 32, 99, 111, 117, 110, 116, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 67, 111, 117, 110, 116, 32, 105, 115
    .byte 115, 117, 101, 115, 32, 119, 105, 116, 104, 32, 111, 112, 116, 105, 111, 110
    .byte 97, 108, 32, 103, 114, 111, 117, 112, 105, 110, 103, 10, 32, 32, 99, 114
    .byte 101, 97, 116, 101, 32, 32, 32, 32, 32, 32, 32, 32, 67, 114, 101, 97
    .byte 116, 101, 32, 97, 32, 110, 101, 119, 32, 105, 115, 115, 117, 101, 10, 32
    .byte 32, 100, 101, 102, 101, 114, 32, 32, 32, 32, 32, 32, 32, 32, 32, 68
    .byte 101, 102, 101, 114, 32, 105, 115, 115, 117, 101, 115, 32, 40, 115, 99, 104
    .byte 101, 100, 117, 108, 101, 32, 102, 111, 114, 32, 108, 97, 116, 101, 114, 41
    .byte 10, 32, 32, 100, 101, 108, 101, 116, 101, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 68, 101, 108, 101, 116, 101, 32, 97, 110, 32, 105, 115, 115, 117, 101
    .byte 32, 40, 99, 114, 101, 97, 116, 101, 115, 32, 116, 111, 109, 98, 115, 116
    .byte 111, 110, 101, 41, 10, 32, 32, 100, 101, 112, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 77, 97, 110, 97, 103, 101, 32, 100, 101, 112, 101
    .byte 110, 100, 101, 110, 99, 105, 101, 115, 10, 32, 32, 100, 111, 99, 116, 111
    .byte 114, 32, 32, 32, 32, 32, 32, 32, 32, 82, 117, 110, 32, 100, 105, 97
    .byte 103, 110, 111, 115, 116, 105, 99, 115, 32, 97, 110, 100, 32, 111, 112, 116
    .byte 105, 111, 110, 97, 108, 108, 121, 32, 114, 101, 112, 97, 105, 114, 32, 105
    .byte 115, 115, 117, 101, 115, 10, 32, 32, 101, 112, 105, 99, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 69, 112, 105, 99, 32, 109, 97, 110, 97, 103
    .byte 101, 109, 101, 110, 116, 32, 99, 111, 109, 109, 97, 110, 100, 115, 10, 32
    .byte 32, 103, 97, 116, 101, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 87
    .byte 111, 114, 107, 102, 108, 111, 119, 32, 103, 97, 116, 101, 32, 101, 110, 103
    .byte 105, 110, 101, 58, 32, 114, 101, 99, 111, 114, 100, 32, 97, 110, 100, 32
    .byte 105, 110, 115, 112, 101, 99, 116, 32, 103, 97, 116, 101, 32, 114, 101, 115
    .byte 117, 108, 116, 115, 32, 40, 105, 115, 115, 117, 101, 32, 35, 51, 49, 50
    .byte 41, 10, 32, 32, 103, 114, 97, 112, 104, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 86, 105, 115, 117, 97, 108, 105, 122, 101, 32, 116, 104, 101, 32
    .byte 100, 101, 112, 101, 110, 100, 101, 110, 116, 115, 32, 103, 114, 97, 112, 104
    .byte 58, 32, 119, 104, 97, 116, 32, 97, 110, 32, 105, 115, 115, 117, 101, 32
    .byte 117, 110, 98, 108, 111, 99, 107, 115, 10, 32, 32, 104, 105, 115, 116, 111
    .byte 114, 121, 32, 32, 32, 32, 32, 32, 32, 77, 97, 110, 97, 103, 101, 32
    .byte 108, 111, 99, 97, 108, 32, 104, 105, 115, 116, 111, 114, 121, 32, 98, 97
    .byte 99, 107, 117, 112, 115, 10, 32, 32, 105, 110, 102, 111, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 83, 104, 111, 119, 32, 100, 105, 97, 103, 110
    .byte 111, 115, 116, 105, 99, 32, 109, 101, 116, 97, 100, 97, 116, 97, 32, 97
    .byte 98, 111, 117, 116, 32, 116, 104, 101, 32, 119, 111, 114, 107, 115, 112, 97
    .byte 99, 101, 10, 32, 32, 105, 110, 105, 116, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 73, 110, 105, 116, 105, 97, 108, 105, 122, 101, 32, 97, 32
    .byte 98, 101, 97, 100, 115, 32, 119, 111, 114, 107, 115, 112, 97, 99, 101, 10
    .byte 32, 32, 108, 97, 98, 101, 108, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 77, 97, 110, 97, 103, 101, 32, 108, 97, 98, 101, 108, 115, 10, 32, 32
    .byte 108, 105, 110, 116, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 67, 104
    .byte 101, 99, 107, 32, 105, 115, 115, 117, 101, 115, 32, 102, 111, 114, 32, 109
    .byte 105, 115, 115, 105, 110, 103, 32, 116, 101, 109, 112, 108, 97, 116, 101, 32
    .byte 115, 101, 99, 116, 105, 111, 110, 115, 10, 32, 32, 108, 105, 115, 116, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 76, 105, 115, 116, 32, 105, 115
    .byte 115, 117, 101, 115, 10, 32, 32, 111, 114, 112, 104, 97, 110, 115, 32, 32
    .byte 32, 32, 32, 32, 32, 76, 105, 115, 116, 32, 111, 114, 112, 104, 97, 110
    .byte 32, 105, 115, 115, 117, 101, 115, 32, 40, 114, 101, 102, 101, 114, 101, 110
    .byte 99, 101, 100, 32, 105, 110, 32, 99, 111, 109, 109, 105, 116, 115, 32, 98
    .byte 117, 116, 32, 111, 112, 101, 110, 41, 10, 32, 32, 113, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 81, 117, 105, 99, 107, 32, 99
    .byte 97, 112, 116, 117, 114, 101, 32, 40, 99, 114, 101, 97, 116, 101, 32, 105
    .byte 115, 115, 117, 101, 44, 32, 112, 114, 105, 110, 116, 32, 73, 68, 32, 111
    .byte 110, 108, 121, 41, 10, 32, 32, 113, 117, 101, 114, 121, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 77, 97, 110, 97, 103, 101, 32, 115, 97, 118, 101
    .byte 100, 32, 113, 117, 101, 114, 105, 101, 115, 10, 32, 32, 114, 101, 97, 100
    .byte 121, 32, 32, 32, 32, 32, 32, 32, 32, 32, 76, 105, 115, 116, 32, 114
    .byte 101, 97, 100, 121, 32, 105, 115, 115, 117, 101, 115, 32, 40, 111, 112, 101
    .byte 110, 44, 32, 117, 110, 98, 108, 111, 99, 107, 101, 100, 44, 32, 110, 111
    .byte 116, 32, 100, 101, 102, 101, 114, 114, 101, 100, 41, 10, 32, 32, 114, 101
    .byte 111, 112, 101, 110, 32, 32, 32, 32, 32, 32, 32, 32, 82, 101, 111, 112
    .byte 101, 110, 32, 97, 110, 32, 105, 115, 115, 117, 101, 10, 32, 32, 114, 111
    .byte 98, 111, 116, 45, 100, 111, 99, 115, 32, 32, 32, 32, 80, 114, 105, 110
    .byte 116, 32, 99, 111, 110, 99, 105, 115, 101, 32, 105, 110, 45, 116, 111, 111
    .byte 108, 32, 100, 111, 99, 115, 32, 102, 111, 114, 32, 97, 117, 116, 111, 109
    .byte 97, 116, 105, 111, 110, 32, 97, 103, 101, 110, 116, 115, 10, 32, 32, 115
    .byte 99, 104, 101, 100, 117, 108, 101, 114, 32, 32, 32, 32, 32, 82, 97, 110
    .byte 107, 32, 114, 101, 97, 100, 121, 32, 119, 111, 114, 107, 32, 102, 111, 114
    .byte 32, 97, 103, 101, 110, 116, 32, 115, 119, 97, 114, 109, 115, 32, 119, 105
    .byte 116, 104, 32, 101, 120, 112, 108, 97, 105, 110, 97, 98, 108, 101, 32, 101
    .byte 118, 105, 100, 101, 110, 99, 101, 10, 32, 32, 115, 99, 104, 101, 109, 97
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 69, 109, 105, 116, 32, 74, 83, 79
    .byte 78, 32, 83, 99, 104, 101, 109, 97, 115, 32, 97, 110, 100, 32, 112, 101
    .byte 114, 45, 99, 111, 109, 109, 97, 110, 100, 32, 111, 117, 116, 112, 117, 116
    .byte 32, 101, 110, 118, 101, 108, 111, 112, 101, 32, 115, 104, 97, 112, 101, 115
    .byte 32, 40, 102, 111, 114, 32, 97, 103, 101, 110, 116, 47, 116, 111, 111, 108
    .byte 105, 110, 103, 32, 105, 110, 116, 101, 103, 114, 97, 116, 105, 111, 110, 41
    .byte 10, 32, 32, 115, 101, 97, 114, 99, 104, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 83, 101, 97, 114, 99, 104, 32, 105, 115, 115, 117, 101, 115, 32, 40
    .byte 109, 97, 116, 99, 104, 101, 115, 32, 116, 105, 116, 108, 101, 44, 32, 100
    .byte 101, 115, 99, 114, 105, 112, 116, 105, 111, 110, 44, 32, 105, 100, 44, 32
    .byte 97, 110, 100, 32, 99, 111, 109, 109, 101, 110, 116, 32, 116, 101, 120, 116
    .byte 41, 10, 32, 32, 115, 104, 111, 119, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 83, 104, 111, 119, 32, 105, 115, 115, 117, 101, 32, 100, 101, 116
    .byte 97, 105, 108, 115, 10, 32, 32, 115, 116, 97, 108, 101, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 76, 105, 115, 116, 32, 115, 116, 97, 108, 101, 32
    .byte 105, 115, 115, 117, 101, 115, 10, 32, 32, 115, 116, 97, 116, 115, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 83, 104, 111, 119, 32, 112, 114, 111, 106
    .byte 101, 99, 116, 32, 115, 116, 97, 116, 105, 115, 116, 105, 99, 115, 10, 32
    .byte 32, 115, 116, 97, 116, 117, 115, 32, 32, 32, 32, 32, 32, 32, 32, 65
    .byte 108, 105, 97, 115, 32, 102, 111, 114, 32, 115, 116, 97, 116, 115, 10, 32
    .byte 32, 115, 121, 110, 99, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 83
    .byte 121, 110, 99, 32, 100, 97, 116, 97, 98, 97, 115, 101, 32, 119, 105, 116
    .byte 104, 32, 74, 83, 79, 78, 76, 32, 102, 105, 108, 101, 32, 40, 101, 120
    .byte 112, 111, 114, 116, 32, 111, 114, 32, 105, 109, 112, 111, 114, 116, 41, 10
    .byte 32, 32, 117, 110, 100, 101, 102, 101, 114, 32, 32, 32, 32, 32, 32, 32
    .byte 85, 110, 100, 101, 102, 101, 114, 32, 105, 115, 115, 117, 101, 115, 32, 40
    .byte 109, 97, 107, 101, 32, 114, 101, 97, 100, 121, 32, 97, 103, 97, 105, 110
    .byte 41, 10, 32, 32, 117, 112, 100, 97, 116, 101, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 85, 112, 100, 97, 116, 101, 32, 97, 110, 32, 105, 115, 115, 117
    .byte 101, 10, 32, 32, 118, 99, 115, 45, 115, 116, 97, 116, 117, 115, 32, 32
    .byte 32, 32, 69, 120, 112, 108, 105, 99, 105, 116, 108, 121, 32, 105, 110, 115
    .byte 112, 101, 99, 116, 32, 71, 105, 116, 32, 118, 105, 115, 105, 98, 105, 108
    .byte 105, 116, 121, 32, 102, 111, 114, 32, 74, 83, 79, 78, 76, 32, 111, 114
    .byte 32, 108, 111, 99, 97, 108, 32, 114, 117, 110, 116, 105, 109, 101, 32, 102
    .byte 105, 108, 101, 115, 10, 32, 32, 117, 112, 103, 114, 97, 100, 101, 32, 32
    .byte 32, 32, 32, 32, 32, 85, 112, 103, 114, 97, 100, 101, 32, 98, 114, 32
    .byte 116, 111, 32, 116, 104, 101, 32, 108, 97, 116, 101, 115, 116, 32, 118, 101
    .byte 114, 115, 105, 111, 110, 10, 32, 32, 118, 101, 114, 115, 105, 111, 110, 32
    .byte 32, 32, 32, 32, 32, 32, 83, 104, 111, 119, 32, 118, 101, 114, 115, 105
    .byte 111, 110, 32, 105, 110, 102, 111, 114, 109, 97, 116, 105, 111, 110, 10, 32
    .byte 32, 119, 104, 101, 114, 101, 32, 32, 32, 32, 32, 32, 32, 32, 32, 83
    .byte 104, 111, 119, 32, 116, 104, 101, 32, 97, 99, 116, 105, 118, 101, 32, 46
    .byte 98, 101, 97, 100, 115, 32, 100, 105, 114, 101, 99, 116, 111, 114, 121, 10
    .byte 32, 32, 104, 101, 108, 112, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 80, 114, 105, 110, 116, 32, 116, 104, 105, 115, 32, 109, 101, 115, 115, 97
    .byte 103, 101, 32, 111, 114, 32, 116, 104, 101, 32, 104, 101, 108, 112, 32, 111
    .byte 102, 32, 116, 104, 101, 32, 103, 105, 118, 101, 110, 32, 115, 117, 98, 99
    .byte 111, 109, 109, 97, 110, 100, 40, 115, 41, 10, 10, 79, 112, 116, 105, 111
    .byte 110, 115, 58, 10, 32, 32, 32, 32, 32, 32, 45, 45, 100, 98, 32, 60
    .byte 68, 66, 62, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 68, 97, 116, 97, 98, 97, 115
    .byte 101, 32, 112, 97, 116, 104, 32, 40, 97, 117, 116, 111, 45, 100, 105, 115
    .byte 99, 111, 118, 101, 114, 32, 46, 98, 101, 97, 100, 115, 47, 42, 46, 100
    .byte 98, 32, 105, 102, 32, 110, 111, 116, 32, 115, 101, 116, 59, 32, 101, 110
    .byte 118, 58, 32, 66, 69, 65, 68, 83, 95, 68, 66, 41, 10, 32, 32, 32
    .byte 32, 32, 32, 45, 45, 97, 99, 116, 111, 114, 32, 60, 65, 67, 84, 79
    .byte 82, 62, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 65, 99, 116, 111, 114, 32, 110, 97, 109, 101, 32, 102, 111, 114
    .byte 32, 97, 117, 100, 105, 116, 32, 116, 114, 97, 105, 108, 10, 32, 32, 32
    .byte 32, 32, 32, 45, 45, 106, 115, 111, 110, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 79, 117, 116, 112, 117, 116, 32, 97, 115, 32, 74, 83, 79, 78
    .byte 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 100, 97, 101, 109
    .byte 111, 110, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 70, 111, 114, 99, 101, 32, 100, 105, 114, 101
    .byte 99, 116, 32, 109, 111, 100, 101, 32, 40, 110, 111, 32, 100, 97, 101, 109
    .byte 111, 110, 41, 32, 45, 32, 101, 102, 102, 101, 99, 116, 105, 118, 101, 108
    .byte 121, 32, 110, 111, 45, 111, 112, 32, 105, 110, 32, 98, 114, 32, 118, 49
    .byte 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 97, 117, 116, 111
    .byte 45, 102, 108, 117, 115, 104, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 83, 107, 105, 112, 32, 97, 117, 116, 111, 32
    .byte 74, 83, 79, 78, 76, 32, 101, 120, 112, 111, 114, 116, 10, 32, 32, 32
    .byte 32, 32, 32, 45, 45, 110, 111, 45, 97, 117, 116, 111, 45, 105, 109, 112
    .byte 111, 114, 116, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 83, 107, 105, 112, 32, 97, 117, 116, 111, 32, 105, 109, 112, 111
    .byte 114, 116, 32, 99, 104, 101, 99, 107, 10, 32, 32, 32, 32, 32, 32, 45
    .byte 45, 97, 108, 108, 111, 119, 45, 115, 116, 97, 108, 101, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 65, 108
    .byte 108, 111, 119, 32, 115, 116, 97, 108, 101, 32, 68, 66, 32, 40, 98, 121
    .byte 112, 97, 115, 115, 32, 102, 114, 101, 115, 104, 110, 101, 115, 115, 32, 99
    .byte 104, 101, 99, 107, 32, 119, 97, 114, 110, 105, 110, 103, 41, 10, 32, 32
    .byte 32, 32, 32, 32, 45, 45, 108, 111, 99, 107, 45, 116, 105, 109, 101, 111
    .byte 117, 116, 32, 60, 76, 79, 67, 75, 95, 84, 73, 77, 69, 79, 85, 84
    .byte 62, 32, 32, 96, 83, 81, 76, 105, 116, 101, 96, 32, 98, 117, 115, 121
    .byte 47, 119, 114, 105, 116, 101, 45, 108, 111, 99, 107, 32, 116, 105, 109, 101
    .byte 111, 117, 116, 32, 105, 110, 32, 109, 115, 10, 32, 32, 32, 32, 32, 32
    .byte 45, 45, 110, 111, 45, 100, 98, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 74
    .byte 83, 79, 78, 76, 45, 111, 110, 108, 121, 32, 109, 111, 100, 101, 32, 40
    .byte 110, 111, 32, 68, 66, 32, 99, 111, 110, 110, 101, 99, 116, 105, 111, 110
    .byte 41, 10, 32, 32, 45, 118, 44, 32, 45, 45, 118, 101, 114, 98, 111, 115
    .byte 101, 46, 46, 46, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 73, 110, 99, 114, 101, 97, 115, 101, 32
    .byte 108, 111, 103, 103, 105, 110, 103, 32, 118, 101, 114, 98, 111, 115, 105, 116
    .byte 121, 32, 40, 45, 118, 44, 32, 45, 118, 118, 41, 10, 32, 32, 45, 113
    .byte 44, 32, 45, 45, 113, 117, 105, 101, 116, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 81, 117, 105, 101, 116, 32, 109, 111, 100, 101, 32, 40, 110, 111, 32
    .byte 111, 117, 116, 112, 117, 116, 32, 101, 120, 99, 101, 112, 116, 32, 101, 114
    .byte 114, 111, 114, 115, 41, 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111
    .byte 45, 99, 111, 108, 111, 114, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 68, 105, 115, 97, 98
    .byte 108, 101, 32, 99, 111, 108, 111, 114, 101, 100, 32, 111, 117, 116, 112, 117
    .byte 116, 10, 32, 32, 45, 104, 44, 32, 45, 45, 104, 101, 108, 112, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 80, 114, 105, 110, 116, 32, 104, 101, 108
    .byte 112, 10, 32, 32, 45, 86, 44, 32, 45, 45, 118, 101, 114, 115, 105, 111
    .byte 110, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 80, 114, 105, 110, 116, 32, 118, 101, 114
    .byte 115, 105, 111, 110, 10, 82, 101, 99, 111, 114, 100, 32, 97, 110, 100, 32
    .byte 108, 97, 98, 101, 108, 32, 97, 103, 101, 110, 116, 32, 105, 110, 116, 101
    .byte 114, 97, 99, 116, 105, 111, 110, 115, 32, 40, 97, 112, 112, 101, 110, 100
    .byte 45, 111, 110, 108, 121, 32, 74, 83, 79, 78, 76, 41, 10, 10, 85, 115
    .byte 97, 103, 101, 58, 32, 98, 114, 32, 97, 117, 100, 105, 116, 32, 91, 79
    .byte 80, 84, 73, 79, 78, 83, 93, 32, 60, 67, 79, 77, 77, 65, 78, 68
    .byte 62, 10, 10, 67, 111, 109, 109, 97, 110, 100, 115, 58, 10, 32, 32, 114
    .byte 101, 99, 111, 114, 100, 32, 32, 32, 32, 32, 32, 32, 32, 65, 112, 112
    .byte 101, 110, 100, 32, 97, 110, 32, 97, 117, 100, 105, 116, 32, 105, 110, 116
    .byte 101, 114, 97, 99, 116, 105, 111, 110, 32, 101, 110, 116, 114, 121, 10, 32
    .byte 32, 99, 111, 111, 114, 100, 105, 110, 97, 116, 105, 111, 110, 32, 32, 82
    .byte 101, 99, 111, 114, 100, 32, 99, 111, 111, 114, 100, 105, 110, 97, 116, 105
    .byte 111, 110, 32, 115, 116, 97, 116, 117, 115, 32, 114, 111, 119, 115, 32, 97
    .byte 115, 32, 98, 111, 117, 110, 100, 101, 100, 32, 97, 117, 100, 105, 116, 32
    .byte 105, 110, 116, 101, 114, 97, 99, 116, 105, 111, 110, 115, 10, 32, 32, 108
    .byte 97, 98, 101, 108, 32, 32, 32, 32, 32, 32, 32, 32, 32, 65, 112, 112
    .byte 101, 110, 100, 32, 97, 32, 108, 97, 98, 101, 108, 32, 101, 110, 116, 114
    .byte 121, 32, 114, 101, 102, 101, 114, 101, 110, 99, 105, 110, 103, 32, 97, 110
    .byte 32, 101, 120, 105, 115, 116, 105, 110, 103, 32, 105, 110, 116, 101, 114, 97
    .byte 99, 116, 105, 111, 110, 10, 32, 32, 108, 111, 103, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 86, 105, 101, 119, 32, 97, 117, 100, 105, 116
    .byte 32, 108, 111, 103, 32, 102, 111, 114, 32, 97, 110, 32, 105, 115, 115, 117
    .byte 101, 10, 32, 32, 115, 117, 109, 109, 97, 114, 121, 32, 32, 32, 32, 32
    .byte 32, 32, 86, 105, 101, 119, 32, 97, 117, 100, 105, 116, 32, 115, 117, 109
    .byte 109, 97, 114, 121, 10, 32, 32, 104, 101, 108, 112, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 80, 114, 105, 110, 116, 32, 116, 104, 105, 115, 32
    .byte 109, 101, 115, 115, 97, 103, 101, 32, 111, 114, 32, 116, 104, 101, 32, 104
    .byte 101, 108, 112, 32, 111, 102, 32, 116, 104, 101, 32, 103, 105, 118, 101, 110
    .byte 32, 115, 117, 98, 99, 111, 109, 109, 97, 110, 100, 40, 115, 41, 10, 10
    .byte 79, 112, 116, 105, 111, 110, 115, 58, 10, 32, 32, 32, 32, 32, 32, 45
    .byte 45, 100, 98, 32, 60, 68, 66, 62, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 68, 97
    .byte 116, 97, 98, 97, 115, 101, 32, 112, 97, 116, 104, 32, 40, 97, 117, 116
    .byte 111, 45, 100, 105, 115, 99, 111, 118, 101, 114, 32, 46, 98, 101, 97, 100
    .byte 115, 47, 42, 46, 100, 98, 32, 105, 102, 32, 110, 111, 116, 32, 115, 101
    .byte 116, 59, 32, 101, 110, 118, 58, 32, 66, 69, 65, 68, 83, 95, 68, 66
    .byte 41, 10, 32, 32, 32, 32, 32, 32, 45, 45, 97, 99, 116, 111, 114, 32
    .byte 60, 65, 67, 84, 79, 82, 62, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 65, 99, 116, 111, 114, 32, 110, 97, 109
    .byte 101, 32, 102, 111, 114, 32, 97, 117, 100, 105, 116, 32, 116, 114, 97, 105
    .byte 108, 10, 32, 32, 32, 32, 32, 32, 45, 45, 106, 115, 111, 110, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 79, 117, 116, 112, 117, 116, 32, 97, 115
    .byte 32, 74, 83, 79, 78, 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111
    .byte 45, 100, 97, 101, 109, 111, 110, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 70, 111, 114, 99, 101
    .byte 32, 100, 105, 114, 101, 99, 116, 32, 109, 111, 100, 101, 32, 40, 110, 111
    .byte 32, 100, 97, 101, 109, 111, 110, 41, 32, 45, 32, 101, 102, 102, 101, 99
    .byte 116, 105, 118, 101, 108, 121, 32, 110, 111, 45, 111, 112, 32, 105, 110, 32
    .byte 98, 114, 32, 118, 49, 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111
    .byte 45, 97, 117, 116, 111, 45, 102, 108, 117, 115, 104, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 83, 107, 105, 112, 32
    .byte 97, 117, 116, 111, 32, 74, 83, 79, 78, 76, 32, 101, 120, 112, 111, 114
    .byte 116, 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 97, 117, 116
    .byte 111, 45, 105, 109, 112, 111, 114, 116, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 83, 107, 105, 112, 32, 97, 117, 116, 111
    .byte 32, 105, 109, 112, 111, 114, 116, 32, 99, 104, 101, 99, 107, 10, 32, 32
    .byte 32, 32, 32, 32, 45, 45, 97, 108, 108, 111, 119, 45, 115, 116, 97, 108
    .byte 101, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 65, 108, 108, 111, 119, 32, 115, 116, 97, 108, 101, 32, 68
    .byte 66, 32, 40, 98, 121, 112, 97, 115, 115, 32, 102, 114, 101, 115, 104, 110
    .byte 101, 115, 115, 32, 99, 104, 101, 99, 107, 32, 119, 97, 114, 110, 105, 110
    .byte 103, 41, 10, 32, 32, 32, 32, 32, 32, 45, 45, 108, 111, 99, 107, 45
    .byte 116, 105, 109, 101, 111, 117, 116, 32, 60, 76, 79, 67, 75, 95, 84, 73
    .byte 77, 69, 79, 85, 84, 62, 32, 32, 96, 83, 81, 76, 105, 116, 101, 96
    .byte 32, 98, 117, 115, 121, 47, 119, 114, 105, 116, 101, 45, 108, 111, 99, 107
    .byte 32, 116, 105, 109, 101, 111, 117, 116, 32, 105, 110, 32, 109, 115, 10, 32
    .byte 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 100, 98, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 74, 83, 79, 78, 76, 45, 111, 110, 108, 121, 32, 109
    .byte 111, 100, 101, 32, 40, 110, 111, 32, 68, 66, 32, 99, 111, 110, 110, 101
    .byte 99, 116, 105, 111, 110, 41, 10, 32, 32, 45, 118, 44, 32, 45, 45, 118
    .byte 101, 114, 98, 111, 115, 101, 46, 46, 46, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 73, 110, 99, 114
    .byte 101, 97, 115, 101, 32, 108, 111, 103, 103, 105, 110, 103, 32, 118, 101, 114
    .byte 98, 111, 115, 105, 116, 121, 32, 40, 45, 118, 44, 32, 45, 118, 118, 41
    .byte 10, 32, 32, 45, 113, 44, 32, 45, 45, 113, 117, 105, 101, 116, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 81, 117, 105, 101, 116, 32, 109, 111, 100, 101
    .byte 32, 40, 110, 111, 32, 111, 117, 116, 112, 117, 116, 32, 101, 120, 99, 101
    .byte 112, 116, 32, 101, 114, 114, 111, 114, 115, 41, 10, 32, 32, 32, 32, 32
    .byte 32, 45, 45, 110, 111, 45, 99, 111, 108, 111, 114, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 68, 105, 115, 97, 98, 108, 101, 32, 99, 111, 108, 111, 114, 101, 100, 32
    .byte 111, 117, 116, 112, 117, 116, 10, 32, 32, 45, 104, 44, 32, 45, 45, 104
    .byte 101, 108, 112, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 80, 114, 105, 110
    .byte 116, 32, 104, 101, 108, 112, 10, 87, 111, 114, 107, 102, 108, 111, 119, 32
    .byte 99, 97, 112, 97, 99, 105, 116, 121, 32, 109, 97, 110, 97, 103, 101, 109
    .byte 101, 110, 116, 58, 32, 97, 117, 100, 105, 116, 101, 100, 32, 105, 115, 115
    .byte 117, 101, 45, 115, 112, 101, 99, 105, 102, 105, 99, 32, 101, 120, 101, 109
    .byte 112, 116, 105, 111, 110, 115, 32, 40, 71, 105, 116, 72, 117, 98, 32, 35
    .byte 51, 56, 52, 41, 10, 10, 85, 115, 97, 103, 101, 58, 32, 98, 114, 32
    .byte 99, 97, 112, 97, 99, 105, 116, 121, 32, 91, 79, 80, 84, 73, 79, 78
    .byte 83, 93, 32, 60, 67, 79, 77, 77, 65, 78, 68, 62, 10, 10, 67, 111
    .byte 109, 109, 97, 110, 100, 115, 58, 10, 32, 32, 101, 120, 101, 109, 112, 116
    .byte 32, 32, 32, 32, 32, 32, 71, 114, 97, 110, 116, 32, 97, 110, 32, 97
    .byte 117, 100, 105, 116, 101, 100, 32, 105, 115, 115, 117, 101, 45, 115, 112, 101
    .byte 99, 105, 102, 105, 99, 32, 101, 120, 101, 109, 112, 116, 105, 111, 110, 32
    .byte 102, 114, 111, 109, 32, 111, 110, 101, 32, 110, 97, 109, 101, 100, 32, 99
    .byte 97, 112, 97, 99, 105, 116, 121, 10, 32, 32, 114, 101, 110, 101, 119, 32
    .byte 32, 32, 32, 32, 32, 32, 82, 101, 110, 101, 119, 32, 97, 110, 32, 97
    .byte 99, 116, 105, 118, 101, 32, 101, 120, 101, 109, 112, 116, 105, 111, 110, 39
    .byte 115, 32, 101, 120, 112, 105, 114, 121, 10, 32, 32, 114, 101, 118, 111, 107
    .byte 101, 32, 32, 32, 32, 32, 32, 82, 101, 118, 111, 107, 101, 32, 97, 110
    .byte 32, 97, 99, 116, 105, 118, 101, 32, 101, 120, 101, 109, 112, 116, 105, 111
    .byte 110, 10, 32, 32, 101, 120, 101, 109, 112, 116, 105, 111, 110, 115, 32, 32
    .byte 76, 105, 115, 116, 32, 101, 120, 101, 109, 112, 116, 105, 111, 110, 32, 115
    .byte 116, 97, 116, 101, 32, 40, 97, 110, 100, 32, 111, 112, 116, 105, 111, 110
    .byte 97, 108, 108, 121, 32, 116, 104, 101, 32, 97, 112, 112, 101, 110, 100, 45
    .byte 111, 110, 108, 121, 32, 97, 117, 100, 105, 116, 32, 104, 105, 115, 116, 111
    .byte 114, 121, 41, 10, 32, 32, 104, 101, 108, 112, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 80, 114, 105, 110, 116, 32, 116, 104, 105, 115, 32, 109, 101, 115
    .byte 115, 97, 103, 101, 32, 111, 114, 32, 116, 104, 101, 32, 104, 101, 108, 112
    .byte 32, 111, 102, 32, 116, 104, 101, 32, 103, 105, 118, 101, 110, 32, 115, 117
    .byte 98, 99, 111, 109, 109, 97, 110, 100, 40, 115, 41, 10, 10, 79, 112, 116
    .byte 105, 111, 110, 115, 58, 10, 32, 32, 32, 32, 32, 32, 45, 45, 100, 98
    .byte 32, 60, 68, 66, 62, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 68, 97, 116, 97, 98
    .byte 97, 115, 101, 32, 112, 97, 116, 104, 32, 40, 97, 117, 116, 111, 45, 100
    .byte 105, 115, 99, 111, 118, 101, 114, 32, 46, 98, 101, 97, 100, 115, 47, 42
    .byte 46, 100, 98, 32, 105, 102, 32, 110, 111, 116, 32, 115, 101, 116, 59, 32
    .byte 101, 110, 118, 58, 32, 66, 69, 65, 68, 83, 95, 68, 66, 41, 10, 32
    .byte 32, 32, 32, 32, 32, 45, 45, 97, 99, 116, 111, 114, 32, 60, 65, 67
    .byte 84, 79, 82, 62, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 65, 99, 116, 111, 114, 32, 110, 97, 109, 101, 32, 102
    .byte 111, 114, 32, 97, 117, 100, 105, 116, 32, 116, 114, 97, 105, 108, 10, 32
    .byte 32, 32, 32, 32, 32, 45, 45, 106, 115, 111, 110, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 79, 117, 116, 112, 117, 116, 32, 97, 115, 32, 74, 83
    .byte 79, 78, 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 100, 97
    .byte 101, 109, 111, 110, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 70, 111, 114, 99, 101, 32, 100, 105
    .byte 114, 101, 99, 116, 32, 109, 111, 100, 101, 32, 40, 110, 111, 32, 100, 97
    .byte 101, 109, 111, 110, 41, 32, 45, 32, 101, 102, 102, 101, 99, 116, 105, 118
    .byte 101, 108, 121, 32, 110, 111, 45, 111, 112, 32, 105, 110, 32, 98, 114, 32
    .byte 118, 49, 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 97, 117
    .byte 116, 111, 45, 102, 108, 117, 115, 104, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 83, 107, 105, 112, 32, 97, 117, 116
    .byte 111, 32, 74, 83, 79, 78, 76, 32, 101, 120, 112, 111, 114, 116, 10, 32
    .byte 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 97, 117, 116, 111, 45, 105
    .byte 109, 112, 111, 114, 116, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 83, 107, 105, 112, 32, 97, 117, 116, 111, 32, 105, 109
    .byte 112, 111, 114, 116, 32, 99, 104, 101, 99, 107, 10, 32, 32, 32, 32, 32
    .byte 32, 45, 45, 97, 108, 108, 111, 119, 45, 115, 116, 97, 108, 101, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 65, 108, 108, 111, 119, 32, 115, 116, 97, 108, 101, 32, 68, 66, 32, 40
    .byte 98, 121, 112, 97, 115, 115, 32, 102, 114, 101, 115, 104, 110, 101, 115, 115
    .byte 32, 99, 104, 101, 99, 107, 32, 119, 97, 114, 110, 105, 110, 103, 41, 10
    .byte 32, 32, 32, 32, 32, 32, 45, 45, 108, 111, 99, 107, 45, 116, 105, 109
    .byte 101, 111, 117, 116, 32, 60, 76, 79, 67, 75, 95, 84, 73, 77, 69, 79
    .byte 85, 84, 62, 32, 32, 96, 83, 81, 76, 105, 116, 101, 96, 32, 98, 117
    .byte 115, 121, 47, 119, 114, 105, 116, 101, 45, 108, 111, 99, 107, 32, 116, 105
    .byte 109, 101, 111, 117, 116, 32, 105, 110, 32, 109, 115, 10, 32, 32, 32, 32
    .byte 32, 32, 45, 45, 110, 111, 45, 100, 98, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 74, 83, 79, 78, 76, 45, 111, 110, 108, 121, 32, 109, 111, 100, 101
    .byte 32, 40, 110, 111, 32, 68, 66, 32, 99, 111, 110, 110, 101, 99, 116, 105
    .byte 111, 110, 41, 10, 32, 32, 45, 118, 44, 32, 45, 45, 118, 101, 114, 98
    .byte 111, 115, 101, 46, 46, 46, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 73, 110, 99, 114, 101, 97, 115
    .byte 101, 32, 108, 111, 103, 103, 105, 110, 103, 32, 118, 101, 114, 98, 111, 115
    .byte 105, 116, 121, 32, 40, 45, 118, 44, 32, 45, 118, 118, 41, 10, 32, 32
    .byte 45, 113, 44, 32, 45, 45, 113, 117, 105, 101, 116, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 81, 117, 105, 101, 116, 32, 109, 111, 100, 101, 32, 40, 110
    .byte 111, 32, 111, 117, 116, 112, 117, 116, 32, 101, 120, 99, 101, 112, 116, 32
    .byte 101, 114, 114, 111, 114, 115, 41, 10, 32, 32, 32, 32, 32, 32, 45, 45
    .byte 110, 111, 45, 99, 111, 108, 111, 114, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 68, 105, 115
    .byte 97, 98, 108, 101, 32, 99, 111, 108, 111, 114, 101, 100, 32, 111, 117, 116
    .byte 112, 117, 116, 10, 32, 32, 45, 104, 44, 32, 45, 45, 104, 101, 108, 112
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 80, 114, 105, 110, 116, 32, 104
    .byte 101, 108, 112, 10, 67, 111, 110, 102, 105, 103, 117, 114, 97, 116, 105, 111
    .byte 110, 32, 109, 97, 110, 97, 103, 101, 109, 101, 110, 116, 10, 10, 85, 115
    .byte 97, 103, 101, 58, 32, 98, 114, 32, 99, 111, 110, 102, 105, 103, 32, 91
    .byte 79, 80, 84, 73, 79, 78, 83, 93, 32, 60, 67, 79, 77, 77, 65, 78
    .byte 68, 62, 10, 10, 67, 111, 109, 109, 97, 110, 100, 115, 58, 10, 32, 32
    .byte 108, 105, 115, 116, 32, 32, 32, 32, 76, 105, 115, 116, 32, 97, 108, 108
    .byte 32, 97, 118, 97, 105, 108, 97, 98, 108, 101, 32, 99, 111, 110, 102, 105
    .byte 103, 32, 111, 112, 116, 105, 111, 110, 115, 10, 32, 32, 103, 101, 116, 32
    .byte 32, 32, 32, 32, 71, 101, 116, 32, 97, 32, 115, 112, 101, 99, 105, 102
    .byte 105, 99, 32, 99, 111, 110, 102, 105, 103, 32, 118, 97, 108, 117, 101, 10
    .byte 32, 32, 115, 99, 104, 101, 109, 97, 32, 32, 76, 105, 115, 116, 32, 101
    .byte 118, 101, 114, 121, 32, 99, 111, 110, 102, 105, 103, 32, 107, 101, 121, 32
    .byte 98, 114, 32, 104, 111, 110, 111, 114, 115, 44, 32, 119, 105, 116, 104, 32
    .byte 97, 108, 105, 97, 115, 101, 115, 44, 32, 116, 121, 112, 101, 115, 44, 32
    .byte 97, 110, 100, 32, 100, 101, 102, 97, 117, 108, 116, 115, 10, 32, 32, 115
    .byte 101, 116, 32, 32, 32, 32, 32, 83, 101, 116, 32, 97, 32, 99, 111, 110
    .byte 102, 105, 103, 32, 118, 97, 108, 117, 101, 10, 32, 32, 100, 101, 108, 101
    .byte 116, 101, 32, 32, 68, 101, 108, 101, 116, 101, 32, 97, 32, 99, 111, 110
    .byte 102, 105, 103, 32, 118, 97, 108, 117, 101, 32, 91, 97, 108, 105, 97, 115
    .byte 58, 32, 117, 110, 115, 101, 116, 93, 10, 32, 32, 101, 100, 105, 116, 32
    .byte 32, 32, 32, 79, 112, 101, 110, 32, 117, 115, 101, 114, 32, 99, 111, 110
    .byte 102, 105, 103, 32, 102, 105, 108, 101, 32, 105, 110, 32, 36, 69, 68, 73
    .byte 84, 79, 82, 10, 32, 32, 112, 97, 116, 104, 32, 32, 32, 32, 83, 104
    .byte 111, 119, 32, 99, 111, 110, 102, 105, 103, 32, 102, 105, 108, 101, 32, 112
    .byte 97, 116, 104, 115, 10, 32, 32, 104, 101, 108, 112, 32, 32, 32, 32, 80
    .byte 114, 105, 110, 116, 32, 116, 104, 105, 115, 32, 109, 101, 115, 115, 97, 103
    .byte 101, 32, 111, 114, 32, 116, 104, 101, 32, 104, 101, 108, 112, 32, 111, 102
    .byte 32, 116, 104, 101, 32, 103, 105, 118, 101, 110, 32, 115, 117, 98, 99, 111
    .byte 109, 109, 97, 110, 100, 40, 115, 41, 10, 10, 79, 112, 116, 105, 111, 110
    .byte 115, 58, 10, 32, 32, 32, 32, 32, 32, 45, 45, 100, 98, 32, 60, 68
    .byte 66, 62, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 68, 97, 116, 97, 98, 97, 115, 101
    .byte 32, 112, 97, 116, 104, 32, 40, 97, 117, 116, 111, 45, 100, 105, 115, 99
    .byte 111, 118, 101, 114, 32, 46, 98, 101, 97, 100, 115, 47, 42, 46, 100, 98
    .byte 32, 105, 102, 32, 110, 111, 116, 32, 115, 101, 116, 59, 32, 101, 110, 118
    .byte 58, 32, 66, 69, 65, 68, 83, 95, 68, 66, 41, 10, 32, 32, 32, 32
    .byte 32, 32, 45, 45, 97, 99, 116, 111, 114, 32, 60, 65, 67, 84, 79, 82
    .byte 62, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 65, 99, 116, 111, 114, 32, 110, 97, 109, 101, 32, 102, 111, 114, 32
    .byte 97, 117, 100, 105, 116, 32, 116, 114, 97, 105, 108, 10, 32, 32, 32, 32
    .byte 32, 32, 45, 45, 106, 115, 111, 110, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 79, 117, 116, 112, 117, 116, 32, 97, 115, 32, 74, 83, 79, 78, 10
    .byte 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 100, 97, 101, 109, 111
    .byte 110, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 70, 111, 114, 99, 101, 32, 100, 105, 114, 101, 99
    .byte 116, 32, 109, 111, 100, 101, 32, 40, 110, 111, 32, 100, 97, 101, 109, 111
    .byte 110, 41, 32, 45, 32, 101, 102, 102, 101, 99, 116, 105, 118, 101, 108, 121
    .byte 32, 110, 111, 45, 111, 112, 32, 105, 110, 32, 98, 114, 32, 118, 49, 10
    .byte 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 97, 117, 116, 111, 45
    .byte 102, 108, 117, 115, 104, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 83, 107, 105, 112, 32, 97, 117, 116, 111, 32, 74
    .byte 83, 79, 78, 76, 32, 101, 120, 112, 111, 114, 116, 10, 32, 32, 32, 32
    .byte 32, 32, 45, 45, 110, 111, 45, 97, 117, 116, 111, 45, 105, 109, 112, 111
    .byte 114, 116, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 83, 107, 105, 112, 32, 97, 117, 116, 111, 32, 105, 109, 112, 111, 114
    .byte 116, 32, 99, 104, 101, 99, 107, 10, 32, 32, 32, 32, 32, 32, 45, 45
    .byte 97, 108, 108, 111, 119, 45, 115, 116, 97, 108, 101, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 65, 108, 108
    .byte 111, 119, 32, 115, 116, 97, 108, 101, 32, 68, 66, 32, 40, 98, 121, 112
    .byte 97, 115, 115, 32, 102, 114, 101, 115, 104, 110, 101, 115, 115, 32, 99, 104
    .byte 101, 99, 107, 32, 119, 97, 114, 110, 105, 110, 103, 41, 10, 32, 32, 32
    .byte 32, 32, 32, 45, 45, 108, 111, 99, 107, 45, 116, 105, 109, 101, 111, 117
    .byte 116, 32, 60, 76, 79, 67, 75, 95, 84, 73, 77, 69, 79, 85, 84, 62
    .byte 32, 32, 96, 83, 81, 76, 105, 116, 101, 96, 32, 98, 117, 115, 121, 47
    .byte 119, 114, 105, 116, 101, 45, 108, 111, 99, 107, 32, 116, 105, 109, 101, 111
    .byte 117, 116, 32, 105, 110, 32, 109, 115, 10, 32, 32, 32, 32, 32, 32, 45
    .byte 45, 110, 111, 45, 100, 98, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 74, 83
    .byte 79, 78, 76, 45, 111, 110, 108, 121, 32, 109, 111, 100, 101, 32, 40, 110
    .byte 111, 32, 68, 66, 32, 99, 111, 110, 110, 101, 99, 116, 105, 111, 110, 41
    .byte 10, 32, 32, 45, 118, 44, 32, 45, 45, 118, 101, 114, 98, 111, 115, 101
    .byte 46, 46, 46, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 73, 110, 99, 114, 101, 97, 115, 101, 32, 108
    .byte 111, 103, 103, 105, 110, 103, 32, 118, 101, 114, 98, 111, 115, 105, 116, 121
    .byte 32, 40, 45, 118, 44, 32, 45, 118, 118, 41, 10, 32, 32, 45, 113, 44
    .byte 32, 45, 45, 113, 117, 105, 101, 116, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 81, 117, 105, 101, 116, 32, 109, 111, 100, 101, 32, 40, 110, 111, 32, 111
    .byte 117, 116, 112, 117, 116, 32, 101, 120, 99, 101, 112, 116, 32, 101, 114, 114
    .byte 111, 114, 115, 41, 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45
    .byte 99, 111, 108, 111, 114, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 68, 105, 115, 97, 98, 108
    .byte 101, 32, 99, 111, 108, 111, 114, 101, 100, 32, 111, 117, 116, 112, 117, 116
    .byte 10, 32, 32, 45, 104, 44, 32, 45, 45, 104, 101, 108, 112, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 80, 114, 105, 110, 116, 32, 104, 101, 108, 112
    .byte 10, 68, 105, 97, 103, 110, 111, 115, 101, 32, 115, 119, 97, 114, 109, 32
    .byte 99, 111, 111, 114, 100, 105, 110, 97, 116, 105, 111, 110, 32, 115, 116, 97
    .byte 116, 101, 32, 119, 105, 116, 104, 111, 117, 116, 32, 109, 117, 116, 97, 116
    .byte 105, 110, 103, 32, 99, 108, 97, 105, 109, 115, 10, 10, 85, 115, 97, 103
    .byte 101, 58, 32, 98, 114, 32, 99, 111, 111, 114, 100, 105, 110, 97, 116, 105
    .byte 111, 110, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 60, 67, 79
    .byte 77, 77, 65, 78, 68, 62, 10, 10, 67, 111, 109, 109, 97, 110, 100, 115
    .byte 58, 10, 32, 32, 115, 116, 97, 116, 117, 115, 32, 32, 83, 104, 111, 119
    .byte 32, 104, 105, 100, 100, 101, 110, 32, 105, 110, 45, 112, 114, 111, 103, 114
    .byte 101, 115, 115, 32, 99, 108, 97, 105, 109, 115, 32, 119, 105, 116, 104, 32
    .byte 115, 116, 97, 108, 101, 45, 99, 108, 97, 105, 109, 32, 101, 118, 105, 100
    .byte 101, 110, 99, 101, 10, 32, 32, 104, 101, 108, 112, 32, 32, 32, 32, 80
    .byte 114, 105, 110, 116, 32, 116, 104, 105, 115, 32, 109, 101, 115, 115, 97, 103
    .byte 101, 32, 111, 114, 32, 116, 104, 101, 32, 104, 101, 108, 112, 32, 111, 102
    .byte 32, 116, 104, 101, 32, 103, 105, 118, 101, 110, 32, 115, 117, 98, 99, 111
    .byte 109, 109, 97, 110, 100, 40, 115, 41, 10, 10, 79, 112, 116, 105, 111, 110
    .byte 115, 58, 10, 32, 32, 32, 32, 32, 32, 45, 45, 100, 98, 32, 60, 68
    .byte 66, 62, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 68, 97, 116, 97, 98, 97, 115, 101
    .byte 32, 112, 97, 116, 104, 32, 40, 97, 117, 116, 111, 45, 100, 105, 115, 99
    .byte 111, 118, 101, 114, 32, 46, 98, 101, 97, 100, 115, 47, 42, 46, 100, 98
    .byte 32, 105, 102, 32, 110, 111, 116, 32, 115, 101, 116, 59, 32, 101, 110, 118
    .byte 58, 32, 66, 69, 65, 68, 83, 95, 68, 66, 41, 10, 32, 32, 32, 32
    .byte 32, 32, 45, 45, 97, 99, 116, 111, 114, 32, 60, 65, 67, 84, 79, 82
    .byte 62, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 65, 99, 116, 111, 114, 32, 110, 97, 109, 101, 32, 102, 111, 114, 32
    .byte 97, 117, 100, 105, 116, 32, 116, 114, 97, 105, 108, 10, 32, 32, 32, 32
    .byte 32, 32, 45, 45, 106, 115, 111, 110, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 79, 117, 116, 112, 117, 116, 32, 97, 115, 32, 74, 83, 79, 78, 10
    .byte 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 100, 97, 101, 109, 111
    .byte 110, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 70, 111, 114, 99, 101, 32, 100, 105, 114, 101, 99
    .byte 116, 32, 109, 111, 100, 101, 32, 40, 110, 111, 32, 100, 97, 101, 109, 111
    .byte 110, 41, 32, 45, 32, 101, 102, 102, 101, 99, 116, 105, 118, 101, 108, 121
    .byte 32, 110, 111, 45, 111, 112, 32, 105, 110, 32, 98, 114, 32, 118, 49, 10
    .byte 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 97, 117, 116, 111, 45
    .byte 102, 108, 117, 115, 104, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 83, 107, 105, 112, 32, 97, 117, 116, 111, 32, 74
    .byte 83, 79, 78, 76, 32, 101, 120, 112, 111, 114, 116, 10, 32, 32, 32, 32
    .byte 32, 32, 45, 45, 110, 111, 45, 97, 117, 116, 111, 45, 105, 109, 112, 111
    .byte 114, 116, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 83, 107, 105, 112, 32, 97, 117, 116, 111, 32, 105, 109, 112, 111, 114
    .byte 116, 32, 99, 104, 101, 99, 107, 10, 32, 32, 32, 32, 32, 32, 45, 45
    .byte 97, 108, 108, 111, 119, 45, 115, 116, 97, 108, 101, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 65, 108, 108
    .byte 111, 119, 32, 115, 116, 97, 108, 101, 32, 68, 66, 32, 40, 98, 121, 112
    .byte 97, 115, 115, 32, 102, 114, 101, 115, 104, 110, 101, 115, 115, 32, 99, 104
    .byte 101, 99, 107, 32, 119, 97, 114, 110, 105, 110, 103, 41, 10, 32, 32, 32
    .byte 32, 32, 32, 45, 45, 108, 111, 99, 107, 45, 116, 105, 109, 101, 111, 117
    .byte 116, 32, 60, 76, 79, 67, 75, 95, 84, 73, 77, 69, 79, 85, 84, 62
    .byte 32, 32, 96, 83, 81, 76, 105, 116, 101, 96, 32, 98, 117, 115, 121, 47
    .byte 119, 114, 105, 116, 101, 45, 108, 111, 99, 107, 32, 116, 105, 109, 101, 111
    .byte 117, 116, 32, 105, 110, 32, 109, 115, 10, 32, 32, 32, 32, 32, 32, 45
    .byte 45, 110, 111, 45, 100, 98, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 74, 83
    .byte 79, 78, 76, 45, 111, 110, 108, 121, 32, 109, 111, 100, 101, 32, 40, 110
    .byte 111, 32, 68, 66, 32, 99, 111, 110, 110, 101, 99, 116, 105, 111, 110, 41
    .byte 10, 32, 32, 45, 118, 44, 32, 45, 45, 118, 101, 114, 98, 111, 115, 101
    .byte 46, 46, 46, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 73, 110, 99, 114, 101, 97, 115, 101, 32, 108
    .byte 111, 103, 103, 105, 110, 103, 32, 118, 101, 114, 98, 111, 115, 105, 116, 121
    .byte 32, 40, 45, 118, 44, 32, 45, 118, 118, 41, 10, 32, 32, 45, 113, 44
    .byte 32, 45, 45, 113, 117, 105, 101, 116, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 81, 117, 105, 101, 116, 32, 109, 111, 100, 101, 32, 40, 110, 111, 32, 111
    .byte 117, 116, 112, 117, 116, 32, 101, 120, 99, 101, 112, 116, 32, 101, 114, 114
    .byte 111, 114, 115, 41, 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45
    .byte 99, 111, 108, 111, 114, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 68, 105, 115, 97, 98, 108
    .byte 101, 32, 99, 111, 108, 111, 114, 101, 100, 32, 111, 117, 116, 112, 117, 116
    .byte 10, 32, 32, 45, 104, 44, 32, 45, 45, 104, 101, 108, 112, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 80, 114, 105, 110, 116, 32, 104, 101, 108, 112
    .byte 10, 77, 97, 110, 97, 103, 101, 32, 100, 101, 112, 101, 110, 100, 101, 110
    .byte 99, 105, 101, 115, 10, 10, 85, 115, 97, 103, 101, 58, 32, 98, 114, 32
    .byte 100, 101, 112, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 60, 67
    .byte 79, 77, 77, 65, 78, 68, 62, 10, 10, 67, 111, 109, 109, 97, 110, 100
    .byte 115, 58, 10, 32, 32, 97, 100, 100, 32, 32, 32, 32, 32, 65, 100, 100
    .byte 32, 97, 32, 100, 101, 112, 101, 110, 100, 101, 110, 99, 121, 58, 32, 60
    .byte 105, 115, 115, 117, 101, 62, 32, 100, 101, 112, 101, 110, 100, 115, 32, 111
    .byte 110, 32, 60, 100, 101, 112, 101, 110, 100, 115, 45, 111, 110, 62, 10, 32
    .byte 32, 105, 109, 112, 111, 114, 116, 32, 32, 66, 117, 108, 107, 32, 105, 109
    .byte 112, 111, 114, 116, 32, 100, 101, 112, 101, 110, 100, 101, 110, 99, 121, 32
    .byte 101, 100, 103, 101, 115, 32, 102, 114, 111, 109, 32, 74, 83, 79, 78, 76
    .byte 10, 32, 32, 114, 101, 109, 111, 118, 101, 32, 32, 82, 101, 109, 111, 118
    .byte 101, 32, 97, 32, 100, 101, 112, 101, 110, 100, 101, 110, 99, 121, 32, 91
    .byte 97, 108, 105, 97, 115, 58, 32, 114, 109, 93, 10, 32, 32, 108, 105, 115
    .byte 116, 32, 32, 32, 32, 76, 105, 115, 116, 32, 100, 101, 112, 101, 110, 100
    .byte 101, 110, 99, 105, 101, 115, 32, 111, 102, 32, 97, 110, 32, 105, 115, 115
    .byte 117, 101, 10, 32, 32, 116, 114, 101, 101, 32, 32, 32, 32, 83, 104, 111
    .byte 119, 32, 100, 101, 112, 101, 110, 100, 101, 110, 99, 121, 32, 116, 114, 101
    .byte 101, 32, 114, 111, 111, 116, 101, 100, 32, 97, 116, 32, 105, 115, 115, 117
    .byte 101, 10, 32, 32, 99, 121, 99, 108, 101, 115, 32, 32, 68, 101, 116, 101
    .byte 99, 116, 32, 97, 110, 100, 32, 114, 101, 112, 111, 114, 116, 32, 100, 101
    .byte 112, 101, 110, 100, 101, 110, 99, 121, 32, 99, 121, 99, 108, 101, 115, 10
    .byte 32, 32, 104, 101, 108, 112, 32, 32, 32, 32, 80, 114, 105, 110, 116, 32
    .byte 116, 104, 105, 115, 32, 109, 101, 115, 115, 97, 103, 101, 32, 111, 114, 32
    .byte 116, 104, 101, 32, 104, 101, 108, 112, 32, 111, 102, 32, 116, 104, 101, 32
    .byte 103, 105, 118, 101, 110, 32, 115, 117, 98, 99, 111, 109, 109, 97, 110, 100
    .byte 40, 115, 41, 10, 10, 79, 112, 116, 105, 111, 110, 115, 58, 10, 32, 32
    .byte 32, 32, 32, 32, 45, 45, 100, 98, 32, 60, 68, 66, 62, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 68, 97, 116, 97, 98, 97, 115, 101, 32, 112, 97, 116, 104
    .byte 32, 40, 97, 117, 116, 111, 45, 100, 105, 115, 99, 111, 118, 101, 114, 32
    .byte 46, 98, 101, 97, 100, 115, 47, 42, 46, 100, 98, 32, 105, 102, 32, 110
    .byte 111, 116, 32, 115, 101, 116, 59, 32, 101, 110, 118, 58, 32, 66, 69, 65
    .byte 68, 83, 95, 68, 66, 41, 10, 32, 32, 32, 32, 32, 32, 45, 45, 97
    .byte 99, 116, 111, 114, 32, 60, 65, 67, 84, 79, 82, 62, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 65, 99, 116, 111
    .byte 114, 32, 110, 97, 109, 101, 32, 102, 111, 114, 32, 97, 117, 100, 105, 116
    .byte 32, 116, 114, 97, 105, 108, 10, 32, 32, 32, 32, 32, 32, 45, 45, 106
    .byte 115, 111, 110, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 79, 117, 116, 112
    .byte 117, 116, 32, 97, 115, 32, 74, 83, 79, 78, 10, 32, 32, 32, 32, 32
    .byte 32, 45, 45, 110, 111, 45, 100, 97, 101, 109, 111, 110, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 70, 111, 114, 99, 101, 32, 100, 105, 114, 101, 99, 116, 32, 109, 111, 100
    .byte 101, 32, 40, 110, 111, 32, 100, 97, 101, 109, 111, 110, 41, 32, 45, 32
    .byte 101, 102, 102, 101, 99, 116, 105, 118, 101, 108, 121, 32, 110, 111, 45, 111
    .byte 112, 32, 105, 110, 32, 98, 114, 32, 118, 49, 10, 32, 32, 32, 32, 32
    .byte 32, 45, 45, 110, 111, 45, 97, 117, 116, 111, 45, 102, 108, 117, 115, 104
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 83, 107, 105, 112, 32, 97, 117, 116, 111, 32, 74, 83, 79, 78, 76, 32
    .byte 101, 120, 112, 111, 114, 116, 10, 32, 32, 32, 32, 32, 32, 45, 45, 110
    .byte 111, 45, 97, 117, 116, 111, 45, 105, 109, 112, 111, 114, 116, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 83, 107, 105, 112
    .byte 32, 97, 117, 116, 111, 32, 105, 109, 112, 111, 114, 116, 32, 99, 104, 101
    .byte 99, 107, 10, 32, 32, 32, 32, 32, 32, 45, 45, 97, 108, 108, 111, 119
    .byte 45, 115, 116, 97, 108, 101, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 65, 108, 108, 111, 119, 32, 115, 116
    .byte 97, 108, 101, 32, 68, 66, 32, 40, 98, 121, 112, 97, 115, 115, 32, 102
    .byte 114, 101, 115, 104, 110, 101, 115, 115, 32, 99, 104, 101, 99, 107, 32, 119
    .byte 97, 114, 110, 105, 110, 103, 41, 10, 32, 32, 32, 32, 32, 32, 45, 45
    .byte 108, 111, 99, 107, 45, 116, 105, 109, 101, 111, 117, 116, 32, 60, 76, 79
    .byte 67, 75, 95, 84, 73, 77, 69, 79, 85, 84, 62, 32, 32, 96, 83, 81
    .byte 76, 105, 116, 101, 96, 32, 98, 117, 115, 121, 47, 119, 114, 105, 116, 101
    .byte 45, 108, 111, 99, 107, 32, 116, 105, 109, 101, 111, 117, 116, 32, 105, 110
    .byte 32, 109, 115, 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 100
    .byte 98, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 74, 83, 79, 78, 76, 45, 111
    .byte 110, 108, 121, 32, 109, 111, 100, 101, 32, 40, 110, 111, 32, 68, 66, 32
    .byte 99, 111, 110, 110, 101, 99, 116, 105, 111, 110, 41, 10, 32, 32, 45, 118
    .byte 44, 32, 45, 45, 118, 101, 114, 98, 111, 115, 101, 46, 46, 46, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 73, 110, 99, 114, 101, 97, 115, 101, 32, 108, 111, 103, 103, 105, 110
    .byte 103, 32, 118, 101, 114, 98, 111, 115, 105, 116, 121, 32, 40, 45, 118, 44
    .byte 32, 45, 118, 118, 41, 10, 32, 32, 45, 113, 44, 32, 45, 45, 113, 117
    .byte 105, 101, 116, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 81, 117, 105, 101, 116
    .byte 32, 109, 111, 100, 101, 32, 40, 110, 111, 32, 111, 117, 116, 112, 117, 116
    .byte 32, 101, 120, 99, 101, 112, 116, 32, 101, 114, 114, 111, 114, 115, 41, 10
    .byte 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 99, 111, 108, 111, 114
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 68, 105, 115, 97, 98, 108, 101, 32, 99, 111, 108
    .byte 111, 114, 101, 100, 32, 111, 117, 116, 112, 117, 116, 10, 32, 32, 45, 104
    .byte 44, 32, 45, 45, 104, 101, 108, 112, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 80, 114, 105, 110, 116, 32, 104, 101, 108, 112, 10, 69, 112, 105, 99
    .byte 32, 109, 97, 110, 97, 103, 101, 109, 101, 110, 116, 32, 99, 111, 109, 109
    .byte 97, 110, 100, 115, 10, 10, 85, 115, 97, 103, 101, 58, 32, 98, 114, 32
    .byte 101, 112, 105, 99, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 60
    .byte 67, 79, 77, 77, 65, 78, 68, 62, 10, 10, 67, 111, 109, 109, 97, 110
    .byte 100, 115, 58, 10, 32, 32, 115, 116, 97, 116, 117, 115, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 83, 104, 111, 119, 32, 115, 116, 97, 116, 117
    .byte 115, 32, 111, 102, 32, 97, 108, 108, 32, 101, 112, 105, 99, 115, 32, 40
    .byte 112, 114, 111, 103, 114, 101, 115, 115, 44, 32, 101, 108, 105, 103, 105, 98
    .byte 105, 108, 105, 116, 121, 41, 10, 32, 32, 99, 108, 111, 115, 101, 45, 101
    .byte 108, 105, 103, 105, 98, 108, 101, 32, 32, 67, 108, 111, 115, 101, 32, 101
    .byte 112, 105, 99, 115, 32, 116, 104, 97, 116, 32, 97, 114, 101, 32, 101, 108
    .byte 105, 103, 105, 98, 108, 101, 32, 40, 97, 108, 108, 32, 99, 104, 105, 108
    .byte 100, 114, 101, 110, 32, 99, 108, 111, 115, 101, 100, 41, 10, 32, 32, 104
    .byte 101, 108, 112, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 80
    .byte 114, 105, 110, 116, 32, 116, 104, 105, 115, 32, 109, 101, 115, 115, 97, 103
    .byte 101, 32, 111, 114, 32, 116, 104, 101, 32, 104, 101, 108, 112, 32, 111, 102
    .byte 32, 116, 104, 101, 32, 103, 105, 118, 101, 110, 32, 115, 117, 98, 99, 111
    .byte 109, 109, 97, 110, 100, 40, 115, 41, 10, 10, 79, 112, 116, 105, 111, 110
    .byte 115, 58, 10, 32, 32, 32, 32, 32, 32, 45, 45, 100, 98, 32, 60, 68
    .byte 66, 62, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 68, 97, 116, 97, 98, 97, 115, 101
    .byte 32, 112, 97, 116, 104, 32, 40, 97, 117, 116, 111, 45, 100, 105, 115, 99
    .byte 111, 118, 101, 114, 32, 46, 98, 101, 97, 100, 115, 47, 42, 46, 100, 98
    .byte 32, 105, 102, 32, 110, 111, 116, 32, 115, 101, 116, 59, 32, 101, 110, 118
    .byte 58, 32, 66, 69, 65, 68, 83, 95, 68, 66, 41, 10, 32, 32, 32, 32
    .byte 32, 32, 45, 45, 97, 99, 116, 111, 114, 32, 60, 65, 67, 84, 79, 82
    .byte 62, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 65, 99, 116, 111, 114, 32, 110, 97, 109, 101, 32, 102, 111, 114, 32
    .byte 97, 117, 100, 105, 116, 32, 116, 114, 97, 105, 108, 10, 32, 32, 32, 32
    .byte 32, 32, 45, 45, 106, 115, 111, 110, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 79, 117, 116, 112, 117, 116, 32, 97, 115, 32, 74, 83, 79, 78, 10
    .byte 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 100, 97, 101, 109, 111
    .byte 110, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 70, 111, 114, 99, 101, 32, 100, 105, 114, 101, 99
    .byte 116, 32, 109, 111, 100, 101, 32, 40, 110, 111, 32, 100, 97, 101, 109, 111
    .byte 110, 41, 32, 45, 32, 101, 102, 102, 101, 99, 116, 105, 118, 101, 108, 121
    .byte 32, 110, 111, 45, 111, 112, 32, 105, 110, 32, 98, 114, 32, 118, 49, 10
    .byte 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 97, 117, 116, 111, 45
    .byte 102, 108, 117, 115, 104, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 83, 107, 105, 112, 32, 97, 117, 116, 111, 32, 74
    .byte 83, 79, 78, 76, 32, 101, 120, 112, 111, 114, 116, 10, 32, 32, 32, 32
    .byte 32, 32, 45, 45, 110, 111, 45, 97, 117, 116, 111, 45, 105, 109, 112, 111
    .byte 114, 116, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 83, 107, 105, 112, 32, 97, 117, 116, 111, 32, 105, 109, 112, 111, 114
    .byte 116, 32, 99, 104, 101, 99, 107, 10, 32, 32, 32, 32, 32, 32, 45, 45
    .byte 97, 108, 108, 111, 119, 45, 115, 116, 97, 108, 101, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 65, 108, 108
    .byte 111, 119, 32, 115, 116, 97, 108, 101, 32, 68, 66, 32, 40, 98, 121, 112
    .byte 97, 115, 115, 32, 102, 114, 101, 115, 104, 110, 101, 115, 115, 32, 99, 104
    .byte 101, 99, 107, 32, 119, 97, 114, 110, 105, 110, 103, 41, 10, 32, 32, 32
    .byte 32, 32, 32, 45, 45, 108, 111, 99, 107, 45, 116, 105, 109, 101, 111, 117
    .byte 116, 32, 60, 76, 79, 67, 75, 95, 84, 73, 77, 69, 79, 85, 84, 62
    .byte 32, 32, 96, 83, 81, 76, 105, 116, 101, 96, 32, 98, 117, 115, 121, 47
    .byte 119, 114, 105, 116, 101, 45, 108, 111, 99, 107, 32, 116, 105, 109, 101, 111
    .byte 117, 116, 32, 105, 110, 32, 109, 115, 10, 32, 32, 32, 32, 32, 32, 45
    .byte 45, 110, 111, 45, 100, 98, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 74, 83
    .byte 79, 78, 76, 45, 111, 110, 108, 121, 32, 109, 111, 100, 101, 32, 40, 110
    .byte 111, 32, 68, 66, 32, 99, 111, 110, 110, 101, 99, 116, 105, 111, 110, 41
    .byte 10, 32, 32, 45, 118, 44, 32, 45, 45, 118, 101, 114, 98, 111, 115, 101
    .byte 46, 46, 46, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 73, 110, 99, 114, 101, 97, 115, 101, 32, 108
    .byte 111, 103, 103, 105, 110, 103, 32, 118, 101, 114, 98, 111, 115, 105, 116, 121
    .byte 32, 40, 45, 118, 44, 32, 45, 118, 118, 41, 10, 32, 32, 45, 113, 44
    .byte 32, 45, 45, 113, 117, 105, 101, 116, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 81, 117, 105, 101, 116, 32, 109, 111, 100, 101, 32, 40, 110, 111, 32, 111
    .byte 117, 116, 112, 117, 116, 32, 101, 120, 99, 101, 112, 116, 32, 101, 114, 114
    .byte 111, 114, 115, 41, 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45
    .byte 99, 111, 108, 111, 114, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 68, 105, 115, 97, 98, 108
    .byte 101, 32, 99, 111, 108, 111, 114, 101, 100, 32, 111, 117, 116, 112, 117, 116
    .byte 10, 32, 32, 45, 104, 44, 32, 45, 45, 104, 101, 108, 112, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 80, 114, 105, 110, 116, 32, 104, 101, 108, 112
    .byte 10, 87, 111, 114, 107, 102, 108, 111, 119, 32, 103, 97, 116, 101, 32, 101
    .byte 110, 103, 105, 110, 101, 58, 32, 114, 101, 99, 111, 114, 100, 32, 97, 110
    .byte 100, 32, 105, 110, 115, 112, 101, 99, 116, 32, 103, 97, 116, 101, 32, 114
    .byte 101, 115, 117, 108, 116, 115, 32, 40, 105, 115, 115, 117, 101, 32, 35, 51
    .byte 49, 50, 41, 10, 10, 85, 115, 97, 103, 101, 58, 32, 98, 114, 32, 103
    .byte 97, 116, 101, 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 60, 67
    .byte 79, 77, 77, 65, 78, 68, 62, 10, 10, 67, 111, 109, 109, 97, 110, 100
    .byte 115, 58, 10, 32, 32, 114, 101, 112, 111, 114, 116, 32, 32, 82, 101, 99
    .byte 111, 114, 100, 32, 97, 32, 103, 97, 116, 101, 32, 114, 101, 115, 117, 108
    .byte 116, 32, 102, 111, 114, 32, 97, 110, 32, 105, 115, 115, 117, 101, 32, 40
    .byte 101, 120, 116, 101, 114, 110, 97, 108, 32, 115, 121, 115, 116, 101, 109, 115
    .byte 32, 47, 32, 114, 101, 118, 105, 101, 119, 101, 114, 115, 32, 114, 101, 112
    .byte 111, 114, 116, 32, 104, 101, 114, 101, 41, 10, 32, 32, 108, 105, 115, 116
    .byte 32, 32, 32, 32, 76, 105, 115, 116, 32, 114, 101, 99, 111, 114, 100, 101
    .byte 100, 32, 103, 97, 116, 101, 32, 114, 101, 115, 117, 108, 116, 115, 32, 97
    .byte 110, 100, 32, 114, 101, 113, 117, 105, 114, 101, 100, 45, 103, 97, 116, 101
    .byte 32, 115, 116, 97, 116, 117, 115, 32, 102, 111, 114, 32, 97, 110, 32, 105
    .byte 115, 115, 117, 101, 10, 32, 32, 104, 101, 108, 112, 32, 32, 32, 32, 80
    .byte 114, 105, 110, 116, 32, 116, 104, 105, 115, 32, 109, 101, 115, 115, 97, 103
    .byte 101, 32, 111, 114, 32, 116, 104, 101, 32, 104, 101, 108, 112, 32, 111, 102
    .byte 32, 116, 104, 101, 32, 103, 105, 118, 101, 110, 32, 115, 117, 98, 99, 111
    .byte 109, 109, 97, 110, 100, 40, 115, 41, 10, 10, 79, 112, 116, 105, 111, 110
    .byte 115, 58, 10, 32, 32, 32, 32, 32, 32, 45, 45, 100, 98, 32, 60, 68
    .byte 66, 62, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 68, 97, 116, 97, 98, 97, 115, 101
    .byte 32, 112, 97, 116, 104, 32, 40, 97, 117, 116, 111, 45, 100, 105, 115, 99
    .byte 111, 118, 101, 114, 32, 46, 98, 101, 97, 100, 115, 47, 42, 46, 100, 98
    .byte 32, 105, 102, 32, 110, 111, 116, 32, 115, 101, 116, 59, 32, 101, 110, 118
    .byte 58, 32, 66, 69, 65, 68, 83, 95, 68, 66, 41, 10, 32, 32, 32, 32
    .byte 32, 32, 45, 45, 97, 99, 116, 111, 114, 32, 60, 65, 67, 84, 79, 82
    .byte 62, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 65, 99, 116, 111, 114, 32, 110, 97, 109, 101, 32, 102, 111, 114, 32
    .byte 97, 117, 100, 105, 116, 32, 116, 114, 97, 105, 108, 10, 32, 32, 32, 32
    .byte 32, 32, 45, 45, 106, 115, 111, 110, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 79, 117, 116, 112, 117, 116, 32, 97, 115, 32, 74, 83, 79, 78, 10
    .byte 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 100, 97, 101, 109, 111
    .byte 110, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 70, 111, 114, 99, 101, 32, 100, 105, 114, 101, 99
    .byte 116, 32, 109, 111, 100, 101, 32, 40, 110, 111, 32, 100, 97, 101, 109, 111
    .byte 110, 41, 32, 45, 32, 101, 102, 102, 101, 99, 116, 105, 118, 101, 108, 121
    .byte 32, 110, 111, 45, 111, 112, 32, 105, 110, 32, 98, 114, 32, 118, 49, 10
    .byte 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 97, 117, 116, 111, 45
    .byte 102, 108, 117, 115, 104, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 83, 107, 105, 112, 32, 97, 117, 116, 111, 32, 74
    .byte 83, 79, 78, 76, 32, 101, 120, 112, 111, 114, 116, 10, 32, 32, 32, 32
    .byte 32, 32, 45, 45, 110, 111, 45, 97, 117, 116, 111, 45, 105, 109, 112, 111
    .byte 114, 116, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 83, 107, 105, 112, 32, 97, 117, 116, 111, 32, 105, 109, 112, 111, 114
    .byte 116, 32, 99, 104, 101, 99, 107, 10, 32, 32, 32, 32, 32, 32, 45, 45
    .byte 97, 108, 108, 111, 119, 45, 115, 116, 97, 108, 101, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 65, 108, 108
    .byte 111, 119, 32, 115, 116, 97, 108, 101, 32, 68, 66, 32, 40, 98, 121, 112
    .byte 97, 115, 115, 32, 102, 114, 101, 115, 104, 110, 101, 115, 115, 32, 99, 104
    .byte 101, 99, 107, 32, 119, 97, 114, 110, 105, 110, 103, 41, 10, 32, 32, 32
    .byte 32, 32, 32, 45, 45, 108, 111, 99, 107, 45, 116, 105, 109, 101, 111, 117
    .byte 116, 32, 60, 76, 79, 67, 75, 95, 84, 73, 77, 69, 79, 85, 84, 62
    .byte 32, 32, 96, 83, 81, 76, 105, 116, 101, 96, 32, 98, 117, 115, 121, 47
    .byte 119, 114, 105, 116, 101, 45, 108, 111, 99, 107, 32, 116, 105, 109, 101, 111
    .byte 117, 116, 32, 105, 110, 32, 109, 115, 10, 32, 32, 32, 32, 32, 32, 45
    .byte 45, 110, 111, 45, 100, 98, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 74, 83
    .byte 79, 78, 76, 45, 111, 110, 108, 121, 32, 109, 111, 100, 101, 32, 40, 110
    .byte 111, 32, 68, 66, 32, 99, 111, 110, 110, 101, 99, 116, 105, 111, 110, 41
    .byte 10, 32, 32, 45, 118, 44, 32, 45, 45, 118, 101, 114, 98, 111, 115, 101
    .byte 46, 46, 46, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 73, 110, 99, 114, 101, 97, 115, 101, 32, 108
    .byte 111, 103, 103, 105, 110, 103, 32, 118, 101, 114, 98, 111, 115, 105, 116, 121
    .byte 32, 40, 45, 118, 44, 32, 45, 118, 118, 41, 10, 32, 32, 45, 113, 44
    .byte 32, 45, 45, 113, 117, 105, 101, 116, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 81, 117, 105, 101, 116, 32, 109, 111, 100, 101, 32, 40, 110, 111, 32, 111
    .byte 117, 116, 112, 117, 116, 32, 101, 120, 99, 101, 112, 116, 32, 101, 114, 114
    .byte 111, 114, 115, 41, 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45
    .byte 99, 111, 108, 111, 114, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 68, 105, 115, 97, 98, 108
    .byte 101, 32, 99, 111, 108, 111, 114, 101, 100, 32, 111, 117, 116, 112, 117, 116
    .byte 10, 32, 32, 45, 104, 44, 32, 45, 45, 104, 101, 108, 112, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 80, 114, 105, 110, 116, 32, 104, 101, 108, 112
    .byte 10, 77, 97, 110, 97, 103, 101, 32, 108, 97, 98, 101, 108, 115, 10, 10
    .byte 85, 115, 97, 103, 101, 58, 32, 98, 114, 32, 108, 97, 98, 101, 108, 32
    .byte 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 60, 67, 79, 77, 77, 65
    .byte 78, 68, 62, 10, 10, 67, 111, 109, 109, 97, 110, 100, 115, 58, 10, 32
    .byte 32, 97, 100, 100, 32, 32, 32, 32, 32, 32, 32, 65, 100, 100, 32, 108
    .byte 97, 98, 101, 108, 40, 115, 41, 32, 116, 111, 32, 105, 115, 115, 117, 101
    .byte 40, 115, 41, 10, 32, 32, 114, 101, 109, 111, 118, 101, 32, 32, 32, 32
    .byte 82, 101, 109, 111, 118, 101, 32, 108, 97, 98, 101, 108, 40, 115, 41, 32
    .byte 102, 114, 111, 109, 32, 105, 115, 115, 117, 101, 40, 115, 41, 10, 32, 32
    .byte 108, 105, 115, 116, 32, 32, 32, 32, 32, 32, 76, 105, 115, 116, 32, 108
    .byte 97, 98, 101, 108, 115, 32, 102, 111, 114, 32, 97, 110, 32, 105, 115, 115
    .byte 117, 101, 32, 111, 114, 32, 97, 108, 108, 32, 117, 110, 105, 113, 117, 101
    .byte 32, 108, 97, 98, 101, 108, 115, 10, 32, 32, 108, 105, 115, 116, 45, 97
    .byte 108, 108, 32, 32, 76, 105, 115, 116, 32, 97, 108, 108, 32, 117, 110, 105
    .byte 113, 117, 101, 32, 108, 97, 98, 101, 108, 115, 32, 119, 105, 116, 104, 32
    .byte 99, 111, 117, 110, 116, 115, 10, 32, 32, 114, 101, 110, 97, 109, 101, 32
    .byte 32, 32, 32, 82, 101, 110, 97, 109, 101, 32, 97, 32, 108, 97, 98, 101
    .byte 108, 32, 97, 99, 114, 111, 115, 115, 32, 97, 108, 108, 32, 105, 115, 115
    .byte 117, 101, 115, 10, 32, 32, 104, 101, 108, 112, 32, 32, 32, 32, 32, 32
    .byte 80, 114, 105, 110, 116, 32, 116, 104, 105, 115, 32, 109, 101, 115, 115, 97
    .byte 103, 101, 32, 111, 114, 32, 116, 104, 101, 32, 104, 101, 108, 112, 32, 111
    .byte 102, 32, 116, 104, 101, 32, 103, 105, 118, 101, 110, 32, 115, 117, 98, 99
    .byte 111, 109, 109, 97, 110, 100, 40, 115, 41, 10, 10, 79, 112, 116, 105, 111
    .byte 110, 115, 58, 10, 32, 32, 32, 32, 32, 32, 45, 45, 100, 98, 32, 60
    .byte 68, 66, 62, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 68, 97, 116, 97, 98, 97, 115
    .byte 101, 32, 112, 97, 116, 104, 32, 40, 97, 117, 116, 111, 45, 100, 105, 115
    .byte 99, 111, 118, 101, 114, 32, 46, 98, 101, 97, 100, 115, 47, 42, 46, 100
    .byte 98, 32, 105, 102, 32, 110, 111, 116, 32, 115, 101, 116, 59, 32, 101, 110
    .byte 118, 58, 32, 66, 69, 65, 68, 83, 95, 68, 66, 41, 10, 32, 32, 32
    .byte 32, 32, 32, 45, 45, 97, 99, 116, 111, 114, 32, 60, 65, 67, 84, 79
    .byte 82, 62, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 65, 99, 116, 111, 114, 32, 110, 97, 109, 101, 32, 102, 111, 114
    .byte 32, 97, 117, 100, 105, 116, 32, 116, 114, 97, 105, 108, 10, 32, 32, 32
    .byte 32, 32, 32, 45, 45, 106, 115, 111, 110, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 79, 117, 116, 112, 117, 116, 32, 97, 115, 32, 74, 83, 79, 78
    .byte 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 100, 97, 101, 109
    .byte 111, 110, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 70, 111, 114, 99, 101, 32, 100, 105, 114, 101
    .byte 99, 116, 32, 109, 111, 100, 101, 32, 40, 110, 111, 32, 100, 97, 101, 109
    .byte 111, 110, 41, 32, 45, 32, 101, 102, 102, 101, 99, 116, 105, 118, 101, 108
    .byte 121, 32, 110, 111, 45, 111, 112, 32, 105, 110, 32, 98, 114, 32, 118, 49
    .byte 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 97, 117, 116, 111
    .byte 45, 102, 108, 117, 115, 104, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 83, 107, 105, 112, 32, 97, 117, 116, 111, 32
    .byte 74, 83, 79, 78, 76, 32, 101, 120, 112, 111, 114, 116, 10, 32, 32, 32
    .byte 32, 32, 32, 45, 45, 110, 111, 45, 97, 117, 116, 111, 45, 105, 109, 112
    .byte 111, 114, 116, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 83, 107, 105, 112, 32, 97, 117, 116, 111, 32, 105, 109, 112, 111
    .byte 114, 116, 32, 99, 104, 101, 99, 107, 10, 32, 32, 32, 32, 32, 32, 45
    .byte 45, 97, 108, 108, 111, 119, 45, 115, 116, 97, 108, 101, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 65, 108
    .byte 108, 111, 119, 32, 115, 116, 97, 108, 101, 32, 68, 66, 32, 40, 98, 121
    .byte 112, 97, 115, 115, 32, 102, 114, 101, 115, 104, 110, 101, 115, 115, 32, 99
    .byte 104, 101, 99, 107, 32, 119, 97, 114, 110, 105, 110, 103, 41, 10, 32, 32
    .byte 32, 32, 32, 32, 45, 45, 108, 111, 99, 107, 45, 116, 105, 109, 101, 111
    .byte 117, 116, 32, 60, 76, 79, 67, 75, 95, 84, 73, 77, 69, 79, 85, 84
    .byte 62, 32, 32, 96, 83, 81, 76, 105, 116, 101, 96, 32, 98, 117, 115, 121
    .byte 47, 119, 114, 105, 116, 101, 45, 108, 111, 99, 107, 32, 116, 105, 109, 101
    .byte 111, 117, 116, 32, 105, 110, 32, 109, 115, 10, 32, 32, 32, 32, 32, 32
    .byte 45, 45, 110, 111, 45, 100, 98, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 74
    .byte 83, 79, 78, 76, 45, 111, 110, 108, 121, 32, 109, 111, 100, 101, 32, 40
    .byte 110, 111, 32, 68, 66, 32, 99, 111, 110, 110, 101, 99, 116, 105, 111, 110
    .byte 41, 10, 32, 32, 45, 118, 44, 32, 45, 45, 118, 101, 114, 98, 111, 115
    .byte 101, 46, 46, 46, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 73, 110, 99, 114, 101, 97, 115, 101, 32
    .byte 108, 111, 103, 103, 105, 110, 103, 32, 118, 101, 114, 98, 111, 115, 105, 116
    .byte 121, 32, 40, 45, 118, 44, 32, 45, 118, 118, 41, 10, 32, 32, 45, 113
    .byte 44, 32, 45, 45, 113, 117, 105, 101, 116, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 81, 117, 105, 101, 116, 32, 109, 111, 100, 101, 32, 40, 110, 111, 32
    .byte 111, 117, 116, 112, 117, 116, 32, 101, 120, 99, 101, 112, 116, 32, 101, 114
    .byte 114, 111, 114, 115, 41, 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111
    .byte 45, 99, 111, 108, 111, 114, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 68, 105, 115, 97, 98
    .byte 108, 101, 32, 99, 111, 108, 111, 114, 101, 100, 32, 111, 117, 116, 112, 117
    .byte 116, 10, 32, 32, 45, 104, 44, 32, 45, 45, 104, 101, 108, 112, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 80, 114, 105, 110, 116, 32, 104, 101, 108
    .byte 112, 10, 77, 97, 110, 97, 103, 101, 32, 115, 97, 118, 101, 100, 32, 113
    .byte 117, 101, 114, 105, 101, 115, 10, 10, 85, 115, 97, 103, 101, 58, 32, 98
    .byte 114, 32, 113, 117, 101, 114, 121, 32, 91, 79, 80, 84, 73, 79, 78, 83
    .byte 93, 32, 60, 67, 79, 77, 77, 65, 78, 68, 62, 10, 10, 67, 111, 109
    .byte 109, 97, 110, 100, 115, 58, 10, 32, 32, 115, 97, 118, 101, 32, 32, 32
    .byte 32, 83, 97, 118, 101, 32, 99, 117, 114, 114, 101, 110, 116, 32, 102, 105
    .byte 108, 116, 101, 114, 32, 115, 101, 116, 32, 97, 115, 32, 97, 32, 110, 97
    .byte 109, 101, 100, 32, 113, 117, 101, 114, 121, 10, 32, 32, 114, 117, 110, 32
    .byte 32, 32, 32, 32, 82, 117, 110, 32, 97, 32, 115, 97, 118, 101, 100, 32
    .byte 113, 117, 101, 114, 121, 10, 32, 32, 108, 105, 115, 116, 32, 32, 32, 32
    .byte 76, 105, 115, 116, 32, 97, 108, 108, 32, 115, 97, 118, 101, 100, 32, 113
    .byte 117, 101, 114, 105, 101, 115, 10, 32, 32, 100, 101, 108, 101, 116, 101, 32
    .byte 32, 68, 101, 108, 101, 116, 101, 32, 97, 32, 115, 97, 118, 101, 100, 32
    .byte 113, 117, 101, 114, 121, 10, 32, 32, 104, 101, 108, 112, 32, 32, 32, 32
    .byte 80, 114, 105, 110, 116, 32, 116, 104, 105, 115, 32, 109, 101, 115, 115, 97
    .byte 103, 101, 32, 111, 114, 32, 116, 104, 101, 32, 104, 101, 108, 112, 32, 111
    .byte 102, 32, 116, 104, 101, 32, 103, 105, 118, 101, 110, 32, 115, 117, 98, 99
    .byte 111, 109, 109, 97, 110, 100, 40, 115, 41, 10, 10, 79, 112, 116, 105, 111
    .byte 110, 115, 58, 10, 32, 32, 32, 32, 32, 32, 45, 45, 100, 98, 32, 60
    .byte 68, 66, 62, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 68, 97, 116, 97, 98, 97, 115
    .byte 101, 32, 112, 97, 116, 104, 32, 40, 97, 117, 116, 111, 45, 100, 105, 115
    .byte 99, 111, 118, 101, 114, 32, 46, 98, 101, 97, 100, 115, 47, 42, 46, 100
    .byte 98, 32, 105, 102, 32, 110, 111, 116, 32, 115, 101, 116, 59, 32, 101, 110
    .byte 118, 58, 32, 66, 69, 65, 68, 83, 95, 68, 66, 41, 10, 32, 32, 32
    .byte 32, 32, 32, 45, 45, 97, 99, 116, 111, 114, 32, 60, 65, 67, 84, 79
    .byte 82, 62, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 65, 99, 116, 111, 114, 32, 110, 97, 109, 101, 32, 102, 111, 114
    .byte 32, 97, 117, 100, 105, 116, 32, 116, 114, 97, 105, 108, 10, 32, 32, 32
    .byte 32, 32, 32, 45, 45, 106, 115, 111, 110, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 79, 117, 116, 112, 117, 116, 32, 97, 115, 32, 74, 83, 79, 78
    .byte 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 100, 97, 101, 109
    .byte 111, 110, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 70, 111, 114, 99, 101, 32, 100, 105, 114, 101
    .byte 99, 116, 32, 109, 111, 100, 101, 32, 40, 110, 111, 32, 100, 97, 101, 109
    .byte 111, 110, 41, 32, 45, 32, 101, 102, 102, 101, 99, 116, 105, 118, 101, 108
    .byte 121, 32, 110, 111, 45, 111, 112, 32, 105, 110, 32, 98, 114, 32, 118, 49
    .byte 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 97, 117, 116, 111
    .byte 45, 102, 108, 117, 115, 104, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 83, 107, 105, 112, 32, 97, 117, 116, 111, 32
    .byte 74, 83, 79, 78, 76, 32, 101, 120, 112, 111, 114, 116, 10, 32, 32, 32
    .byte 32, 32, 32, 45, 45, 110, 111, 45, 97, 117, 116, 111, 45, 105, 109, 112
    .byte 111, 114, 116, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 83, 107, 105, 112, 32, 97, 117, 116, 111, 32, 105, 109, 112, 111
    .byte 114, 116, 32, 99, 104, 101, 99, 107, 10, 32, 32, 32, 32, 32, 32, 45
    .byte 45, 97, 108, 108, 111, 119, 45, 115, 116, 97, 108, 101, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 65, 108
    .byte 108, 111, 119, 32, 115, 116, 97, 108, 101, 32, 68, 66, 32, 40, 98, 121
    .byte 112, 97, 115, 115, 32, 102, 114, 101, 115, 104, 110, 101, 115, 115, 32, 99
    .byte 104, 101, 99, 107, 32, 119, 97, 114, 110, 105, 110, 103, 41, 10, 32, 32
    .byte 32, 32, 32, 32, 45, 45, 108, 111, 99, 107, 45, 116, 105, 109, 101, 111
    .byte 117, 116, 32, 60, 76, 79, 67, 75, 95, 84, 73, 77, 69, 79, 85, 84
    .byte 62, 32, 32, 96, 83, 81, 76, 105, 116, 101, 96, 32, 98, 117, 115, 121
    .byte 47, 119, 114, 105, 116, 101, 45, 108, 111, 99, 107, 32, 116, 105, 109, 101
    .byte 111, 117, 116, 32, 105, 110, 32, 109, 115, 10, 32, 32, 32, 32, 32, 32
    .byte 45, 45, 110, 111, 45, 100, 98, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 74
    .byte 83, 79, 78, 76, 45, 111, 110, 108, 121, 32, 109, 111, 100, 101, 32, 40
    .byte 110, 111, 32, 68, 66, 32, 99, 111, 110, 110, 101, 99, 116, 105, 111, 110
    .byte 41, 10, 32, 32, 45, 118, 44, 32, 45, 45, 118, 101, 114, 98, 111, 115
    .byte 101, 46, 46, 46, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 73, 110, 99, 114, 101, 97, 115, 101, 32
    .byte 108, 111, 103, 103, 105, 110, 103, 32, 118, 101, 114, 98, 111, 115, 105, 116
    .byte 121, 32, 40, 45, 118, 44, 32, 45, 118, 118, 41, 10, 32, 32, 45, 113
    .byte 44, 32, 45, 45, 113, 117, 105, 101, 116, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 81, 117, 105, 101, 116, 32, 109, 111, 100, 101, 32, 40, 110, 111, 32
    .byte 111, 117, 116, 112, 117, 116, 32, 101, 120, 99, 101, 112, 116, 32, 101, 114
    .byte 114, 111, 114, 115, 41, 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111
    .byte 45, 99, 111, 108, 111, 114, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 68, 105, 115, 97, 98
    .byte 108, 101, 32, 99, 111, 108, 111, 114, 101, 100, 32, 111, 117, 116, 112, 117
    .byte 116, 10, 32, 32, 45, 104, 44, 32, 45, 45, 104, 101, 108, 112, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 80, 114, 105, 110, 116, 32, 104, 101, 108
    .byte 112, 10, 80, 114, 105, 110, 116, 32, 99, 111, 110, 99, 105, 115, 101, 32
    .byte 105, 110, 45, 116, 111, 111, 108, 32, 100, 111, 99, 115, 32, 102, 111, 114
    .byte 32, 97, 117, 116, 111, 109, 97, 116, 105, 111, 110, 32, 97, 103, 101, 110
    .byte 116, 115, 10, 10, 85, 115, 97, 103, 101, 58, 32, 98, 114, 32, 114, 111
    .byte 98, 111, 116, 45, 100, 111, 99, 115, 32, 91, 79, 80, 84, 73, 79, 78
    .byte 83, 93, 32, 60, 67, 79, 77, 77, 65, 78, 68, 62, 10, 10, 67, 111
    .byte 109, 109, 97, 110, 100, 115, 58, 10, 32, 32, 103, 117, 105, 100, 101, 32
    .byte 32, 80, 114, 105, 110, 116, 32, 116, 104, 101, 32, 99, 111, 110, 99, 105
    .byte 115, 101, 32, 97, 103, 101, 110, 116, 32, 103, 117, 105, 100, 101, 10, 32
    .byte 32, 104, 101, 108, 112, 32, 32, 32, 80, 114, 105, 110, 116, 32, 116, 104
    .byte 105, 115, 32, 109, 101, 115, 115, 97, 103, 101, 32, 111, 114, 32, 116, 104
    .byte 101, 32, 104, 101, 108, 112, 32, 111, 102, 32, 116, 104, 101, 32, 103, 105
    .byte 118, 101, 110, 32, 115, 117, 98, 99, 111, 109, 109, 97, 110, 100, 40, 115
    .byte 41, 10, 10, 79, 112, 116, 105, 111, 110, 115, 58, 10, 32, 32, 32, 32
    .byte 32, 32, 45, 45, 100, 98, 32, 60, 68, 66, 62, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 68, 97, 116, 97, 98, 97, 115, 101, 32, 112, 97, 116, 104, 32, 40
    .byte 97, 117, 116, 111, 45, 100, 105, 115, 99, 111, 118, 101, 114, 32, 46, 98
    .byte 101, 97, 100, 115, 47, 42, 46, 100, 98, 32, 105, 102, 32, 110, 111, 116
    .byte 32, 115, 101, 116, 59, 32, 101, 110, 118, 58, 32, 66, 69, 65, 68, 83
    .byte 95, 68, 66, 41, 10, 32, 32, 32, 32, 32, 32, 45, 45, 97, 99, 116
    .byte 111, 114, 32, 60, 65, 67, 84, 79, 82, 62, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 65, 99, 116, 111, 114, 32
    .byte 110, 97, 109, 101, 32, 102, 111, 114, 32, 97, 117, 100, 105, 116, 32, 116
    .byte 114, 97, 105, 108, 10, 32, 32, 32, 32, 32, 32, 45, 45, 106, 115, 111
    .byte 110, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 79, 117, 116, 112, 117, 116
    .byte 32, 97, 115, 32, 74, 83, 79, 78, 10, 32, 32, 32, 32, 32, 32, 45
    .byte 45, 110, 111, 45, 100, 97, 101, 109, 111, 110, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 70, 111
    .byte 114, 99, 101, 32, 100, 105, 114, 101, 99, 116, 32, 109, 111, 100, 101, 32
    .byte 40, 110, 111, 32, 100, 97, 101, 109, 111, 110, 41, 32, 45, 32, 101, 102
    .byte 102, 101, 99, 116, 105, 118, 101, 108, 121, 32, 110, 111, 45, 111, 112, 32
    .byte 105, 110, 32, 98, 114, 32, 118, 49, 10, 32, 32, 32, 32, 32, 32, 45
    .byte 45, 110, 111, 45, 97, 117, 116, 111, 45, 102, 108, 117, 115, 104, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 83, 107
    .byte 105, 112, 32, 97, 117, 116, 111, 32, 74, 83, 79, 78, 76, 32, 101, 120
    .byte 112, 111, 114, 116, 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45
    .byte 97, 117, 116, 111, 45, 105, 109, 112, 111, 114, 116, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 83, 107, 105, 112, 32, 97
    .byte 117, 116, 111, 32, 105, 109, 112, 111, 114, 116, 32, 99, 104, 101, 99, 107
    .byte 10, 32, 32, 32, 32, 32, 32, 45, 45, 97, 108, 108, 111, 119, 45, 115
    .byte 116, 97, 108, 101, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 65, 108, 108, 111, 119, 32, 115, 116, 97, 108
    .byte 101, 32, 68, 66, 32, 40, 98, 121, 112, 97, 115, 115, 32, 102, 114, 101
    .byte 115, 104, 110, 101, 115, 115, 32, 99, 104, 101, 99, 107, 32, 119, 97, 114
    .byte 110, 105, 110, 103, 41, 10, 32, 32, 32, 32, 32, 32, 45, 45, 108, 111
    .byte 99, 107, 45, 116, 105, 109, 101, 111, 117, 116, 32, 60, 76, 79, 67, 75
    .byte 95, 84, 73, 77, 69, 79, 85, 84, 62, 32, 32, 96, 83, 81, 76, 105
    .byte 116, 101, 96, 32, 98, 117, 115, 121, 47, 119, 114, 105, 116, 101, 45, 108
    .byte 111, 99, 107, 32, 116, 105, 109, 101, 111, 117, 116, 32, 105, 110, 32, 109
    .byte 115, 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 100, 98, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 74, 83, 79, 78, 76, 45, 111, 110, 108
    .byte 121, 32, 109, 111, 100, 101, 32, 40, 110, 111, 32, 68, 66, 32, 99, 111
    .byte 110, 110, 101, 99, 116, 105, 111, 110, 41, 10, 32, 32, 45, 118, 44, 32
    .byte 45, 45, 118, 101, 114, 98, 111, 115, 101, 46, 46, 46, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 73
    .byte 110, 99, 114, 101, 97, 115, 101, 32, 108, 111, 103, 103, 105, 110, 103, 32
    .byte 118, 101, 114, 98, 111, 115, 105, 116, 121, 32, 40, 45, 118, 44, 32, 45
    .byte 118, 118, 41, 10, 32, 32, 45, 113, 44, 32, 45, 45, 113, 117, 105, 101
    .byte 116, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 81, 117, 105, 101, 116, 32, 109
    .byte 111, 100, 101, 32, 40, 110, 111, 32, 111, 117, 116, 112, 117, 116, 32, 101
    .byte 120, 99, 101, 112, 116, 32, 101, 114, 114, 111, 114, 115, 41, 10, 32, 32
    .byte 32, 32, 32, 32, 45, 45, 110, 111, 45, 99, 111, 108, 111, 114, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 68, 105, 115, 97, 98, 108, 101, 32, 99, 111, 108, 111, 114
    .byte 101, 100, 32, 111, 117, 116, 112, 117, 116, 10, 32, 32, 45, 104, 44, 32
    .byte 45, 45, 104, 101, 108, 112, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 80
    .byte 114, 105, 110, 116, 32, 104, 101, 108, 112, 10, 80, 108, 97, 110, 44, 32
    .byte 97, 112, 112, 108, 121, 44, 32, 111, 114, 32, 117, 110, 100, 111, 32, 97
    .byte 110, 32, 101, 120, 112, 108, 105, 99, 105, 116, 108, 121, 32, 114, 101, 118
    .byte 105, 101, 119, 101, 100, 32, 100, 97, 116, 97, 98, 97, 115, 101, 32, 115
    .byte 99, 104, 101, 109, 97, 32, 109, 105, 103, 114, 97, 116, 105, 111, 110, 10
    .byte 10, 85, 115, 97, 103, 101, 58, 32, 98, 114, 32, 100, 111, 99, 116, 111
    .byte 114, 32, 109, 105, 103, 114, 97, 116, 101, 45, 115, 99, 104, 101, 109, 97
    .byte 32, 91, 79, 80, 84, 73, 79, 78, 83, 93, 32, 60, 67, 79, 77, 77
    .byte 65, 78, 68, 62, 10, 10, 67, 111, 109, 109, 97, 110, 100, 115, 58, 10
    .byte 32, 32, 114, 101, 99, 111, 118, 101, 114, 32, 32, 66, 97, 99, 107, 32
    .byte 117, 112, 32, 116, 104, 101, 32, 99, 111, 109, 112, 108, 101, 116, 101, 32
    .byte 102, 97, 109, 105, 108, 121, 32, 97, 110, 100, 32, 114, 101, 99, 111, 118
    .byte 101, 114, 32, 101, 110, 103, 105, 110, 101, 32, 114, 101, 97, 100, 32, 97
    .byte 100, 109, 105, 115, 115, 105, 111, 110, 32, 119, 105, 116, 104, 111, 117, 116
    .byte 32, 99, 104, 97, 110, 103, 105, 110, 103, 32, 115, 99, 104, 101, 109, 97
    .byte 10, 32, 32, 112, 108, 97, 110, 32, 32, 32, 32, 32, 73, 110, 115, 112
    .byte 101, 99, 116, 32, 116, 104, 101, 32, 108, 105, 118, 101, 32, 100, 97, 116
    .byte 97, 98, 97, 115, 101, 32, 97, 110, 100, 32, 101, 109, 105, 116, 32, 97
    .byte 32, 116, 111, 107, 101, 110, 32, 98, 111, 117, 110, 100, 32, 116, 111, 32
    .byte 105, 116, 115, 32, 101, 120, 97, 99, 116, 32, 102, 105, 108, 101, 45, 102
    .byte 97, 109, 105, 108, 121, 32, 115, 116, 97, 116, 101, 10, 32, 32, 97, 112
    .byte 112, 108, 121, 32, 32, 32, 32, 65, 112, 112, 108, 121, 32, 116, 104, 101
    .byte 32, 114, 101, 118, 105, 101, 119, 101, 100, 32, 109, 105, 103, 114, 97, 116
    .byte 105, 111, 110, 32, 111, 110, 108, 121, 32, 119, 104, 101, 110, 32, 116, 104
    .byte 101, 32, 108, 105, 118, 101, 32, 115, 116, 97, 116, 101, 32, 115, 116, 105
    .byte 108, 108, 32, 109, 97, 116, 99, 104, 101, 115, 32, 97, 32, 112, 108, 97
    .byte 110, 32, 116, 111, 107, 101, 110, 10, 32, 32, 117, 110, 100, 111, 32, 32
    .byte 32, 32, 32, 82, 101, 115, 116, 111, 114, 101, 32, 116, 104, 101, 32, 101
    .byte 120, 97, 99, 116, 32, 112, 114, 101, 45, 109, 105, 103, 114, 97, 116, 105
    .byte 111, 110, 32, 100, 97, 116, 97, 98, 97, 115, 101, 32, 102, 97, 109, 105
    .byte 108, 121, 32, 102, 114, 111, 109, 32, 97, 32, 99, 111, 109, 112, 108, 101
    .byte 116, 101, 100, 32, 114, 117, 110, 10, 32, 32, 104, 101, 97, 108, 32, 32
    .byte 32, 32, 32, 85, 112, 103, 114, 97, 100, 101, 32, 97, 32, 100, 97, 116
    .byte 97, 98, 97, 115, 101, 32, 108, 101, 102, 116, 32, 111, 110, 32, 97, 110
    .byte 32, 111, 108, 100, 101, 114, 32, 115, 99, 104, 101, 109, 97, 32, 40, 97
    .byte 110, 121, 32, 118, 101, 114, 115, 105, 111, 110, 44, 32, 105, 110, 99, 108
    .byte 117, 100, 105, 110, 103, 32, 116, 104, 101, 32, 117, 110, 118, 101, 114, 115
    .byte 105, 111, 110, 101, 100, 32, 115, 99, 104, 101, 109, 97, 32, 48, 32, 111
    .byte 102, 32, 101, 97, 114, 108, 121, 32, 98, 114, 32, 97, 110, 100, 32, 71
    .byte 111, 32, 98, 100, 41, 44, 32, 107, 101, 101, 112, 105, 110, 103, 32, 97
    .byte 32, 98, 97, 99, 107, 117, 112, 10, 32, 32, 104, 101, 108, 112, 32, 32
    .byte 32, 32, 32, 80, 114, 105, 110, 116, 32, 116, 104, 105, 115, 32, 109, 101
    .byte 115, 115, 97, 103, 101, 32, 111, 114, 32, 116, 104, 101, 32, 104, 101, 108
    .byte 112, 32, 111, 102, 32, 116, 104, 101, 32, 103, 105, 118, 101, 110, 32, 115
    .byte 117, 98, 99, 111, 109, 109, 97, 110, 100, 40, 115, 41, 10, 10, 79, 112
    .byte 116, 105, 111, 110, 115, 58, 10, 32, 32, 32, 32, 32, 32, 45, 45, 100
    .byte 98, 32, 60, 68, 66, 62, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 68, 97, 116, 97
    .byte 98, 97, 115, 101, 32, 112, 97, 116, 104, 32, 40, 97, 117, 116, 111, 45
    .byte 100, 105, 115, 99, 111, 118, 101, 114, 32, 46, 98, 101, 97, 100, 115, 47
    .byte 42, 46, 100, 98, 32, 105, 102, 32, 110, 111, 116, 32, 115, 101, 116, 59
    .byte 32, 101, 110, 118, 58, 32, 66, 69, 65, 68, 83, 95, 68, 66, 41, 10
    .byte 32, 32, 32, 32, 32, 32, 45, 45, 97, 99, 116, 111, 114, 32, 60, 65
    .byte 67, 84, 79, 82, 62, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 65, 99, 116, 111, 114, 32, 110, 97, 109, 101, 32
    .byte 102, 111, 114, 32, 97, 117, 100, 105, 116, 32, 116, 114, 97, 105, 108, 10
    .byte 32, 32, 32, 32, 32, 32, 45, 45, 106, 115, 111, 110, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 79, 117, 116, 112, 117, 116, 32, 97, 115, 32, 74
    .byte 83, 79, 78, 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 100
    .byte 97, 101, 109, 111, 110, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 70, 111, 114, 99, 101, 32, 100
    .byte 105, 114, 101, 99, 116, 32, 109, 111, 100, 101, 32, 40, 110, 111, 32, 100
    .byte 97, 101, 109, 111, 110, 41, 32, 45, 32, 101, 102, 102, 101, 99, 116, 105
    .byte 118, 101, 108, 121, 32, 110, 111, 45, 111, 112, 32, 105, 110, 32, 98, 114
    .byte 32, 118, 49, 10, 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 97
    .byte 117, 116, 111, 45, 102, 108, 117, 115, 104, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 83, 107, 105, 112, 32, 97, 117
    .byte 116, 111, 32, 74, 83, 79, 78, 76, 32, 101, 120, 112, 111, 114, 116, 10
    .byte 32, 32, 32, 32, 32, 32, 45, 45, 110, 111, 45, 97, 117, 116, 111, 45
    .byte 105, 109, 112, 111, 114, 116, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 83, 107, 105, 112, 32, 97, 117, 116, 111, 32, 105
    .byte 109, 112, 111, 114, 116, 32, 99, 104, 101, 99, 107, 10, 32, 32, 32, 32
    .byte 32, 32, 45, 45, 97, 108, 108, 111, 119, 45, 115, 116, 97, 108, 101, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 65, 108, 108, 111, 119, 32, 115, 116, 97, 108, 101, 32, 68, 66, 32
    .byte 40, 98, 121, 112, 97, 115, 115, 32, 102, 114, 101, 115, 104, 110, 101, 115
    .byte 115, 32, 99, 104, 101, 99, 107, 32, 119, 97, 114, 110, 105, 110, 103, 41
    .byte 10, 32, 32, 32, 32, 32, 32, 45, 45, 108, 111, 99, 107, 45, 116, 105
    .byte 109, 101, 111, 117, 116, 32, 60, 76, 79, 67, 75, 95, 84, 73, 77, 69
    .byte 79, 85, 84, 62, 32, 32, 96, 83, 81, 76, 105, 116, 101, 96, 32, 98
    .byte 117, 115, 121, 47, 119, 114, 105, 116, 101, 45, 108, 111, 99, 107, 32, 116
    .byte 105, 109, 101, 111, 117, 116, 32, 105, 110, 32, 109, 115, 10, 32, 32, 32
    .byte 32, 32, 32, 45, 45, 110, 111, 45, 100, 98, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 74, 83, 79, 78, 76, 45, 111, 110, 108, 121, 32, 109, 111, 100
    .byte 101, 32, 40, 110, 111, 32, 68, 66, 32, 99, 111, 110, 110, 101, 99, 116
    .byte 105, 111, 110, 41, 10, 32, 32, 45, 118, 44, 32, 45, 45, 118, 101, 114
    .byte 98, 111, 115, 101, 46, 46, 46, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 73, 110, 99, 114, 101, 97
    .byte 115, 101, 32, 108, 111, 103, 103, 105, 110, 103, 32, 118, 101, 114, 98, 111
    .byte 115, 105, 116, 121, 32, 40, 45, 118, 44, 32, 45, 118, 118, 41, 10, 32
    .byte 32, 45, 113, 44, 32, 45, 45, 113, 117, 105, 101, 116, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 81, 117, 105, 101, 116, 32, 109, 111, 100, 101, 32, 40
    .byte 110, 111, 32, 111, 117, 116, 112, 117, 116, 32, 101, 120, 99, 101, 112, 116
    .byte 32, 101, 114, 114, 111, 114, 115, 41, 10, 32, 32, 32, 32, 32, 32, 45
    .byte 45, 110, 111, 45, 99, 111, 108, 111, 114, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 68, 105
    .byte 115, 97, 98, 108, 101, 32, 99, 111, 108, 111, 114, 101, 100, 32, 111, 117
    .byte 116, 112, 117, 116, 10, 32, 32, 45, 104, 44, 32, 45, 45, 104, 101, 108
    .byte 112, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32
    .byte 32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 80, 114, 105, 110, 116, 32
    .byte 104, 101, 108, 112, 10
.endm

.macro LINE_UCMD_TABLE
    .short 665, 688, 0, 0, 0
    .byte 0, 6
    .short 0, 52, 0, 14, 0
    .byte 0, 0
    .long 0, 3605
    .short 772, 792, 0, 0, 0
    .byte 0, 1
    .short 52, 0, 14, 19, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 821, 850, 0, 0, 0
    .byte 0, 7
    .short 52, 6, 33, 13, 0
    .byte 0, 1
    .long 3605, 1394
    .short 1036, 1057, 0, 0, 3
    .byte 0, 1
    .short 58, 0, 46, 22, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 1105, 1131, 0, 0, 6
    .byte 0, 1
    .short 58, 0, 68, 16, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 1178, 1210, 0, 0, 6
    .byte 0, 7
    .short 58, 5, 84, 13, 0
    .byte 0, 2
    .long 4999, 1389
    .short 1321, 1344, 0, 0, 6
    .byte 0, 1
    .short 63, 0, 97, 17, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 1647, 1675, 1638, 0, 6
    .byte 0, 1
    .short 63, 0, 114, 24, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 1689, 1726, 1684, 0, 6
    .byte 0, 5
    .short 63, 3, 138, 14, 0
    .byte 0, 3
    .long 4294967295, 0
    .short 1803, 1836, 1763, 0, 6
    .byte 5, 1
    .short 66, 0, 152, 14, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 1875, 1905, 0, 0, 11
    .byte 0, 7
    .short 66, 9, 166, 13, 0
    .byte 0, 4
    .long 6388, 1389
    .short 1915, 1951, 0, 0, 11
    .byte 0, 7
    .short 75, 2, 179, 13, 0
    .byte 0, 5
    .long 7777, 1184
    .short 2337, 2356, 0, 0, 16
    .byte 0, 1
    .short 77, 0, 192, 28, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 2928, 2956, 2920, 0, 16
    .byte 0, 1
    .short 77, 0, 220, 39, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 2988, 3016, 1638, 0, 16
    .byte 0, 1
    .short 77, 0, 259, 19, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 3089, 3118, 1638, 0, 16
    .byte 0, 1
    .short 77, 0, 278, 19, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 3150, 3177, 0, 0, 16
    .byte 0, 7
    .short 77, 8, 297, 13, 0
    .byte 0, 6
    .long 8961, 1355
    .short 3661, 3691, 0, 0, 16
    .byte 0, 5
    .short 85, 9, 310, 30, 0
    .byte 0, 7
    .long 4294967295, 0
    .short 3716, 3744, 0, 0, 16
    .byte 0, 7
    .short 94, 3, 340, 13, 0
    .byte 0, 9
    .long 10316, 1221
    .short 3759, 3787, 0, 0, 16
    .byte 0, 7
    .short 97, 3, 353, 13, 0
    .byte 0, 10
    .long 11537, 1280
    .short 3869, 3896, 3861, 0, 16
    .byte 0, 1
    .short 100, 0, 366, 17, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 3924, 3955, 0, 0, 16
    .byte 0, 5
    .short 100, 5, 383, 13, 0
    .byte 0, 11
    .long 4294967295, 0
    .short 4039, 4057, 0, 0, 16
    .byte 0, 1
    .short 105, 0, 396, 17, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 4118, 4136, 0, 0, 16
    .byte 0, 1
    .short 105, 0, 413, 16, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 4160, 4189, 0, 0, 16
    .byte 0, 7
    .short 105, 6, 429, 13, 0
    .byte 0, 12
    .long 12817, 1297
    .short 4198, 4225, 1638, 0, 16
    .byte 0, 1
    .short 111, 0, 442, 15, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 4625, 4643, 0, 0, 20
    .byte 0, 1
    .short 111, 0, 457, 41, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 4675, 4696, 0, 0, 20
    .byte 0, 1
    .short 111, 0, 498, 16, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 4718, 4744, 4707, 0, 20
    .byte 0, 1
    .short 111, 0, 514, 19, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 4758, 4787, 0, 0, 20
    .byte 0, 7
    .short 111, 5, 533, 13, 0
    .byte 0, 13
    .long 14114, 1216
    .short 4920, 4939, 0, 0, 26
    .byte 0, 1
    .short 116, 0, 546, 31, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 4948, 4977, 1638, 0, 26
    .byte 0, 1
    .short 116, 0, 577, 18, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 4993, 5027, 0, 0, 26
    .byte 0, 7
    .short 116, 2, 595, 13, 0
    .byte 0, 14
    .long 15330, 1144
    .short 5151, 5174, 0, 0, 29
    .byte 0, 1
    .short 118, 0, 608, 19, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 5352, 5381, 5187, 0, 32
    .byte 14, 1
    .short 118, 0, 627, 15, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 5399, 5427, 5391, 0, 50
    .byte 0, 0
    .short 118, 0, 642, 41, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 5455, 5482, 1638, 0, 53
    .byte 0, 1
    .short 118, 0, 683, 17, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 5509, 5528, 0, 0, 53
    .byte 0, 1
    .short 118, 0, 700, 15, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 5632, 5651, 0, 0, 56
    .byte 0, 1
    .short 118, 0, 715, 23, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 5660, 5680, 0, 0, 59
    .byte 0, 1
    .short 118, 0, 738, 23, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 6424, 6442, 0, 0, 59
    .byte 0, 1
    .short 118, 0, 761, 39, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 6450, 6480, 1638, 0, 59
    .byte 0, 1
    .short 118, 0, 800, 18, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 6984, 7013, 1638, 0, 59
    .byte 0, 1
    .short 118, 0, 818, 48, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 7113, 7137, 0, 0, 59
    .byte 0, 1
    .short 118, 0, 866, 18, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 7171, 7192, 0, 0, 59
    .byte 0, 1
    .short 118, 0, 884, 17, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 7217, 7238, 0, 0, 59
    .byte 0, 1
    .short 118, 0, 901, 15, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 7249, 7268, 0, 0, 59
    .byte 0, 1
    .short 118, 0, 916, 13, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 7481, 7507, 0, 0, 59
    .byte 0, 1
    .short 118, 0, 929, 22, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 7543, 7575, 0, 0, 59
    .byte 0, 1
    .short 118, 0, 951, 15, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 7608, 7644, 7597, 0, 59
    .byte 0, 1
    .short 118, 0, 966, 15, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 7664, 7692, 7659, 0, 59
    .byte 0, 1
    .short 118, 0, 981, 13, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 7705, 7732, 0, 0, 59
    .byte 0, 1
    .short 118, 0, 994, 14, 0
    .byte 0, 255
    .long 4294967295, 0
    .short 7827, 7901, 7659, 0, 59
    .byte 0, 1
    .short 118, 0, 1008, 19, 0
    .byte 2, 255
    .long 4294967295, 0
    .short 7920, 7975, 7659, 0, 59
    .byte 0, 1
    .short 118, 0, 1027, 19, 2
    .byte 1, 255
    .long 4294967295, 0
    .short 7993, 8049, 7659, 0, 59
    .byte 0, 1
    .short 118, 0, 1046, 18, 3
    .byte 1, 255
    .long 4294967295, 0
    .short 8078, 8116, 1684, 0, 59
    .byte 0, 1
    .short 118, 0, 1064, 15, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 8210, 8251, 7659, 8200, 59
    .byte 0, 1
    .short 118, 0, 1079, 16, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 8267, 8299, 7659, 0, 59
    .byte 0, 1
    .short 118, 0, 1095, 14, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 8346, 8371, 0, 0, 59
    .byte 0, 1
    .short 118, 0, 1109, 15, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 8392, 8422, 8386, 0, 59
    .byte 0, 1
    .short 118, 0, 1124, 13, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 8436, 8463, 0, 0, 62
    .byte 0, 1
    .short 118, 0, 1137, 14, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 8488, 8520, 8480, 0, 62
    .byte 0, 1
    .short 118, 0, 1151, 13, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 8534, 8567, 8386, 0, 62
    .byte 0, 1
    .short 118, 0, 1164, 13, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 8584, 8609, 0, 0, 62
    .byte 0, 1
    .short 118, 0, 1177, 13, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 8624, 8649, 0, 0, 62
    .byte 0, 1
    .short 118, 0, 1190, 13, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 8810, 8843, 0, 0, 68
    .byte 0, 1
    .short 118, 0, 1203, 20, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 8936, 8978, 8915, 8923, 68
    .byte 0, 1
    .short 118, 0, 1223, 15, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 8996, 9027, 8989, 0, 68
    .byte 0, 1
    .short 118, 0, 1238, 14, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 9041, 9086, 8915, 8923, 68
    .byte 0, 1
    .short 118, 0, 1252, 14, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 9147, 9177, 8915, 0, 74
    .byte 0, 1
    .short 118, 0, 1266, 17, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 9223, 9253, 8915, 0, 77
    .byte 0, 1
    .short 118, 0, 1283, 16, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 9295, 9319, 0, 0, 77
    .byte 0, 1
    .short 118, 0, 1299, 15, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 9333, 9366, 0, 0, 80
    .byte 0, 1
    .short 118, 0, 1314, 15, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 9389, 9420, 0, 0, 83
    .byte 0, 1
    .short 118, 0, 1329, 14, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 9441, 9468, 0, 0, 83
    .byte 0, 1
    .short 118, 0, 1343, 13, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 9485, 9508, 0, 0, 83
    .byte 0, 1
    .short 118, 0, 1356, 13, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 9530, 9564, 9521, 0, 83
    .byte 0, 1
    .short 118, 0, 1369, 14, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 9597, 9642, 0, 0, 83
    .byte 0, 7
    .short 118, 6, 1383, 13, 4
    .byte 0, 8
    .long 16474, 1643
    .short 9687, 9728, 9674, 0, 83
    .byte 0, 1
    .short 124, 0, 1396, 14, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 9776, 9801, 0, 0, 83
    .byte 0, 1
    .short 124, 0, 1410, 14, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 9816, 9849, 0, 0, 83
    .byte 0, 1
    .short 124, 0, 1424, 15, 4
    .byte 0, 255
    .long 4294967295, 0
    .short 9932, 10016, 7659, 0, 85
    .byte 0, 1
    .short 124, 0, 1439, 19, 4
    .byte 3, 255
    .long 4294967295, 0
    .short 10031, 10059, 7659, 0, 85
    .byte 0, 1
    .short 124, 0, 1458, 14, 7
    .byte 0, 255
    .long 4294967295, 0
    .short 10072, 10098, 0, 0, 85
    .byte 0, 1
    .short 124, 0, 1472, 13, 7
    .byte 0, 255
    .long 4294967295, 0
    .short 10121, 10154, 10114, 0, 85
    .byte 0, 1
    .short 124, 0, 1485, 13, 7
    .byte 0, 255
    .long 4294967295, 0
    .short 10170, 10206, 10114, 0, 85
    .byte 0, 1
    .short 124, 0, 1498, 14, 7
    .byte 0, 255
    .long 4294967295, 0
    .short 10306, 10333, 0, 0, 85
    .byte 0, 1
    .short 124, 0, 1512, 16, 7
    .byte 0, 255
    .long 4294967295, 0
    .short 10362, 10397, 10350, 0, 85
    .byte 0, 1
    .short 124, 0, 1528, 14, 7
    .byte 0, 255
    .long 4294967295, 0
    .short 10410, 10448, 10350, 0, 85
    .byte 0, 1
    .short 124, 0, 1542, 14, 7
    .byte 0, 255
    .long 4294967295, 0
    .short 10464, 10496, 3861, 0, 85
    .byte 0, 1
    .short 124, 0, 1556, 13, 7
    .byte 0, 255
    .long 4294967295, 0
    .short 10510, 10538, 0, 0, 85
    .byte 0, 1
    .short 124, 0, 1569, 13, 7
    .byte 0, 255
    .long 4294967295, 0
    .short 10578, 10626, 10556, 10567, 85
    .byte 0, 1
    .short 124, 0, 1582, 13, 7
    .byte 0, 255
    .long 4294967295, 0
    .short 10649, 10680, 10642, 0, 89
    .byte 0, 0
    .short 124, 0, 1595, 42, 7
    .byte 0, 255
    .long 4294967295, 0
    .short 10694, 10724, 10642, 0, 93
    .byte 0, 0
    .short 124, 0, 1637, 41, 7
    .byte 0, 255
    .long 4294967295, 0
    .short 10737, 10761, 0, 0, 93
    .byte 0, 1
    .short 124, 0, 1678, 13, 7
    .byte 0, 255
    .long 4294967295, 0
    .short 10775, 10808, 10642, 0, 93
    .byte 0, 1
    .short 124, 0, 1691, 13, 7
    .byte 0, 255
    .long 4294967295, 0
    .short 10824, 10854, 0, 0, 96
    .byte 0, 1
    .short 124, 0, 1704, 15, 7
    .byte 0, 255
    .long 4294967295, 0
    .short 10874, 10917, 0, 0, 96
    .byte 0, 1
    .short 124, 0, 1719, 13, 7
    .byte 0, 255
    .long 4294967295, 0
    .short 10950, 10990, 0, 0, 96
    .byte 0, 1
    .short 124, 0, 1732, 13, 7
    .byte 0, 255
    .long 4294967295, 0
    .short 11057, 11124, 0, 0, 96
    .byte 0, 1
    .short 124, 0, 1745, 14, 7
    .byte 1, 255
    .long 4294967295, 0
    .short 11155, 11204, 9521, 0, 96
    .byte 0, 1
    .short 124, 0, 1759, 14, 8
    .byte 0, 255
    .long 4294967295, 0
    .short 11268, 11308, 0, 0, 96
    .byte 0, 1
    .short 124, 0, 1773, 15, 8
    .byte 0, 255
    .long 4294967295, 0
.endm

.macro LINE_UOPT_TABLE
    .short 379, 382, 1, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 392, 398, 2, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 414, 419, 3, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 426, 436, 4, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 448, 462, 5, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 478, 493, 6, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 510, 522, 7, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 536, 549, 8, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 579, 585, 9, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 593, 601, 10, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 614, 620, 11, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 628, 637, 12, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 374, 648, 13, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 360, 655, 14, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 691, 695, 20, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 701, 708, 154, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 334, 717, 200, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 726, 732, 48, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 740, 748, 68, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 758, 764, 86, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 0
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 859, 865, 112, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 881, 890, 63, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 901, 906, 206, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 913, 918, 195, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 932, 941, 141, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 197, 963, 109, 0
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 989, 996, 89, 0
    .byte 3, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 308, 1014, 183, 3
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 1022, 1028, 163, 3
    .byte 0, 0
    .short 0
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 3
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 3
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 3
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 3
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 3
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 3
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 3
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 3
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 3
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 3
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 3
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 3
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 3
    .byte 0, 0
    .short 0
    .byte 0, 0, 0, 0
    .short 1072, 1080, 51, 3
    .byte 0, 1
    .short 0
    .byte 1, 0, 0, 0
    .short 989, 996, 89, 3
    .byte 3, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 308, 1014, 183, 6
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 1222, 1228, 173, 6
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 1244, 1254, 175, 6
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 1278, 1291, 174, 6
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 1022, 1028, 163, 6
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 1357, 1364, 149, 6
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 1382, 1401, 193, 6
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 758, 764, 86, 6
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 1432, 1445, 186, 6
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 1460, 1468, 169, 6
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 1022, 1028, 163, 6
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 1488, 1499, 24, 6
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 1519, 1527, 95, 6
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 1547, 1553, 122, 6
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 1569, 1583, 44, 6
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 1599, 1613, 45, 6
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 901, 906, 206, 6
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 1738, 1745, 132, 6
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 6
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 11
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 1976, 1979, 38, 11
    .byte 5, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 1989, 1999, 42, 16
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 2011, 2023, 41, 16
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 2037, 2045, 43, 16
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 2055, 2067, 39, 16
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 2081, 2090, 40, 16
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 314, 2101, 184, 16
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 913, 2119, 195, 16
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 932, 941, 141, 16
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 1967, 2134, 31, 16
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 2156, 2167, 196, 16
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 2180, 2195, 100, 16
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 2212, 2230, 104, 16
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 2250, 2265, 190, 16
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 2299, 2313, 76, 16
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 16
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 16
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 16
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 16
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 16
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 16
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 16
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 16
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 16
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 16
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 16
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 16
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 16
    .byte 0, 0
    .short 1
    .byte 0, 0, 0, 0
    .short 2365, 2371, 189, 16
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 913, 918, 195, 16
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 2392, 2397, 178, 16
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 932, 941, 141, 16
    .byte 0, 0
    .short 1
    .byte 1, 0, 0, 0
    .short 2416, 2428, 60, 16
    .byte 0, 1
    .short 1
    .byte 1, 0, 0, 0
    .short 2456, 2473, 61, 16
    .byte 0, 0
    .short 2
    .byte 1, 0, 0, 0
    .short 1967, 2134, 31, 16
    .byte 0, 0
    .short 2
    .byte 1, 0, 0, 0
    .short 2499, 2505, 134, 16
    .byte 0, 0
    .short 2
    .byte 1, 0, 0, 0
    .short 2521, 2528, 111, 16
    .byte 0, 0
    .short 2
    .byte 1, 0, 0, 0
    .short 2546, 2553, 136, 16
    .byte 0, 0
    .short 2
    .byte 1, 0, 0, 0
    .short 2571, 2576, 58, 16
    .byte 0, 0
    .short 2
    .byte 1, 0, 0, 0
    .short 2590, 2599, 75, 16
    .byte 0, 0
    .short 2
    .byte 1, 0, 0, 0
    .short 2621, 2625, 69, 16
    .byte 0, 0
    .short 2
    .byte 1, 0, 0, 0
    .short 139, 2637, 55, 16
    .byte 0, 0
    .short 2
    .byte 1, 0, 0, 0
    .short 2653, 2666, 81, 16
    .byte 0, 0
    .short 2
    .byte 1, 0, 0, 0
    .short 2696, 2706, 71, 16
    .byte 0, 0
    .short 2
    .byte 1, 0, 0, 0
    .short 314, 2101, 184, 16
    .byte 0, 0
    .short 2
    .byte 1, 0, 0, 0
    .short 2729, 2749, 17, 16
    .byte 0, 1
    .short 2
    .byte 1, 0, 0, 0
    .short 2793, 2807, 139, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 2839, 2853, 23, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 740, 748, 68, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 2885, 2892, 172, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 2901, 2906, 83, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 1488, 1499, 24, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 1519, 1527, 95, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 1547, 1553, 122, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 2966, 2972, 199, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 1022, 1028, 163, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 1382, 1401, 193, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 1488, 1499, 24, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 1519, 1527, 95, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 1547, 1553, 122, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 1357, 1364, 149, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 3025, 3035, 90, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 3059, 3067, 47, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 758, 764, 86, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 3077, 3082, 94, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 740, 748, 68, 16
    .byte 0, 0
    .short 3
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 16
    .byte 0, 0
    .short 3
    .byte 0, 0, 0, 0
    .short 3226, 3233, 157, 16
    .byte 0, 1
    .short 3
    .byte 1, 0, 0, 0
    .short 3242, 3257, 158, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3274, 3296, 28, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 740, 748, 68, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3320, 3333, 164, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3348, 3354, 148, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3362, 3380, 92, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3400, 3405, 130, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3422, 3427, 176, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3444, 3460, 198, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3478, 3487, 167, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3498, 3511, 168, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3532, 3537, 107, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3544, 3551, 36, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3573, 3584, 101, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3597, 3611, 103, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3627, 3641, 37, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 3795, 3799, 26, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3805, 3818, 57, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3833, 3841, 53, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3851, 3855, 67, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 283, 3966, 166, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3975, 3987, 145, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 4001, 4011, 202, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 4023, 4030, 187, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 4065, 4072, 138, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 758, 764, 86, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 4090, 4098, 33, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 913, 918, 195, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 314, 2101, 184, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 16
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 314, 2101, 184, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 913, 918, 195, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 1967, 2134, 31, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 2156, 2167, 196, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 4233, 4236, 97, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 197, 963, 109, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 4246, 4256, 110, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 2299, 2313, 76, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 932, 941, 141, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 4280, 4293, 143, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 4323, 4336, 142, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 2250, 2265, 190, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 4366, 4380, 59, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 4412, 4427, 127, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3795, 3799, 26, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 859, 865, 112, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 4461, 4468, 128, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 4486, 4491, 179, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 4505, 4513, 162, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 4523, 4532, 56, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 4543, 4551, 133, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 4561, 4566, 114, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 4573, 4580, 140, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3138, 4589, 194, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 901, 906, 206, 16
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 989, 996, 89, 16
    .byte 4, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 308, 1014, 183, 20
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 4600, 4607, 82, 20
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 4651, 4659, 64, 20
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 3222, 4669, 84, 20
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 1022, 1028, 163, 20
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 20
    .byte 0, 0
    .short 4
    .byte 0, 0, 0, 0
    .short 932, 941, 141, 20
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 913, 918, 195, 20
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 2521, 2528, 111, 20
    .byte 0, 0
    .short 4
    .byte 1, 0, 0, 0
    .short 2416, 2428, 60, 20
    .byte 0, 1
    .short 4
    .byte 1, 0, 0, 0
    .short 2546, 2553, 136, 20
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 2590, 2599, 75, 20
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 20
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 859, 865, 112, 20
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 1967, 4796, 31, 20
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 2156, 2167, 196, 20
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 197, 963, 109, 20
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 4246, 4256, 110, 20
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 2299, 2313, 76, 20
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 913, 918, 195, 20
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 932, 941, 141, 20
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 4486, 4491, 179, 20
    .byte 3, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 4834, 4851, 102, 23
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 2546, 2553, 136, 23
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 4870, 4880, 153, 23
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 163, 4892, 72, 23
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 901, 906, 206, 23
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 989, 996, 89, 23
    .byte 3, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 308, 1014, 183, 26
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 4906, 4912, 35, 26
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 1022, 1028, 163, 26
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 1357, 1364, 149, 26
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 1022, 1028, 163, 26
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 1488, 1499, 24, 26
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 1519, 1527, 95, 26
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 1547, 1553, 122, 26
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 26
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 859, 865, 112, 26
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 5041, 5057, 46, 26
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 5093, 5111, 182, 26
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 989, 996, 89, 26
    .byte 3, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 308, 1014, 183, 29
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 1022, 1028, 163, 29
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 29
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 29
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 29
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 29
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 29
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 29
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 29
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 29
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 29
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 29
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 29
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 29
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 29
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 989, 996, 89, 29
    .byte 3, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 308, 1014, 183, 32
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 32
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 32
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 32
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 32
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 32
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 32
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 32
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 32
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 32
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 32
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 32
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 32
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 32
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 314, 2101, 184, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 913, 918, 195, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 1967, 2134, 31, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 2156, 2167, 196, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 4233, 4236, 97, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 197, 963, 109, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 4246, 4256, 110, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 2299, 2313, 76, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 932, 941, 141, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 4280, 4293, 143, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 4323, 4336, 142, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 2250, 2265, 190, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 4366, 4380, 59, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 4412, 4427, 127, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 3795, 3799, 26, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 859, 865, 112, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 4461, 4468, 128, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 4486, 4491, 179, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 4505, 4513, 162, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 4523, 4532, 56, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 4543, 4551, 133, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 4561, 4566, 114, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 4573, 4580, 140, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 3138, 4589, 194, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 901, 906, 206, 46
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 989, 996, 89, 46
    .byte 4, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 308, 1014, 183, 50
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 4600, 4607, 82, 50
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 50
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 50
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 50
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 50
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 50
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 50
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 50
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 50
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 50
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 50
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 50
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 50
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 50
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 989, 996, 89, 50
    .byte 3, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 901, 906, 206, 53
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 5437, 5445, 124, 53
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 308, 1014, 183, 53
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 5490, 5495, 54, 53
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 314, 2101, 184, 53
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 53
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 2037, 2045, 43, 53
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 2011, 2023, 41, 53
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 2055, 2067, 39, 53
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 2081, 2090, 40, 53
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 5537, 5546, 18, 53
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 5557, 5569, 123, 53
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 5583, 5598, 19, 53
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 989, 996, 89, 53
    .byte 3, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 308, 1014, 183, 56
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 1022, 1028, 163, 56
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 56
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 56
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 56
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 56
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 56
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 56
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 56
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 56
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 56
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 56
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 56
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 56
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 56
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 2037, 2045, 43, 56
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 2011, 2023, 41, 56
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 2055, 2067, 39, 56
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 2081, 2090, 40, 56
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 5537, 5546, 18, 56
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 5557, 5569, 123, 56
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 5583, 5598, 19, 56
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 989, 996, 89, 56
    .byte 3, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 308, 1014, 183, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 1022, 1028, 163, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 5690, 5701, 85, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 5714, 5726, 99, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 5740, 5761, 177, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 5784, 5790, 118, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 5798, 5808, 151, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 740, 748, 68, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 314, 5820, 184, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 5829, 5837, 203, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 5847, 5866, 152, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 5887, 5912, 121, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 5939, 5945, 30, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 5953, 5972, 78, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 6002, 6020, 160, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 6051, 6071, 204, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 6101, 6121, 205, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 6153, 6172, 80, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 758, 764, 86, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 6203, 6212, 87, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 6223, 6235, 88, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 6249, 6270, 27, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 6293, 6302, 115, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 6313, 6326, 74, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 213, 6356, 131, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 6376, 6390, 156, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 6406, 6414, 150, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 1022, 1028, 163, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 1022, 1028, 163, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 1382, 1401, 193, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 1488, 1499, 24, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 1519, 1527, 95, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 1547, 1553, 122, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 5
    .byte 0, 0, 0, 0
    .short 2365, 6491, 189, 59
    .byte 0, 0
    .short 5
    .byte 1, 0, 0, 0
    .short 2416, 2428, 60, 59
    .byte 0, 1
    .short 5
    .byte 1, 0, 0, 0
    .short 2456, 2473, 61, 59
    .byte 0, 0
    .short 6
    .byte 1, 0, 0, 0
    .short 6507, 6514, 62, 59
    .byte 0, 0
    .short 6
    .byte 1, 0, 0, 0
    .short 2729, 2749, 17, 59
    .byte 0, 1
    .short 6
    .byte 1, 0, 0, 0
    .short 2793, 2807, 139, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 6532, 6549, 49, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 6576, 6595, 197, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 6624, 6639, 21, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 6663, 6669, 126, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 6685, 6698, 29, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 1382, 1401, 193, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 314, 2101, 184, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 932, 941, 141, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 913, 918, 195, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 1967, 2134, 31, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 2499, 2505, 134, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 6720, 6726, 50, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 6734, 6747, 98, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 758, 764, 86, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 2621, 2625, 69, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 139, 2637, 55, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 2590, 2599, 75, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 6775, 6785, 22, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 6809, 6822, 155, 59
    .byte 0, 0
    .short 7
    .byte 1, 0, 0, 0
    .short 6852, 6863, 170, 59
    .byte 0, 1
    .short 7
    .byte 1, 0, 0, 0
    .short 2546, 2553, 136, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 2653, 2666, 81, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 6889, 6901, 180, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 6929, 6946, 181, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 2839, 2853, 23, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 1460, 1468, 169, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 1488, 1499, 24, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 1519, 1527, 95, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 1547, 1553, 122, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 7023, 7037, 165, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 7053, 7059, 106, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 6249, 6270, 27, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 7074, 7085, 188, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 1022, 1028, 163, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 726, 732, 48, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 758, 764, 86, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 360, 7151, 14, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 740, 748, 68, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 726, 732, 48, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 7203, 7209, 171, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 7277, 7282, 108, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 7296, 7305, 105, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 1547, 1553, 122, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 7327, 7334, 146, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 7352, 7361, 161, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 7383, 7393, 192, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 7417, 7427, 77, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 5337, 7451, 73, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 7467, 7473, 185, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 7467, 7473, 185, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 1072, 7523, 51, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 197, 963, 109, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 1357, 1364, 149, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 5490, 5495, 54, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 314, 2101, 184, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 7749, 7755, 93, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 7771, 7780, 147, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 1357, 1364, 149, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 7802, 7810, 79, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 1022, 1028, 163, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 314, 2101, 184, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 7749, 7755, 93, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 7771, 7780, 147, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 7802, 7810, 79, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 1357, 1364, 149, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 1022, 1028, 163, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 314, 2101, 184, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 7749, 7755, 93, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 7771, 7780, 147, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 1357, 1364, 149, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 1022, 1028, 163, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 179, 8068, 96, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 1022, 1028, 163, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 8
    .byte 0, 0, 0, 0
    .short 2901, 2906, 83, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 8139, 8146, 32, 59
    .byte 0, 0
    .short 8
    .byte 1, 0, 0, 0
    .short 8172, 8180, 119, 59
    .byte 0, 1
    .short 8
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 901, 906, 206, 59
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 8316, 8324, 144, 59
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 8334, 8339, 201, 59
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 59
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 989, 996, 89, 59
    .byte 3, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 62
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 8690, 8701, 135, 62
    .byte 3, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 60, 8727, 52, 65
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 8749, 8762, 159, 65
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 1, 8792, 25, 65
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 989, 996, 89, 65
    .byte 3, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 308, 1014, 183, 68
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 1022, 1028, 163, 68
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 913, 8866, 195, 68
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 8884, 8893, 120, 68
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 1022, 1028, 163, 68
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 913, 8866, 195, 68
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 68
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 9113, 9123, 65, 68
    .byte 3, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 913, 8866, 195, 71
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 989, 996, 89, 71
    .byte 3, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 308, 1014, 183, 74
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 74
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 74
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 74
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 74
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 74
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 74
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 74
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 74
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 74
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 74
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 74
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 74
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 74
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 9113, 9123, 65, 74
    .byte 3, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 9189, 9199, 117, 77
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 989, 996, 89, 77
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 9265, 9279, 34, 77
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 2180, 2195, 100, 77
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 77
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 989, 996, 89, 77
    .byte 3, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 1072, 7523, 51, 80
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 80
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 80
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 80
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 80
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 80
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 80
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 80
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 80
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 80
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 80
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 80
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 80
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 80
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 989, 996, 89, 80
    .byte 3, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 83
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 83
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 740, 748, 68, 83
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 414, 419, 3, 83
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 208, 9667, 113, 83
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 414, 419, 3, 83
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 9746, 9760, 70, 83
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 740, 748, 68, 83
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 1382, 1401, 193, 83
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 83
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 168, 9872, 91, 83
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 7771, 7780, 147, 83
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 314, 2101, 184, 83
    .byte 2, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 9896, 9899, 191, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 9913, 9918, 125, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 1022, 1028, 163, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 1022, 1028, 163, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 758, 764, 86, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 3532, 10225, 107, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 10239, 10250, 129, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 10276, 10286, 116, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 197, 963, 109, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 197, 963, 109, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 2416, 2428, 60, 85
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 314, 2101, 184, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 913, 918, 195, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 1967, 2134, 31, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 2156, 2167, 196, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4233, 4236, 97, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 197, 963, 109, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4246, 4256, 110, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 2299, 2313, 76, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 932, 941, 141, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4280, 4293, 143, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4323, 4336, 142, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 2250, 2265, 190, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4366, 4380, 59, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4412, 4427, 127, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 3795, 3799, 26, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 859, 865, 112, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4461, 4468, 128, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4486, 4491, 179, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4505, 4513, 162, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4523, 4532, 56, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4543, 4551, 133, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4561, 4566, 114, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4573, 4580, 140, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 3138, 4589, 194, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 901, 906, 206, 85
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 989, 996, 89, 85
    .byte 4, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 308, 1014, 183, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4600, 4607, 82, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 89
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 89
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 89
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 89
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 89
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 89
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 89
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 89
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 89
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 89
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 89
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 89
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 89
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 314, 2101, 184, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 913, 918, 195, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 1967, 2134, 31, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 2156, 2167, 196, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4233, 4236, 97, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 197, 963, 109, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4246, 4256, 110, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 2299, 2313, 76, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 932, 941, 141, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4280, 4293, 143, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4323, 4336, 142, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 2250, 2265, 190, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4366, 4380, 59, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4412, 4427, 127, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 3795, 3799, 26, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 859, 865, 112, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4461, 4468, 128, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4486, 4491, 179, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4505, 4513, 162, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4523, 4532, 56, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4543, 4551, 133, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4561, 4566, 114, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4573, 4580, 140, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 3138, 4589, 194, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 901, 906, 206, 89
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 989, 996, 89, 89
    .byte 4, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 308, 1014, 183, 93
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 4600, 4607, 82, 93
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 379, 382, 1, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 93
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 989, 996, 89, 93
    .byte 3, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 308, 1014, 183, 96
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 96
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 414, 419, 3, 96
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 11020, 11031, 137, 96
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 414, 419, 3, 96
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 740, 748, 68, 96
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 414, 419, 3, 96
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 740, 748, 68, 96
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 11234, 11250, 66, 96
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 414, 419, 3, 96
    .byte 0, 0
    .short 9
    .byte 1, 0, 0, 0
    .short 379, 382, 1, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 392, 398, 2, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 426, 436, 4, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 448, 462, 5, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 478, 493, 6, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 510, 522, 7, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 536, 549, 8, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 579, 585, 9, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 593, 601, 10, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 614, 620, 11, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 628, 637, 12, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
    .short 374, 648, 13, 96
    .byte 0, 0
    .short 9
    .byte 0, 0, 0, 0
.endm

.macro LINE_USUB_TABLE
    .short 1, 1
    .short 8, 2
    .short 14, 3
    .short 22, 4
    .short 35, 5
    .short 44, 6
    .short 54, 7
    .short 60, 8
    .short 69, 65534
    .short 77, 9
    .short 89, 65534
    .short 100, 10
    .short 107, 11
    .short 120, 65534
    .short 126, 12
    .short 132, 13
    .short 139, 14
    .short 145, 15
    .short 152, 16
    .short 156, 17
    .short 163, 18
    .short 168, 19
    .short 173, 20
    .short 179, 21
    .short 187, 22
    .short 192, 23
    .short 197, 24
    .short 203, 25
    .short 208, 26
    .short 213, 27
    .short 221, 28
    .short 223, 29
    .short 229, 30
    .short 235, 31
    .short 242, 32
    .short 253, 65534
    .short 264, 33
    .short 274, 65534
    .short 283, 34
    .short 290, 35
    .short 297, 36
    .short 302, 37
    .short 308, 38
    .short 314, 39
    .short 321, 40
    .short 326, 41
    .short 334, 42
    .short 341, 43
    .short 352, 44
    .short 360, 45
    .short 368, 46
    .short 374, 65535
    .short 802, 47
    .short 107, 48
    .short 197, 49
    .short 809, 50
    .short 813, 51
    .short 374, 65535
    .short 1147, 52
    .short 1154, 53
    .short 1160, 54
    .short 1167, 55
    .short 374, 65535
    .short 691, 56
    .short 208, 57
    .short 374, 65535
    .short 208, 58
    .short 1851, 59
    .short 283, 60
    .short 1855, 61
    .short 145, 62
    .short 1859, 65534
    .short 1865, 63
    .short 1870, 64
    .short 374, 65535
    .short 314, 65
    .short 374, 65535
    .short 691, 66
    .short 3128, 67
    .short 701, 68
    .short 3135, 65534
    .short 208, 69
    .short 3138, 70
    .short 3143, 71
    .short 374, 65535
    .short 22, 72
    .short 242, 73
    .short 253, 65534
    .short 3184, 74
    .short 3191, 75
    .short 3194, 76
    .short 3199, 77
    .short 3214, 78
    .short 374, 65535
    .short 314, 79
    .short 3701, 80
    .short 374, 65535
    .short 3752, 81
    .short 208, 82
    .short 374, 65535
    .short 208, 83
    .short 3905, 84
    .short 3910, 85
    .short 3918, 86
    .short 374, 65535
    .short 691, 87
    .short 701, 88
    .short 208, 89
    .short 4144, 90
    .short 4153, 91
    .short 374, 65535
    .short 4749, 92
    .short 4754, 93
    .short 208, 94
    .short 145, 95
    .short 374, 65535
    .short 4987, 96
    .short 374, 65535
    .short 9579, 97
    .short 9587, 98
    .short 5939, 99
    .short 3194, 100
    .short 9592, 101
    .short 374, 65535
.endm

.macro LINE_UPV_TABLE
    .short 979, 414, 984, 979, 414, 984, 1771, 1776, 1780, 1785, 1796, 314, 932, 913, 1967, 197
    .short 979, 414, 4596, 984, 4820, 932, 4827, 979, 414, 984, 979, 414, 984, 979, 414, 984
    .short 3795, 5196, 5202, 5220, 5234, 5246, 5258, 5272, 5282, 5293, 5313, 341, 5337, 5343, 979, 414
    .short 4596, 984, 979, 414, 984, 979, 414, 984, 979, 414, 984, 979, 414, 984, 8664, 8676
    .short 8682, 979, 414, 984, 9100, 9105, 9108, 979, 414, 984, 9100, 9105, 9108, 979, 414, 984
    .short 979, 414, 984, 9886, 9891, 979, 414, 4596, 984, 979, 414, 4596, 984, 979, 414, 984
.endm

.macro LINE_UALIAS_TABLE
    .short 1068, 2411, 2718, 3222, 2411, 2411, 2718, 2521, 8164
.endm

.macro LINE_USREQ_TABLE
    .short 147, 149, 147, 147, 91, 147, 184, 137
.endm

.macro LINE_HELP_SUB_USAGE
    .short 11338, 11359, 11386, 11416, 11446, 11474, 11508, 11533, 11561, 11604, 11630, 11656, 11685, 11712, 11739
.endm

#endif /* LINE_DEFINE_TABLES */
#endif /* BR_LINE_H */
