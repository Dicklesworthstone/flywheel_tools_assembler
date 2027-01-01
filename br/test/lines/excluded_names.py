"""excluded_names.py: lines for pairs.py: metadata.json names a file for issues.jsonl that br never takes, or one that looks like it; spelled in several ways, and every kind of command"""
NAMES = ["deletions.jsonl", "interactions.jsonl", "beads.base.jsonl", "beads.left.jsonl", "beads.right.jsonl", "sync_base.jsonl",
         "routes.jsonl", "merge-artifacts.jsonl", "last-touched.jsonl", "Deletions.jsonl", "xdeletions.jsonl"]
ISSUE = '{"id":"zz-9","title":"Other","status":"open","priority":2,"issue_type":"task","created_at":"2026-01-02T03:04:05Z","updated_at":"2026-01-02T03:04:05Z"}\\n'


def line(name, command, there=True, where=None):
    put = f"--put '.beads/{where or name}={ISSUE}' " if there else ""
    print(f"""--db --after {put}--put '.beads/metadata.json={{"database":"beads.db","jsonl_export":"{name}"}}\\n' -- {command}""")


for name in NAMES:
    for command in ("list --json", "where --json", "sync --status --json", "update zz-1 --title New", "history list", "doctor --json"):
        line(name, command)
    line(name, "list --no-db --json")
    line(name, "sync --flush-only", there=False)
for name, where in (("./deletions.jsonl", "deletions.jsonl"), ("sub/sync_base.jsonl", "sub/sync_base.jsonl"), ("sub/other.jsonl", "sub/other.jsonl"), ("./other.jsonl", "other.jsonl")):
    for command in ("list --json", "where", "sync --status", "update zz-1 --title New", "history list", "doctor", "list --no-db"):
        line(name, command, where=where)
for name in ("deletions.jsonl/", "deletions.jsonl/.", "sub/.", "."):
    for command in ("where", "list", "doctor"):
        line(name, command, there=False)
