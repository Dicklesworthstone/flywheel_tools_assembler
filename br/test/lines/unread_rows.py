"""unread_rows.py SEED COUNT: several unsaved issues with a date each that `br` can't read, in trackers of few or many issues whose rows stand in another order than their ids, and commands that export
them: which of these dates does it name? Lines for pairs.py"""
import json, random, sys
R = random.Random(int(sys.argv[1])); COUNT = int(sys.argv[2])
def quoted(t): return "'" + t.replace("'", "'\"'\"'") + "'"
def issue(n): return {"id": f"zz-{n}", "title": f"T{n}", "status": "open", "priority": 1, "issue_type": "task", "created_at": "2025-09-10T10:00:00Z", "updated_at": "2025-10-02T10:00:00Z", "source_repo": ".", "compaction_level": 0, "original_size": 0}
for _ in range(COUNT):
    n = R.choice([4, 5, 6, 12, 60, 100, 140]); at = list(range(4, 4 + n)); R.shuffle(at); late = R.sample(at, min(len(at), R.choice([2, 2, 3, 4, 9]))); sql = ""
    for x in at:
        if R.random() < .3: sql += f"update issues set ephemeral=1 where id='zz-{x}'; "
    sql += "".join(f"insert into dirty_issues(issue_id,marked_at) values('zz-{x}','2026-12-20T00:00:0{k}+00:00'); " for k, x in enumerate(late))
    for k, x in enumerate(R.sample(late, R.randint(1, len(late)))): sql += f"update issues set {R.choice(['created_at', 'updated_at', 'due_at', 'defer_until'])}='word{k}' where id='zz-{x}'; "
    print("--db " + " ".join("--add " + quoted(json.dumps(issue(x))) for x in at) + f" --sql {quoted(sql.strip())} -- " + R.choice(["sync --flush-only --force", "sync --flush-only", "sync", "update zz-1 --title New", "create New", "close zz-1", "comments add zz-2 hello", "label add zz-1 x"])
          + R.choice(["", "", " --json"]))
