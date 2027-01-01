"""unread_waits.py SEED COUNT: lines for pairs.py: an issue waits for its export, issues.jsonl has changed, and the database has dates that `br` can't read, in living and deleted issues,
their links and comments. `br` imports nothing then, and answers from the database: which commands come to such a date?"""
import json, random, shlex, sys
R = random.Random(int(sys.argv[1])); q = shlex.quote; C = "2026-01-02T03:04:05Z"
BAD = ["'soon'", "'2025-02-30'", "x'00ff'", "'2025-03-05 10'", "''", "'2025-03-05T10:00:00'"]
CMDS = ["list", "list --all", "list --json", "list --all --json", "list --status tombstone", "show zz-1", "show zz-2 --json", "show zz-3", "count", "count --by status", "count --by label --include-closed",
        "stats", "stats --no-activity", "lint", "lint --json", "lint zz-1", "ready", "blocked", "graph", "graph --all", "graph zz-1", "graph --json", "dep tree zz-1", "dep tree zz-2 --direction both",
        "dep list zz-2", "label list", "label list-all", "label list zz-1", "search thing", "search thing --all --json", "stale --days 1", "changelog", "epic status", "orphans", "comments zz-1",
        "comments list zz-2 --json", "update zz-1 --title New", "update zz-2 -p 0 --json", "update zz-3 --title New", "update zz-1 zz-2 -p 0", "close zz-1", "reopen zz-3", "delete zz-2 --force",
        "delete zz-1 --dry-run", "create New", "q New", "comments add zz-1 more", "label add zz-1 x", "label remove zz-1 core", "dep add zz-1 zz-3", "dep remove zz-2 zz-1", "defer zz-1", "sync --status",
        "sync --status --json", "sync", "sync --flush-only", "sync --flush-only --force", "sync --import-only", "sync --import-only --force", "sync --reconcile", "sync --merge", "vcs-status", "where",
        "info", "history list", "scheduler", "coordination status", "count --status open", "query list"]
for _ in range(int(sys.argv[2])):
    s = ["--db"]; sql = []
    if R.random() < .5:
        s.append("--add " + q(json.dumps({"id": "zz-9", "title": "Ninth thing", "status": "open", "priority": R.choice([1, 2]), "issue_type": "task", "created_at": C, "updated_at": C,
                                          "comments": [{"id": 9, "issue_id": "zz-9", "author": "bob", "text": "hi", "created_at": C}],
                                          "dependencies": [{"issue_id": "zz-9", "depends_on_id": "zz-1", "type": R.choice(["blocks", "related"]), "created_at": C}]})))
    gone = R.random() < .35
    if gone: s.append("--br " + q("delete zz-3 --force" + R.choice(["", " --no-auto-flush"])))
    for _ in range(R.choice([1, 1, 2])):
        i = R.choice(["zz-1", "zz-2", "zz-3", "zz-3"]); k = R.random(); v = R.choice(BAD)
        if k < .7: sql.append(f"update issues set {R.choice(['created_at', 'updated_at', 'due_at', 'defer_until', 'closed_at' if i == 'zz-3' and not gone else 'due_at'])}={v} where id='{i}'")
        elif k < .85: sql.append(f"update dependencies set created_at={v}")
        else: sql.append(f"insert into comments(issue_id,author,text,created_at) values('{i}','ann','word',{v})")
    if R.random() < .85: sql.append(f"insert or replace into dirty_issues(issue_id,marked_at) values('{R.choice(['zz-1', 'zz-2', 'zz-3'])}','2026-12-20T00:00:00+00:00')")
    s.append("--sql " + q(";".join(sql) + ";"))
    if R.random() < .8: s.append("--later " + q(R.choice(["First thing=>Another thing", "Second thing=>Other"])))
    c = R.choice(CMDS)
    print(" ".join(s), "--", R.choice(["", "", "", "", "", "--no-auto-import ", "--no-db ", "--no-auto-flush ", "--json "] if "--json" not in c else [""]) + c)
