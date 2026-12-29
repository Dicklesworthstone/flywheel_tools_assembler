"""jsonl_outside.py: issues.jsonl outside .beads, there or not, beside a database or none: lines for pairs.py"""
T = "2026-01-02T03:04:05Z"
OK = '{"id":"zz-1","title":"A","status":"open","priority":2,"issue_type":"task","created_at":"%s","updated_at":"%s"}\\n' % (T, T)
TEXTS = [None, OK, OK + "{\\n"]
PLACES = [
    ("BEADS_JSONL=HERE/y.jsonl", "y.jsonl"),
    ("BEADS_JSONL=y.jsonl", "y.jsonl"),
    ("BEADS_JSONL=away/y.jsonl", "away/y.jsonl"),
    ("BEADS_JSONL=.beads/../y.jsonl", "y.jsonl"),
    ("BEADS_JSONL=.beads/../.beads/y.jsonl", ".beads/y.jsonl"),
    ("BEADS_JSONL=.beads/none/y.jsonl", ".beads/none/y.jsonl"),
]
COMMANDS = [
    "list", "list --json", "list --no-db", "show zz-1", "ready", "stats --json", "count", "dep tree zz-1", "config list", "where", "info --json",
    "create hello --parent zz-1", "update zz-1 --title b", "update zz-1 --title b --no-auto-flush", "close zz-1", "comments add zz-1 hi",
    "list --no-auto-import", "list --allow-stale", "sync --status", "sync --flush-only", "sync --import-only", "doctor",
]

for state in ("--db", "", "--no-jsonl"):
    for env, file in PLACES:
        for text in TEXTS:
            for command in COMMANDS:
                after = " --after" if state == "--db" else ""
                put = f" --put '{file}={text}'" if text is not None else ""
                print(f"{state}{after} --env {env}{put} -- {command}".strip())
