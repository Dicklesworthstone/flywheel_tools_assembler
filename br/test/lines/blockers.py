"""blockers_lines.py: lines for test/pairs.py: an issue that several others block, whose ids are parts of each other (zz-a.1, zz-a.10, zz-a-b, zz-a): in which order does each command name them?"""
import json, sys
def quoted(t): return "'" + t.replace("'", "'\"'\"'") + "'"
T = "2026-01-02T03:04:05Z"
def issue(i, links=(), **more): return " --add " + quoted(json.dumps({"id": i, "title": f"Title {i}", "created_at": T, "updated_at": T, "issue_type": "task", "priority": 2, "status": "open", **more, **({"dependencies": [{"issue_id": i, "depends_on_id": t, "type": k, "created_at": T, "created_by": "ann"} for t, k in links]} if links else {})}))
SETS = [[("zz-u.1", "open"), ("zz-u.10", "open"), ("zz-u.2", "open"), ("zz-u", "open")], [("zz-u.1", "in_progress"), ("zz-u.10", "blocked"), ("zz-u-x", "open"), ("zz-u", "deferred")], [("zz-ab", "open"), ("zz-a", "open"), ("zz-a9", "in_progress"), ("zz-a.3", "open")]]
COMMANDS = ["update zz-t --claim", "update zz-t --claim --json", "update zz-t --status in_progress --assignee bob", "update zz-t --status in_progress", "close zz-t", "close zz-t --json", "close zz-t zz-v --json", "close zz-t --suggest-next", "blocked", "blocked --json", "blocked --detailed",
            "blocked --format toon", "show zz-t", "show zz-t --json", "ready --json", "list --json", "dep list zz-t --json", "dep tree zz-t", "epic status --json", "epic close-eligible", "stats --json", "graph zz-t --json", "graph zz-t", "coordination status --json", "scheduler --json", "--no-db update zz-t --claim",
            "--no-db close zz-t", "--no-db blocked --json", "count --by status", "delete zz-t", "delete zz-u --dry-run", "lint", "update zz-t zz-v --claim --json", "defer zz-t", "reopen zz-t"]
for n, s in enumerate(SETS):
    for kind in ("blocks", "waits-for", "conditional-blocks"):
        adds = "".join(issue(i, status=k, **({"assignee": "bob"} if k == "in_progress" else {})) for i, k in s) + issue("zz-t", [(i, kind) for i, _ in reversed(s)]) + issue("zz-v", [(s[0][0], "blocks"), (s[1][0], "related")])
        for c in COMMANDS if kind == "blocks" else COMMANDS[:13]:
            print(f"--db{adds} -- {c}")
        if kind == "blocks":
            for c in COMMANDS[:12]: print(f"--db{adds} --br 'update zz-v --priority 1 --no-auto-flush' -- {c}")
