#!/usr/bin/env python3
"""no_database.py: lines for pairs.py: beads.db is a file that isn't one of SQLite, or an empty one, with and without a WAL beside it that is shorter than its
header: every command"""
LONG = "0123456789" * 20
STATES = {"GA": "--put .beads/beads.db=garbage", "GL": f"--put .beads/beads.db={LONG}", "GN": "--no-jsonl --put .beads/beads.db=garbage",
          "GY": "--put .beads/beads.db=garbage --put '.beads/config.yaml=issue_prefix: qq'", "GW": "--put .beads/beads.db=garbage --put .beads/beads.db-wal=x",
          "ZE": "--put .beads/beads.db=", "ZW": "--put .beads/beads.db= --put .beads/beads.db-wal=x", "NW": "--put .beads/beads.db-wal=x", "DW": "--db --after --put .beads/beads.db-wal=x"}
COMMANDS = """list | list --json | list --no-db | list --no-auto-import --no-auto-flush | list --allow-stale | show zz-1 | ready | blocked | count | stale | stats | search First
label list | dep list zz-1 | graph --all | comments list zz-1 | where | info | version | schema | agents | agents --check | audit record --kind note --note x | audit summary
history list | history prune --keep 1 | history restore x | create X --parent zz-2 | q X --json --parent zz-2 | update zz-1 --title Y | update zz-1 --title Y --no-db | close zz-1 | delete zz-1
reopen zz-3 | defer zz-1 | comments add zz-1 hi | label add zz-1 a | dep add zz-1 zz-3 | gate report zz-1 --gate g --result pass | gate list zz-1 | epic status | epic close-eligible
orphans | orphans --fix | lint | changelog | scheduler | coordination status | query list | query save a --status open | query delete a | capacity | init | init --force | vcs-status
doctor --quick | sync | sync --status | sync --status --json | sync --witness | sync --flush-only | sync --import-only | sync --merge | sync --reconcile | sync --reconcile --dry-run
sync --reconcile-additive | completions bash | config set a b | config set a b --json | config set issue_prefix qq | config delete a | config list | config list --json | config list --project
config list --user | config list --no-db | config list --no-auto-import --no-auto-flush | config get issue_prefix | config get issue_prefix --json | config get nothing | config path"""
for name, state in STATES.items():
    print(f"@{name} {state}")
for name in STATES:
    for command in COMMANDS.replace("\n", " | ").split(" | "):
        print(f"@{name} -- {command}")
