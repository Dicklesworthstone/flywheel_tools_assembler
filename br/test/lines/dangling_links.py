"""dangling_links.py SEED COUNT: lines for pairs.py: issues.jsonl where a link leads to an issue that isn't there, or that no import takes: with and without a database, `sync` in its ways and commands that import first"""
import json, random, shlex, sys
R = random.Random(int(sys.argv[1]))
def issue(i):
    d = {"id": i, "title": R.choice(["n", "Ninth"]), "created_at": "2026-01-02T03:04:05Z", "updated_at": "2026-01-02T03:04:05Z"}
    if "wisp" in i and R.random() < .5 or R.random() < .25: d["ephemeral"] = True
    if R.random() < .1: d.update(status="tombstone", deleted_at="2026-12-20T00:00:00Z")
    if R.random() < .7:
        ends = R.sample(["zz-1", "zz-77", "zz-9", "zz-8", "zz-wisp-7", "external:ab:x", "zz-3"], R.choice([1, 1, 2]))
        d["dependencies"] = [{"issue_id": i, "depends_on_id": e, "type": R.choice(["blocks", "blocks", "related", "parent-child"]), "created_at": "2025-03-01T11:00:00Z"} for e in ends if e != i]
    if R.random() < .15: d["comments"] = [{"id": 7, "issue_id": i, "author": "ann", "text": "hi", "created_at": "2025-03-01T11:00:00Z"}]
    return d
for _ in range(int(sys.argv[2])):
    got = [issue(i) for i in R.sample(["zz-9", "zz-8", "zz-wisp-7"], R.choice([1, 2, 2, 3]))]
    way = R.choice(["--add", "--add", "--later-add", "--br"])
    how = " ".join(("--later-add " if way == "--later-add" else "--add ") + shlex.quote(json.dumps(d)) for d in got)
    command = R.choice(["sync --reconcile", "sync --reconcile", "sync --reconcile --json", "--no-db sync --reconcile", "sync --reconcile --dry-run", "sync --import-only", "sync --import-only --force", "sync --import-only --rebuild",
                        "sync --flush-only", "sync --merge", "sync --status", "list --json", "ready", "blocked", "update zz-1 --title New", "comments add zz-1 hi", "close zz-1", "dep cycles", "sync --flush-only --force"])
    print(("--db " if way == "--later-add" else "") + how + (" --br list" if way == "--br" else ""), "--", command)
