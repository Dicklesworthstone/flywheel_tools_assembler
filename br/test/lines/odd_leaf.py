"""odd_leaf.py [more | held | history]: something else than a plain file in the place of beads.db or issues.jsonl, or a file that may not be read or
written, and every command beside it: lines for pairs.py. `more`: other forms of the commands. `held`: while somebody else has br's lock. `history`: with
backups in .br_history"""
import sys
T = "2026-01-02T03:04:05Z"
ONE, SECOND = ('{"id":"su-%d","title":"%s","status":"open","priority":2,"issue_type":"task","created_at":"%s","updated_at":"%s"}\\n' % (n, t, T, T) for n, t in ((1, "A"), (2, "B")))
TWO = ONE + SECOND
HAVE = "--put 'sub/.beads/config.yaml=issue_prefix: su\\n' --env BEADS_DIR=sub/.beads"
FILE = f"--put 'sub/.beads/issues.jsonl={TWO}'"
STATES = {
    # beads.db, with a good issues.jsonl beside it, and without one
    "DF": f"{FILE} --put sub/.beads/beads.db/x.txt=x",
    "DN": "--put sub/.beads/beads.db/x.txt=x",
    "DD": f"{FILE} --link sub/.beads/beads.db=nowhere.db",
    "DL": f"{FILE} --put sub/.beads/real.db= --link sub/.beads/beads.db=real.db",
    # issues.jsonl, without a database
    "JF": "--put sub/.beads/issues.jsonl/x.txt=x",
    "JD": "--link sub/.beads/issues.jsonl=nowhere.jsonl",
    "JU": "--link sub/.beads/issues.jsonl=../nowhere.jsonl",
    "JL": f"--put 'sub/.beads/real.jsonl={TWO}' --link sub/.beads/issues.jsonl=real.jsonl",
    "JO": f"--put 'sub/real.jsonl={TWO}' --link sub/.beads/issues.jsonl=../real.jsonl",
    "JM": f"--put 'sub/.beads/issues.jsonl={ONE}' --mode sub/.beads/issues.jsonl=000",
    "BF": "--put sub/.beads/beads.db/x.txt=x --put sub/.beads/issues.jsonl/x.txt=x",
    # a redirect that leads nowhere, to a folder with another name, or back
    "RN": "--put 'sub/.beads/redirect=no/such/folder\\n'",
    "RP": "--put 'sub/.beads/redirect=../..\\n'",
    "RS": "--put 'sub/.beads/redirect=../../sub/.beads\\n'",
}
# the same beside a database that br has made, or in its place, in the tracker with zz-1 to zz-3
LATER = {
    "EF": "--db --after --gone .beads/issues.jsonl --put .beads/issues.jsonl/x.txt=x",
    "EL": f"--db --after --gone .beads/issues.jsonl --put '.beads/real.jsonl={TWO}' --link .beads/issues.jsonl=real.jsonl",
    "EO": f"--db --after --gone .beads/issues.jsonl --put 'real.jsonl={TWO}' --link .beads/issues.jsonl=../real.jsonl",
    "ED": "--db --after --gone .beads/issues.jsonl --link .beads/issues.jsonl=nowhere.jsonl",
    "EU": "--db --after --gone .beads/issues.jsonl --link .beads/issues.jsonl=/no/where.jsonl",
    "EM": "--db --after --mode .beads/issues.jsonl=000",
    "XF": "--db --after --gone .beads/beads.db --put .beads/beads.db/x.txt=x",
    "XD": "--db --after --gone .beads/beads.db --link .beads/beads.db=nowhere.db",
    "XM": "--db --after --mode .beads/beads.db=000",
    "XR": "--db --after --mode .beads/beads.db=444",
    "XW": "--db --after --mode .beads/beads.db=222",
    "OK": "--db",
}
COMMANDS = """
info | info --json | where | where --json | list | list --json | show su-1 | show su-1 --json | ready | ready --json | blocked | search A | stats | status --json
count | stale | lint | epic status | graph | graph su-1 | dep list su-1 | dep tree su-1 | dep cycles | label list su-1 | label list-all | comments list su-1
orphans | changelog | query list | query run x | scheduler | coordination status | audit log su-1 | audit summary | config list | config get issue_prefix | config path
history list | vcs-status | agents | version | schema issue | doctor | doctor --json | doctor --quick | sync --status | sync --status --json
sync --flush-only | sync --import-only | sync --merge | init | init --force | create X --json | q X | update su-1 --title C | close su-1 | reopen su-1 | delete su-1 --force
defer su-1 | dep add su-1 su-2 | label add su-1 x | comments add su-1 hello | config set issue_prefix zz | query save x --status open | epic close-eligible
audit record --kind note | audit label int-1 --label good | config delete issue_prefix | history prune --keep 3 | history diff x | epic status --json | sync --reconcile --dry-run
gate list su-1 | gate report su-1 g --passed | capacity show | capacity list | comments su-1 | label rename a b | label remove su-1 x | dep remove su-1 su-2 | undefer su-1 | list --no-db | show su-1 --no-db | info --no-db | where --no-db | audit summary --no-db | audit record --kind note --no-db | config list --no-db | history list --json | create X --json --no-db
config get issue_prefix --no-db | config set issue_prefix qq --no-db | config delete issue_prefix --no-db | audit label int-1 --label good --no-db | audit log su-1 --no-db
epic status --no-db | epic close-eligible --no-db | history prune --keep 3 --no-db | history list --no-db | config path --no-db | config path --json | config list --json
sync | sync --status --no-db | sync --flush-only --no-db | sync --import-only --no-db | sync --merge --no-db | sync --reconcile | sync --reconcile --json | sync --reconcile --dry-run --json
sync --witness | sync --import-only --force | sync --flush-only --force | sync --import-only --json | sync --merge --json | init --no-db | init --force --no-db | init --force --json | doctor --no-db
show su-1 --json --no-db | info --json --no-db | where --json --no-db | audit summary --json | audit record --kind note --json --no-db | config delete issue_prefix --json
"""
MORE = """
sync --witness --json | sync --reconcile --no-db | sync --witness --no-db | sync --flush-only --dry-run | sync --rename-prefix | sync --import-only --rename-prefix | sync --reconcile --dry-run --no-db
sync --reconcile-additive | sync --reconcile-additive --json | sync --reconcile-additive --dry-run | sync --reconcile-additive --no-db | sync --reconcile-additive --apply | sync --reconcile-additive --apply --json
ready --no-auto-import | list --no-auto-import | list --no-auto-import --no-auto-flush | show su-1 --no-auto-import | create X --json --no-auto-import | create X --json --no-auto-flush | create X --json --dry-run
create X --json --no-auto-import --no-auto-flush | ready -q | show nope-1 | show | show --json | create | list --status nonsense | update su-1 | update nope-1 --title x | close nope-1 | dep add su-1 su-1 | label add su-1
config list --no-auto-import | config get nothing | config get | config set x y | config set x y --no-db | config schema | audit log | audit record | audit label nope --label good | audit coordination | audit coordination --no-db
vcs-status --json | coordination status --no-db | ready --no-db | ready --json --no-db | count --no-db | search A --no-db | stats --no-db | status --json --no-db | query list --no-db | query run x --no-db | orphans --no-db | lint --no-db
changelog --no-db | stale --no-db | graph --no-db | blocked --no-db | dep tree su-1 --no-db | dep cycles --no-db | comments su-1 --no-db | label list su-1 --no-db | label list-all --no-db | scheduler --no-db | gate list su-1 --no-db
update su-1 --title C --no-db | close su-1 --no-db | delete su-1 --force --no-db | reopen su-1 --no-db | defer su-1 --no-db | label add su-1 x --no-db | comments add su-1 hello --no-db | dep add su-1 su-2 --no-db | q X --no-db
upgrade --help | completions bash | schema all | robot-docs guide | capabilities --json | info --schema | ready --lock-timeout 5 | gate report su-1 --gate g --status pass | list --db .beads/beads.db
info --thanks | info --whats-new | info --thanks --json | info --whats-new --json --no-db | info --thanks --no-db | info --whats-new -q | info -q | where -q | info --format toon | where --format toon
close | close --json | update --title x | update | reopen | delete | defer | undefer | comments list | comments add | dep list | dep tree | label add | label list | history | blocked --json | search x | graph --all | schema
gate list | q | capacity | query run | dep add | events
"""
HELD = """
list | ready --json | list --no-db | show su-1 | show su-1 --no-db | create X --json | create X --json --no-db | close su-1 | q X | epic close-eligible | epic close-eligible --no-db | audit record --kind note
audit record --kind note --no-db | audit label int-1 --label good | audit label int-1 --label good --no-db | audit coordination | audit log su-1 | audit summary | audit summary --no-db | config list | config list --no-db
config get issue_prefix | config set issue_prefix qq | config delete issue_prefix | sync --status | sync --status --no-db | sync --witness | sync --witness --no-db | sync --flush-only | sync --flush-only --no-db
sync --import-only | sync --import-only --no-db | sync --merge | sync --merge --no-db | sync --reconcile | sync --reconcile --no-db | sync --reconcile --dry-run | sync --reconcile --dry-run --no-db
query save x --status open | query list | label rename a b | label rename a b --no-db
"""
OLD, NEW = "issues.20260102_030405.jsonl", "issues.20260203_030405.jsonl"       # the second one knows where it came from
BACKUPS = f"--put '.beads/.br_history/{OLD}={ONE}' --put '.beads/.br_history/{NEW}={ONE}' " \
          f"""--put '.beads/.br_history/{NEW}.meta.json={{"target":{{"kind":"relative","path":"issues.jsonl"}},"protected":false}}'"""
