"""unread_dates.py SEED COUNT [CONTAINS]: dates in the database that `br` can't read (words, days that no month has, BLOBs, days alone ..), on one or two rows, and one command. Lines for pairs.py.
`br` ends with an error where it reads such a date, and works on where it doesn't: which of the two is what these lines ask"""
import json, random, sys
R = random.Random(int(sys.argv[1])); COUNT = int(sys.argv[2]); ONLY = sys.argv[3] if len(sys.argv) > 3 else ""
def quoted(t): return "'" + t.replace("'", "'\"'\"'") + "'"
WORDS = ["soon", "never", "now", "today", "Tomorrow", "subsec", "NaN", "inf", "a''b", "z", "T", "\u00e9t\u00e9", "2026-02-30T03:04:05+00:00", "2025-02-29 10:00:00", "2025-13-01", "2025-13-01T00:00:00Z", "2025-03-05", "2031-01-01", "2025-04-31",
         "2025-03-05T10:00", "2025-03-05 10:00", "2025-03-05T10:00:00", "2025-03-05 10:00:00 ", " 2025-03-05T10:00:00Z", "2025-03-05T10:00:00Z ", "2025-03-05T25:00:00Z", "2025-03-05T10:61:00Z", "2025-03-05T10:00:61Z", "2025-03-05T10:00:00+25:00",
         "2025-03-05T10:00:00 UTC", "2025/03/05", "05.03.2025", "10:00:00", "10:00", "2460000.5", "2460000", "2470000", "12345", "0", "1", "-1", "1.5", "99999999", "5373484.6", "1741168800", "0000-00-00 00:00:00", "2025-00-10", "2025-1-1", "2025-03-32",
         "9999-12-31", "20250305", "2025-03-05T10:00:00.Z", "+2025-03-05T10:00:00Z", "null", "soon " * 60, "(none)", "2025-03-05T10", "2025-W10-3", "Mar 5 2025", "2025-03-05t10:00", "2031-02-31 10:00:00"]
BLOBS = ["x'3031'", "x''", "x'323032352d30332d30355431303a30303a30305a'", "x'ff00'"]
def bad(): return R.choice(BLOBS) if R.random() < .15 else "'" + R.choice(WORDS if R.random() < .7 else WORDS[:16]) + "'"
# zz-1 open, zz-2 in progress, waits for zz-1, zz-3 closed; and here zz-4 open with a parent, an epic zz-5, zz-6 deferred, zz-7 deleted
C = {"source_repo": ".", "compaction_level": 0, "original_size": 0, "created_by": "ann"}
def issue(n, title, status="open", kind="task", links=(), comments=(), **more):
    i = {"id": f"zz-{n}", "title": title, "status": status, "priority": 2, "issue_type": kind, "created_at": "2025-03-01T10:00:00Z", "updated_at": "2025-03-02T10:00:00Z", **C, **more}
    if links: i["dependencies"] = [{"issue_id": i["id"], "depends_on_id": t, "type": k, "created_at": "2025-03-01T11:00:00Z", "created_by": "ann", "metadata": "{}", "thread_id": ""} for t, k in links]
    if comments: i["comments"] = [{"id": c, "issue_id": i["id"], "author": a, "text": t, "created_at": f"2025-03-04T1{c}:00:00Z"} for c, a, t in comments]
    return i
MORE = [issue(4, "Fourth e", links=[("zz-5", "parent-child"), ("zz-3", "related")], comments=[(2, "ann", "one e"), (3, "bob", "two")]), issue(5, "An epic", kind="epic"), issue(6, "Later", "deferred", "bug", defer_until="2031-01-01T00:00:00Z"),
        issue(7, "Gone", "tombstone", deleted_at="NOW", deleted_by="ann", delete_reason="x", original_type="task")]
MORE = " ".join("--add " + quoted(json.dumps(i).replace('"NOW"', '"2026-12-28T00:00:00Z"')) for i in MORE) + " "
COMMENTS = "--swap " + quoted('"labels":["core","ui"]=>"labels":["core","ui"],"comments":' + json.dumps([{"id": 10 + k, "issue_id": "zz-1", "author": a, "text": t, "created_at": f"2025-03-04T1{k}:00:00Z"} for k, a, t in ((0, "ann", "first"), (1, "bob", "second"))])) + " "
def spoil(more):
    k = R.random(); ids = ["zz-1", "zz-2", "zz-3"] + (["zz-4", "zz-5", "zz-6", "zz-7"] if more else [])
    if k < .68:
        i = R.choice(ids); c = R.choice(["created_at", "updated_at", "updated_at", "due_at", "defer_until", "compacted_at"] + (["closed_at"] * 2 if i == "zz-3" else []) + (["deleted_at"] * 2 if i == "zz-7" else []))
        return f"update issues set {c}={bad()} where id='{i}'; "
    if k < .84: return f"update dependencies set created_at={bad()}" + R.choice(["", " where issue_id='zz-2'", " where issue_id='zz-4'" if more else ""]) + "; "
    return f"update comments set created_at={bad()}" + R.choice(["", " where issue_id='zz-1'", " where id=1", " where author='ann'"]) + "; "
