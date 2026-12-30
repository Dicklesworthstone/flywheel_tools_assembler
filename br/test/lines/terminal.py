"""terminal.py: the commands on a terminal, narrow and wide, with their errors and warnings, and beside files that are damaged or in the wrong place: lines for pairs.py"""
T = "2026-01-02T03:04:05Z"
LONG = "A title that goes on for so long that no narrow terminal has room for it in one line, with ünïcode and 漢字 in it"
MORE = ('--add \'{"id":"zz-4","title":"%s","status":"open","priority":0,"issue_type":"epic","labels":["ui","a-long-label"],"assignee":"somebody","due_at":"2025-01-01T00:00:00Z","created_at":"%s","updated_at":"%s",'
        '"description":"# Heading\\n\\nSome *words* and `code`.\\n\\n- one\\n- two\\n"}\' ' % (LONG, T, T)
        + '--add \'{"id":"zz-4.1","title":"A child","status":"open","priority":4,"issue_type":"task","created_at":"%s","updated_at":"%s","dependencies":[{"issue_id":"zz-4.1","depends_on_id":"zz-4","type":"parent-child","created_at":"%s"}]}\'' % (T, T, T))
STATES = {
    "OK": f"--db {MORE}",
    "NF": MORE,                                                                                 # no database yet
    "NT": "--no-jsonl --after --gone .beads",                                                           # no tracker
    "EM": "--no-jsonl",                                                                         # an empty one
    "BL": "--add '{\"id\":\"zz-9\",'",                                                          # a line that is no JSON
    "BY": "--db --after --put '.beads/config.yaml=a: [1\\n'",
    "BP": "--db --after --put '.beads/policy.yaml=close_policy: 7\\n'",
    "XF": "--db --after --gone .beads/beads.db --put .beads/beads.db/x.txt=x",
    "XR": "--db --after --mode .beads/beads.db=444",
    "XM": "--db --after --mode .beads/beads.db=000",
    "ED": "--db --after --gone .beads/issues.jsonl --link .beads/issues.jsonl=nowhere.jsonl",
    "EM0": "--db --after --mode .beads/issues.jsonl=000",
    "HL": "--db --after --held .beads/.write.lock --env BR_LOCK_TIMEOUT=200",
    "RD": "--put 'far/.beads/redirect=no/such/folder\\n' --env BEADS_DIR=far/.beads",
}
SHORT = """
info | where | list | show zz-1 | ready | blocked | stats | count | epic status | graph | dep tree zz-2 | label list zz-1 | comments list zz-2 | orphans | query list | config list | config path
history list | sync --status | sync --flush-only | sync --import-only | create X --parent zz-2 | update zz-1 --title C | close zz-1 | close zz-2 | doctor --quick | audit summary | show nope-1 | info --thanks | lint | stale
"""
COMMANDS = SHORT + """
list --all | list --status closed | list --limit 1 | list --long | list --pretty | list --wrap | list --format csv | list -q | list --no-color | show zz-2 | show zz-3 | show zz-4 | show zz-4.1 | show zz-1 zz-2 | show zz-1 nope-1
show nope | show | ready --limit 1 | ready --unassigned | ready --assignee bob | blocked --detailed | search thing | search nothing-here | stats --by-type | stats --by-label | count --by status | count --by priority
epic status --eligible-only | epic close-eligible | epic close-eligible --dry-run | graph zz-1 | graph --all | graph --compact | dep list zz-2 | dep list zz-1 --direction up | dep tree zz-4 | dep cycles | dep add zz-3 zz-1
dep add zz-1 zz-2 | dep add zz-1 zz-1 | dep remove zz-2 zz-1 | dep remove zz-1 zz-3 | label list-all | label add zz-1 new | label add zz-1 core | label remove zz-1 ui | label remove zz-1 none | label rename ui gui
comments zz-2 | comments add zz-1 hello | comments add zz-1 | comments add nope-1 hello | lint zz-4 | stale --days 1 | changelog | changelog --since 2020-01-01 | query save q --status open | query save q --status open + query run q
query run none | query delete none | scheduler | coordination status | audit log zz-1 | audit record --kind note | config get issue_prefix | config get nothing | config set x y | config delete x | config schema
history prune | history diff none | history restore none | schema issue | schema | agents | version | vcs-status | doctor | sync | sync --merge | sync --reconcile --dry-run | sync --witness
create | create '' | create X --parent nope-1 | create X --type weird | create X --priority 9 | create X --due never | create X --parent zz-2 --dry-run | q X --parent zz-2 | update zz-1 | update zz-1 --status weird
update zz-1 --status in_progress | update zz-1 --claim | update zz-2 --claim | update zz-1 --add-label a --add-label b | update zz-1 zz-2 --priority 0 | update nope-1 --title x | close zz-1 --reason because | close zz-1 zz-2
close zz-3 | close nope-1 | close zz-2 --force | close zz-1 --suggest-next | reopen zz-3 | reopen zz-1 | delete zz-1 | delete zz-1 --force | delete zz-3 --dry-run | delete nope-1 --force | defer zz-1 --until 2030-01-01
defer zz-1 | defer zz-3 | undefer zz-1 | gate list zz-1 | gate report zz-1 --gate g --provider p --status pass | capacity show | capacity exemptions | init | init --force | info --schema | info --whats-new | where -q | --help | close --help | list --no-db | list --json --no-db | ready -q --no-db | create X --parent zz-2 --no-db | show nope-1 --no-db | sync --import-only --force
sync --flush-only --force | sync --import-only --json --force | sync --import-only -q --force | sync --status --no-db | config list --no-db | close zz-1 --no-db | doctor --no-db
completions bash | listt | list --nonsense | robot-docs guide | capabilities
"""


def words(text):
    return filter(None, map(str.strip, text.replace("\n", "|").split("|")))


for name, state in STATES.items():
    print(f"@{name} {state}")
for wide in (100, 60, 200):
    for command in words(COMMANDS if wide == 100 else SHORT):
        print(f"--tty {wide} @OK -- {command}")
for name in [name for name in STATES if name != "OK"]:
    for command in words(SHORT):
        print(f"--tty 100 @{name} -- {command}")
