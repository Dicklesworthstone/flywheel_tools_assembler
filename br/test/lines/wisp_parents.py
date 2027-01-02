"""wisp_parents.py: lines for test/pairs.py: ephemeral issues as parents, children and blockers, with blockers of this project and of another one. Who is ready, who is blocked, and by what?"""
import json

T = "2026-01-02T03:04:05Z"
WISPS = []


def quoted(t):
    return "'" + t.replace("'", "'\"'\"'") + "'"


def issue(i, links=(), **more):
    if more.pop("ephemeral", 0): WISPS.append(i)
    d = [{"issue_id": i, "depends_on_id": t, "type": k, "created_at": T, "created_by": "a"} for t, k in links]
    return " --add " + quoted(json.dumps({"id": i, "title": f"Title {i}", "created_at": T, "updated_at": T, "issue_type": "task", "priority": 2, "status": "open", **more, **({"dependencies": d} if d else {})}))


E, P, B = {"ephemeral": True}, "parent-child", "blocks"            # br never imports these: the database gets them by SQL
HERE, THERE = ("zz-x", B), ("external:other:cap", B)
SETS = []


def add(text):
    SETS.append((text, " --sql \"" + "; ".join(f"UPDATE issues SET ephemeral=1 WHERE id='{i}'" for i in WISPS) + "\""))
    WISPS.clear()


for kind in ("task", "epic"):
    for wait in ([HERE], [THERE], [HERE, THERE], []):
        # an ephemeral parent that waits, its child, and the child's child
        add(issue("zz-x") + issue("zz-w", wait, issue_type=kind, **E) + issue("zz-c", [("zz-w", P)]) + issue("zz-d", [("zz-c", P)]))
        # an ordinary parent that waits, an ephemeral child, and a child of that one
        add(issue("zz-x") + issue("zz-w", wait, issue_type=kind) + issue("zz-c", [("zz-w", P)], **E) + issue("zz-d", [("zz-c", P)]))
# a child that waits itself and has an ephemeral parent that waits; a blocker that is ephemeral
add(issue("zz-x") + issue("zz-w", [HERE], **E) + issue("zz-c", [("zz-w", P), ("zz-x", B), THERE]))
add(issue("zz-x", **E) + issue("zz-w", [HERE]) + issue("zz-c", [("zz-w", P), THERE]))
add(issue("zz-y", **E) + issue("zz-w", [THERE]) + issue("zz-c", [("zz-w", P)]) + issue("zz-e", [("zz-y", P)], issue_type="epic"))
SAY = ["ready", "ready --json", "blocked", "blocked --json", "stats --json", "scheduler --json", "list --json", "show zz-c --json", "graph --all", "update zz-c --claim", "close zz-c", "epic status --json", "ready --include-deferred --parent zz-w --recursive"]
STALE = " --sql \"DELETE FROM blocked_issues_cache; DELETE FROM metadata WHERE key='blocked_cache_state'; INSERT INTO metadata(key, value) VALUES('blocked_cache_state', 'stale')\""
for s in [a + b for a, b in SETS]:
    for c in SAY:
        print(f"--db{s} -- {c}")
        print(f"--db{s} -- --no-db {c}")
    for c in SAY[:5] + SAY[9:11]:
        print(f"--db{s}{STALE} -- {c}")
    print(f"--db{s} -- --no-auto-import --no-auto-flush ready --json")
    print(f"--db{s}{STALE} -- --no-auto-import --no-auto-flush blocked --json")
