"""taken_dates.py SEED COUNT [CONTAINS]: dates in the database that `br` can't read, and an issues.jsonl that somebody has changed: it is imported first. Lines for pairs.py.
What an import reads of the old rows decides: the lines of the file are newer, older or equal, gone, of another created_at, with other comments, or new ones with a link to an old issue"""
import importlib.util, copy, json, random, sys
argv, sys.argv = sys.argv, [sys.argv[0], sys.argv[1], "0"]
spec = importlib.util.spec_from_file_location("unread_dates", __file__.replace("taken_dates", "unread_dates")); o = importlib.util.module_from_spec(spec); spec.loader.exec_module(o)
R = random.Random(int(argv[1]) + 7777); o.R = R; COUNT = int(argv[2]); ONLY = argv[3] if len(argv) > 3 else ""
K = {"source_repo": ".", "compaction_level": 0, "original_size": 0}
BASE = [{"id": "zz-1", "title": "First thing", "status": "open", "priority": 1, "issue_type": "task", "created_at": "2025-03-01T10:00:00Z", "created_by": "ann", "updated_at": "2025-03-02T10:00:00Z", "labels": ["core", "ui"], **K},
        {"id": "zz-2", "title": "Second thing", "description": "Some text", "status": "in_progress", "priority": 2, "issue_type": "bug", "assignee": "bob", "created_at": "2025-03-01T11:00:00Z", "created_by": "ann", "updated_at": "2025-03-03T10:00:00Z", **K,
         "dependencies": [{"issue_id": "zz-2", "depends_on_id": "zz-1", "type": "blocks", "created_at": "2025-03-01T11:00:00Z", "created_by": "ann", "metadata": "{}", "thread_id": ""}],
         "comments": [{"id": 1, "issue_id": "zz-2", "author": "bob", "text": "hello", "created_at": "2025-03-04T10:00:00Z"}]},
        {"id": "zz-3", "title": "Closed", "status": "closed", "priority": 3, "issue_type": "task", "created_at": "2025-03-01T12:00:00Z", "created_by": "ann", "updated_at": "2025-03-05T10:00:00Z", "closed_at": "2025-03-05T10:00:00Z", "close_reason": "done", **K}]
FOUR = [o.issue(4, "Fourth e", links=[("zz-5", "parent-child"), ("zz-3", "related")], comments=[(2, "ann", "one e"), (3, "bob", "two")]), o.issue(5, "An epic", kind="epic"), o.issue(6, "Later", "deferred", "bug", defer_until="2031-01-01T00:00:00Z"),
        o.issue(7, "Gone", "tombstone", deleted_at="2026-12-28T00:00:00Z", deleted_by="ann", delete_reason="x", original_type="task")]
def link(a, b, kind="blocks"): return {"issue_id": a, "depends_on_id": b, "type": kind, "created_at": "2025-03-01T11:00:00Z", "created_by": "ann", "metadata": "{}", "thread_id": ""}
def note(n, i, t): return {"id": n, "issue_id": i, "author": "eve", "text": t, "created_at": "2025-03-06T10:00:00Z"}
def changed(all_, spoiled):
    out = []; what = []
    for i in all_:
        i = copy.deepcopy(i); near = i["id"] in spoiled
        k = R.choice(["same", "newer", "newer", "gone", "gone", "older", "equal", "moved", "note", "newnote"]) if near or R.random() < .35 else "same"
        what.append(k)
        if k == "gone": continue
        if k in ("newer", "newnote"): i["updated_at"] = "2026-10-01T00:00:00Z"; i["title"] += " n"
        if k == "older": i["updated_at"] = "2025-03-01T12:30:00Z"; i["title"] += " o"
        if k == "equal": i["title"] += " q"
        if k == "moved": i["created_at"] = "2025-02-01T00:00:00Z"; i["updated_at"] = R.choice([i["updated_at"], "2026-10-01T00:00:00Z"])
        if k in ("note", "newnote"): i.setdefault("comments", []).append(note(40, i["id"], "late"))
        if k == "newer" and R.random() < .3: i.pop("comments", 0); i.pop("dependencies", 0)
        out.append(i)
    if R.random() < .5 or all(w == "same" for w in what):
        n = o.issue(9, "Ninth"); n["created_at"] = "2025-04-01T00:00:00Z"; n["updated_at"] = "2025-04-02T00:00:00Z"
        if R.random() < .7: n["dependencies"] = [link("zz-9", t, R.choice(["blocks", "related"])) for t in R.sample([a["id"] for a in all_], R.choice([1, 1, 2]))]
        out.insert(R.choice([0, len(out)]), n)
    if R.random() < .15: out.append(dict(o.issue(8, "Wisp", ephemeral=True)))
    return out
SYNC = ["sync --import-only", "sync --import-only --json", "sync --import-only --rename-prefix", "sync --import-only --force", "sync --reconcile", "sync --reconcile --json", "sync --reconcile --dry-run", "sync --flush-only", "sync", "sync --merge", "sync --status"]
n = 0
while n < COUNT:
    more = R.random() < .6; c = R.choice(SYNC) if R.random() < .4 else o.commands(R) if o.commands.__code__.co_argcount else o.commands()
    if not more and any(f"zz-{k}" in c for k in "4567"): continue
    if ONLY not in c: continue
    sql = o.spoil(more) + (o.spoil(more) if R.random() < .3 else "")
    hit = {f"zz-{k}" for k in "1234567" if f"zz-{k}'" in sql} or {"zz-2", "zz-4"}
    lines = changed(copy.deepcopy(BASE) + (copy.deepcopy(FOUR) if more else []), hit)
    text = "".join(json.dumps(i, separators=(",", ":"), ensure_ascii=False) + "\\n" for i in lines)
    print(f"--db {o.MORE if more else ''}--sql {o.quoted(sql.strip())} --after --put {o.quoted('.beads/issues.jsonl=' + text)} -- {c}"); n += 1
