#!/usr/bin/env python3
"""torn_wal.py: lines for pairs.py: a WAL that is shorter than its header, beside the own database, beside one of another tracker that a route names,
and beside both"""
ISSUE = ('{"id":"ea-1","title":"Other thing","status":"open","priority":2,"issue_type":"task","created_at":"2026-01-02T03:04:05Z",'
         '"updated_at":"2026-01-02T03:04:05Z","labels":["a"]}')
BASE = """--db --put '.beads/routes.jsonl={"prefix":"ea-","path":"e1"}\\n' --put 'e1/.beads/issues.jsonl=%s\\n' --br 'show ea-1' --after""" % ISSUE
OWN, OTHER = "--put .beads/beads.db-wal=", "--put e1/.beads/beads.db-wal="
STATES = {"RO": f"{BASE} {OTHER}x", "RL": f"{BASE} {OTHER}{'0123456789' * 3}x", "RB": f"{BASE} {OWN}x {OTHER}x", "RW": f"{BASE} {OWN}x",
          "OL": f"--db --after {OWN}{'0123456789' * 3}x", "ON": f"--db --after {OWN}x --gone .beads/beads.db-shm", "OE": f"--db --after {OWN}x --gone .beads/issues.jsonl",
          "OH": f"--db --after {OWN}x --mode .beads/beads.db-wal=444", "OD": f"--db --after {OWN}x --mode .beads/beads.db=444"}
ROUTED = """show ea-1 | show ea-1 --json | show ea-1 zz-1 | comments list ea-1 | label list ea-1 | dep list ea-1 | update ea-1 --title Y | close ea-1 | comments add ea-1 hi
show ea-1 --no-auto-import --no-auto-flush | show ea-1 --allow-stale | show ea-1 --no-db | show ea-1 + show ea-1 | list | ready"""
OWNED = """list | list --json | list --no-auto-import --no-auto-flush | list --no-db | show zz-1 | ready | count | stats | search First | create X --parent zz-2 | update zz-1 --title Y + list | close zz-1
config list | config get issue_prefix | config set a b | info | where | history list | audit summary | capacity | gate list zz-1 | query list | query save a --status open | sync --status
sync --witness | sync --flush-only | sync --import-only | sync --merge | sync --reconcile | sync --reconcile --dry-run | sync --reconcile-additive | sync --reconcile-additive --json
sync --reconcile-additive --apply | sync --migrate-source-repo-path | sync --import-only --rename-prefix | sync --import-only --rebuild | doctor --quick | init | init --force | delete zz-1
version | agents --check | vcs-status | list + list | list --no-auto-import --no-auto-flush + list"""
for name, state in STATES.items():
    print(f"@{name} {state}")
for name in STATES:
    for command in (ROUTED if name[0] == "R" else OWNED).replace("\n", " | ").split(" | "):
        print(f"@{name} -- {command}")