I = "zz-1 zz-1 zz-1 zz-2 zz-2 zz-3 zz-4 zz-5 zz-6 zz-7".split()
def commands():
    i, j = R.choice(I), R.choice(I); js = R.choice(["", " --json", " --json"])
    reads = [f"show {i}", f"show {i} {j}", f"comments {i}", f"comments list {i}", "list", "list --all", "list --long", "list --status closed", "list --status all", "list --status open,in_progress", "list --status tombstone", "list --assignee bob", "list --priority 1", "list --label core",
             "list --unassigned", "list --type bug", "list --limit 2", "list --limit 1 --all", "list --sort updated", "list --sort created -r", "list --deferred", "list --overdue", "list --id zz-1", "list --title-contains thing", "list --desc-contains text", "list --format csv",
             "list --pretty", "list --priority-min 2", "list --fields id,title", "search e", "search thing", "search text --all", "search e --status closed", "search one", "search e --limit 1", "ready", "ready", "ready --limit 1", "ready --include-deferred", "ready --assignee bob",
             "ready --unassigned", "ready --label core", "ready --priority 1", "ready --type task", "ready --sort oldest", "ready --parent zz-5", "scheduler", "blocked", "blocked --detailed", "coordination status", "count", "count --by status", "count --by type",
             "count --by priority", "count --by assignee", "count --by label", "count --status open", "stats", "stats --no-activity", "status", "status --no-activity", "stats --by-type", "stale", "stale --days 1", "stale --days 99999", "stale --status open", "lint", f"lint {i}",
             "lint --status all", "orphans", "changelog", "changelog --since 2025-01-01", "graph --all", f"graph {i}", f"graph --compact {i}", f"dep tree {i}", f"dep tree {i} --direction up", f"dep tree {i} --direction both", f"dep tree {i} --max-depth 1", f"dep list {i}",
             f"dep list {i} --direction up", "dep cycles", f"label list {i}", "label list", "label list-all", f"audit log {i}", "audit summary", "epic status", "epic status --eligible-only", "query list", "sync --status", "info", "where", "doctor --quick", "doctor", "history list",
             "config list", "vcs-status", "agents --check"]
    writes = [f"update {i} --title x", f"update {i} --status in_progress", f"update {i} --status closed", f"update {i} --claim", f"update {i} --priority 0", f"update {i} --due 2027-01-01", f"update {i} --due ''", f"update {i} --defer ''", f"update {i} --add-label k", f"update {i} --parent zz-5",
              f"update {i} --notes n --assignee ann", f"update {i} {j} --title x", f"close {i}", f"close {i} --reason r", f"close {i} --force", f"close {i} --suggest-next", f"close {i} {j}", f"reopen {i}", f"defer {i} --until 2031-01-01", f"defer {i}", f"undefer {i}", f"undefer {i}",
              f"delete {i} --force", f"delete {i} --reason r", f"delete {i} --hard --force", f"delete {i} --cascade --force", f"delete {i} --dry-run", "create T", "create T --parent zz-5", f"create T --deps {i}", f"create T --deps blocks:{i} --type bug", "create T --due 2027-01-01 --labels a,b",
              "create T --dry-run", "q T", f"q T --parent {i}", f"dep add {i} {j}", f"dep add {i} {j} --type related", "dep add zz-1 zz-3", "dep remove zz-2 zz-1", "dep remove zz-4 zz-5", f"dep remove {i} {j}", f"label add {i} n", f"label add {i} {j} n", "label remove zz-1 core",
              f"label remove {i} n", "label rename core kern", f"comments add {i} hello", f"comments add {i} hello --author z", "epic close-eligible", "epic close-eligible --dry-run", "sync --flush-only", "sync --flush-only --force", "sync --import-only", "sync --import-only --force",
              "sync --merge", "sync --reconcile", "sync --reconcile --dry-run", "sync", f"audit record --kind note --issue-id {i}", f"update {i[3:]} --title y", f"show {i[3:]}", f"close {i} --no-auto-flush", f"update {i} --title x --no-auto-flush"]
    c = R.choice(reads if R.random() < .55 else writes)
    second = " + " + R.choice([f"show {i}", "list --json", "sync --flush-only --json", f"update {j} --title z"]) + R.choice(["", " --json"]) if R.random() < .2 and c in writes else ""
    return c + js + second.replace(" --json --json", " --json")
if ONLY == "words":                 # each of them once, where br has to read it
    for w in ["'" + w + "'" for w in WORDS] + BLOBS:
        print("--db --sql " + quoted("update issues set updated_at=" + w + " where id='zz-1'") + " -- show zz-1 --json")
    sys.exit()
n = 0
while n < COUNT:
    more = R.random() < .7; c = commands()
    if not more and any(f"zz-{k}" in c for k in "4567"): continue
    if ONLY not in c: continue
    head = (MORE if more else "") + (COMMENTS if R.random() < .3 else "")
    if "--merge" in c and R.random() < .7: head += '--br "sync --merge --force-db" ' + ('--later-add ' + quoted('{"id":"zz-8","title":"New","status":"open","created_at":"2025-03-01T10:00:00Z","updated_at":"2025-03-02T10:00:00Z"}') + " " if R.random() < .5 else "")
    sql = spoil(more) + (spoil(more) if R.random() < .3 else "")
    if R.random() < .2: sql += "delete from dirty_issues; insert into dirty_issues (issue_id, marked_at) values ('" + R.choice(["zz-1", "zz-2", "zz-3"]) + "', '2025-03-06T00:00:00+00:00'); "
    print(f"--db {head}--sql {quoted(sql.strip())} -- {c}"); n += 1
