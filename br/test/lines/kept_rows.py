"""kept_rows.py: lines for pairs.py: issues that issues.jsonl doesn't have yet, with comments, labels and links, and the commands that make the database anew and keep them"""
LATER = " --no-auto-flush"
STEPS = [["comments add zz-1 kept", "update zz-1 --title New" + LATER], ["label add zz-1 kept", "update zz-1 --title New" + LATER], ["dep add zz-3 zz-1" + LATER],
         ["comments add zz-3 kept", "label add zz-3 kept", "dep add zz-3 zz-1", "update zz-3 --priority 0" + LATER]]
NOWHERE = """--sql "INSERT INTO dependencies(issue_id, depends_on_id, type, created_at, created_by) VALUES ('zz-1', 'zz-gone', 'related', '2026-01-02T03:04:05Z', 'ann')" """
for steps in STEPS:
    before = "".join(f"--br '{s}' " for s in steps)
    for nowhere in ("", NOWHERE):
        for command in ("sync --import-only --rebuild", "sync --import-only --force", "sync --import-only", "sync --flush-only", "doctor"): print(f"--db {before}{nowhere}-- {command}")
        print(f"--db {before}{nowhere}-- doctor --repair")