HISTORY = f"""
history prune | history prune --no-db | history prune --keep 0 | history prune --keep 0 --no-db --json | history prune --older-than 1 --no-db | history list --no-db | history list --json
history restore nothing.jsonl | history restore nothing.jsonl --no-db | history diff {NEW} --json | history restore {NEW} --json | history restore {NEW} --force --json
history restore {NEW} --force + list --json | history restore {NEW} --force + sync --status
""" + "|".join(f"history {what} {which}{how}" for which in (OLD, NEW) for what in ("diff", "restore") for how in ("", " --no-db", " --force", " --force --no-db") if what == "restore" or "force" not in how)

part = sys.argv[1] if len(sys.argv) > 1 else "all"
commands = {"all": COMMANDS, "more": MORE, "held": HELD, "history": HISTORY}[part].replace("\n", "|").split("|")
states = {**{name: f"{HAVE} {state}" for name, state in STATES.items()}, **LATER}
if part == "held":
    states = {name: f"{states[name]} --held {'' if name in LATER else 'sub/'}.beads/.write.lock" for name in ("EF", "EM", "XF", "XM", "XR", "JF", "JM")}
elif part == "history":
    states = {name: f"{state} {BACKUPS}" for name, state in LATER.items()}
for name, state in states.items():
    print(f"@{name} {state}")
for name in states:
    for command in filter(None, map(str.strip, commands)):
        print(f"@{name} -- " + (command.replace("su-", "zz-") if name in LATER else command) + (" --lock-timeout 200" if part == "held" else ""))
