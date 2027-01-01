"""unread_many.py SEED COUNT: dates that `br` can't read in trackers of few or some sixty issues, and commands that read all of them, those that they print, or none: `count` by groups, `lint`, and `search` with
its limit. Lines for pairs.py"""
import json, random, sys
R = random.Random(int(sys.argv[1])); COUNT = int(sys.argv[2])
def quoted(t): return "'" + t.replace("'", "'\"'\"'") + "'"
WORDS = ["soon", "never", "z", "T", "\u00e9t\u00e9", "2025-02-30", "2025-13-01T00:00:00Z", "2025-03-05 10", " 2025-03-05T10:00:00Z", "Mar 5 2025", "+2025", "(none)"]
def bad(): return R.choice(["x'ff00'", "x'3031'"]) if R.random() < .2 else "'" + R.choice(WORDS) + "'"
def issue(n):
    i = {"id": f"zz-{n}", "title": R.choice(["Alpha", "Beta", "Gamma A", "delta"]) + f" {n}", "status": R.choice(["open"] * 5 + ["in_progress", "blocked", "deferred", "closed", "closed", "tombstone", "draft"]), "priority": R.choice([0, 1, 2, 2, 2, 3, 4]),
         "issue_type": R.choice(["task", "task", "bug", "epic", "chore"]), "created_at": f"2025-0{R.randint(1, 9)}-1{R.randint(0, 3)}T10:00:00Z", "updated_at": "2025-10-02T10:00:00Z", "source_repo": ".", "compaction_level": 0, "original_size": 0}
    if i["status"] == "closed": i["closed_at"] = "2025-10-02T10:00:00Z"
    if i["status"] == "tombstone": i["deleted_at"] = "2026-12-29T00:00:00Z"; i["original_type"] = "task"
    if R.random() < .4: i["labels"] = R.sample(["core", "ui", "l"], R.randint(1, 2))
    if R.random() < .3: i["description"] = "## Acceptance Criteria\n- a\n## Steps to Reproduce\n- b"
    return i
def command(big):
    js = R.choice(["", "", " --json"])
    k = R.random()
    if k < .45:
        return "count" + R.choice([" --by label"] * 4 + [" --by-label", " --by status", " --by priority", " --by type", " --by assignee", " --by-status", ""]) + R.choice(["", " --include-closed"]) + R.choice(["", " --include-templates"]) + js
    if k < .65: return "lint" + R.choice(["", " --status all", " --status all", " --status closed", " --status open", " --type bug", f" zz-{R.randint(4, 9)}"]) + js
    return "search " + R.choice(["a", "A", "alpha", "1", "zz", "Gamma"]) + R.choice(["", " --all"]) + R.choice(["", "", f" --limit {R.choice([0, 1, 2, 3, 5, 20, 49, 50, 51])}", f" --limit {R.randint(1, 12)}"]) + js
for _ in range(COUNT):
    n = R.choice([R.randint(5, 12), R.randint(5, 12), R.randint(50, 60), R.randint(66, 80), R.randint(90, 140)])
    at = list(range(4, 4 + n)); made = {k: issue(k) for k in at}; add = " ".join("--add " + quoted(json.dumps(made[k])) for k in at); sql = ""
    for k in at:
        if R.random() < .12: sql += f"update issues set is_template=1 where id='zz-{k}'; "
    for k in R.sample(at, R.choice([1, 1, 1, 2, 3])): sql += f"update issues set {R.choice(['created_at'] * 4 + ['updated_at', 'updated_at', 'due_at'] + ['closed_at'] * 2 * (made[k]['status'] == 'closed'))}={bad()} where id='zz-{k}'; "
    print(f"--db {add} --sql {quoted(sql.strip())} -- {command(n > 20)}")
