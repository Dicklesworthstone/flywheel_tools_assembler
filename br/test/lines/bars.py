#!/usr/bin/env python3
"""bars.py: lines for pairs.py: the progress bars that br leaves on a terminal: each command with --no-db, each way of an import and an export, in
several states, widths and colors"""
T = "2026-01-02T03:04:05Z"
row = lambda i, more="": '{"id":"%s","title":"T %s","status":"open","priority":2,"issue_type":"task","created_at":"%s","updated_at":"%s"%s}' % (i, i, T, T, more)
old, new = ',"status":"tombstone","deleted_at":"2020-01-02T03:04:05Z"', ',"status":"tombstone","deleted_at":"2026-12-01T03:04:05Z"'
tomb = lambda i, more: row(i, more).replace('"status":"open",', "", 1)
note = lambda i, owner: row(i, ',"comments":[{"id":7,"issue_id":"%s","author":"a","text":"b","created_at":"%s"}]' % (owner, T))
STATES = {"OK": "--db", "NF": "--no-jsonl", "EM": "--jsonl /dev/null", "NW": f"--db --later-add '{row('zz-8')}'", "TB": f"--db --add '{tomb('zz-7', old)}' --add '{tomb('zz-6', new)}'", "FR": "",
          "WI": f"--db --add '{row('zz-5', ',\"ephemeral\":true')}'", "RF": f"--add '{row('zz-5', ',\"external_ref\":\"a\"')}' --add '{row('zz-6', ',\"external_ref\":\"a\"')}'",
          "RL": f"--db --later-add '{row('zz-5', ',\"external_ref\":\"a\"')}' --later-add '{row('zz-6', ',\"external_ref\":\"a\"')}'", "CO": f"--add '{note('zz-5', 'zz-1')}'", "CL": f"--db --later-add '{note('zz-5', 'zz-1')}'",
          "BL": "--add '{'", "BD": "--db --later-add '{'", "ID": f"--add '{row('zz-3')}'", "IL": f"--db --later-add '{row('zz-3')}'", "PR": f"--add '{row('qq-5')}'", "PL": f"--db --later-add '{row('qq-5')}'",
          "MM": "--add '<<<<<<< a'", "CF": "--db --put '.beads/config.yaml=no-db: true'"}
NODB = """list | list --json | list --format toon | list -q | list --no-color | ready | ready --json | blocked | show zz-1 | show nope-1 | show zz-1 --json | create X --parent zz-2 | create | create X --type | update zz-1
update zz-1 --title Y | update zz-1 --priority 9 | update nope-1 --title Y | update | close zz-1 | close nope-1 | close | reopen zz-3 | delete zz-1 | delete zz-1 --dry-run | defer zz-1 | undefer zz-1 | comments zz-1 | comments add zz-1 hey
comments add zz-1 | dep list zz-1 | dep add zz-1 zz-2 | dep add zz-1 zz-1 | dep tree zz-1 | dep cycles | label list | label add zz-1 a | label add zz-1 | search First | search | stats | count | stale | lint | graph | graph zz-1 | epic status | epic close-eligible
epic close-eligible --dry-run | orphans | changelog | scheduler | coordination status | query list | query run x | gate list zz-1 | gate report zz-1 | audit summary | audit log zz-1 | audit record --kind note | history list | config list | config get issue_prefix
config get nothing | config path | info | where | version | schema | agents | vcs-status | doctor | capacity | sync | sync --status | sync --witness | sync --flush-only | sync --flush-only --force | sync --import-only | sync --import-only --force
sync --import-only --rebuild | sync --import-only --rename-prefix | sync --merge | sync --merge --force-db | sync --merge --force-jsonl | sync --reconcile | sync --reconcile --dry-run | sync --reconcile-additive | list --status weird | list --priority 9
list --sort what | ready --limit x | list --assignee nobody | completions bash | close zz-1 --json | update zz-1 --title Y --json | create X --parent zz-2 --json"""
SYNC = """sync --flush-only | sync --flush-only --force | sync --flush-only --force --json | sync --flush-only --force -q | sync --flush-only --force --no-color | sync --flush-only --force --manifest | sync --flush-only --force --error-policy best-effort
sync --import-only | sync --import-only --force | sync --import-only --force --json | sync --import-only --force --robot | sync --import-only --force -q | sync --import-only --force --no-color | sync --import-only --rebuild | sync --import-only --rebuild --force
sync --import-only --rename-prefix | sync --import-only --rename-prefix --force | sync --import-only --rename-prefix --rebuild | sync --import-only --skip-invalid-records | sync --import-only --orphans skip --force | sync --import-only --orphans what --force | sync --merge
sync --merge --force-db | sync --merge --force-jsonl | sync --merge --force | sync --merge --force-db --json | sync --merge --force-db -q | sync --reconcile | sync --reconcile-additive | sync --reconcile --dry-run | sync --migrate-source-repo-path | doctor --repair | doctor --repair --json | doctor --repair -q | list"""
words = lambda text: [c.strip() for c in text.replace("\n", " | ").split(" | ")]
for name, state in STATES.items():
    print(f"@{name} {state}".strip())
for command in words(NODB):
    print(f"--tty 100 @OK -- {command} --no-db")
for name in ("NF", "EM", "WI", "RF", "CO", "BL", "ID", "PR", "MM", "NW"):
    for command in words("list | create X --parent zz-2 | create | update zz-1 --title Y | close zz-1 | show zz-1 | stats | sync --status | sync --flush-only --force | sync --import-only --force | doctor"):
        print(f"--tty 100 @{name} -- {command} --no-db")
for command in words("list | create X --parent zz-2 | show zz-1 | sync --import-only --force | sync --flush-only --force | sync --merge --force-db"):
    print(f"--tty 100 @CF -- {command}")
for name in ("OK", "NF", "EM", "NW", "TB", "FR", "WI", "RL", "CL", "BD", "IL", "PL"):
    for command in words(SYNC):
        print(f"--tty 100 @{name} -- {command}")
for settings in ("--tty 60", "--tty 73", "--tty 74", "--tty 75", "--tty 76", "--tty 200", "--tty 20", "--tty 100 --env NO_COLOR=1", "--tty 100 --env CLICOLOR=0", "--tty 100 --env CLICOLOR_FORCE=1 --env NO_COLOR=1", "--tty 100 --env TERM=dumb", "--tty 100 --env TERM=xterm",
                 "--tty 100 --env BR_OUTPUT_FORMAT=json", "--tty 100 --env BR_OUTPUT_FORMAT=toon", "--tty 100 --env TOON_DEFAULT_FORMAT=toon"):
    for command in ("list --no-db", "sync --import-only --force", "sync --flush-only --force", "sync --merge --force-db"):
        print(f"{settings} @NW -- {command}")
