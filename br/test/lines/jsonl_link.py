#!/usr/bin/env python3
"""jsonl_link.py: lines for pairs.py: issues.jsonl is a link: to a file beside it or outside, with ids of one or two prefixes, to a broken or an empty file, to a
folder, to one that nobody may read, and over a second link. For the commands that take the prefix out of it"""
ONE = '{"id":"zz-1","title":"One","status":"open","priority":1,"issue_type":"task","created_at":"2025-03-01T10:00:00Z","updated_at":"2025-03-02T10:00:00Z"}'
TWO = ONE.replace("zz-1", "yy-7")
LINK = " --after --link .beads/issues.jsonl="
STATES = [
    f"--put '.beads/real.jsonl={ONE}\\n'{LINK}real.jsonl",
    f"--put 'real.jsonl={ONE}\\n'{LINK}../real.jsonl",
    f"--put '.beads/real.jsonl={ONE}\\n{TWO}\\n'{LINK}real.jsonl",
    f"--put '.beads/real.jsonl={{bad\\n'{LINK}real.jsonl",
    f"--put .beads/real.jsonl={LINK}real.jsonl",
    f"--put .beads/real/x=y{LINK}real",
    f"--put '.beads/real.jsonl={ONE}\\n' --mode .beads/real.jsonl=000{LINK}real.jsonl",
    f"--put 'real.jsonl={ONE}\\n' --link .beads/two.jsonl=../real.jsonl{LINK}two.jsonl",
]
COMMANDS = ["where", "where --json", "info", "info --json", "info --schema", "where --no-db", "info --no-db", "config list", "config get issue_prefix", "--db .beads/beads.db where",
            "info --thanks", "where --no-auto-import --no-auto-flush"]
for before in ("", "--db ", "--db --sql 'DELETE FROM config' ", "--put '.beads/config.yaml=issue_prefix: qq\\n' "):
    for state in STATES:
        for command in COMMANDS:
            print(f"{before}{state} -- {command}")
