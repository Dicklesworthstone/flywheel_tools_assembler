"""unread_flush.py SEED COUNT: exports of trackers with ephemeral issues, deleted ones (some past their retention) and changes that aren't saved yet, whose dates (or those of their links and comments)
`br` can't read. Lines for pairs.py"""
import json, random, sys
R = random.Random(int(sys.argv[1])); COUNT = int(sys.argv[2])
def quoted(t): return "'" + t.replace("'", "'\"'\"'") + "'"
WORDS = ["soon", "never", "z", "2025-02-30", "2025-13-01T00:00:00Z", "2025-03-05 10", "+2025"]
def bad(): return "x'ff00'" if R.random() < .15 else "'" + R.choice(WORDS) + "'"
def issue(n, name):
    i = {"id": name, "title": f"Thing {n}", "status": R.choice(["open", "open", "in_progress", "closed"]), "priority": R.randint(0, 4), "issue_type": R.choice(["task", "bug"]),
         "created_at": f"2025-0{R.randint(1, 9)}-10T10:00:00Z", "updated_at": "2025-10-02T10:00:00Z", "source_repo": ".", "compaction_level": 0, "original_size": 0}
    if i["status"] == "closed": i["closed_at"] = "2025-10-02T10:00:00Z"
    if R.random() < .5: i["dependencies"] = [{"issue_id": i["id"], "depends_on_id": f"zz-{R.randint(1, 3)}", "type": R.choice(["blocks", "related"]), "created_at": "2025-03-01T11:00:00Z", "created_by": "ann", "metadata": "{}", "thread_id": ""}]
    if R.random() < .5: i["comments"] = [{"id": 10 * n + k, "issue_id": i["id"], "author": "bob", "text": f"note {k}", "created_at": f"2025-03-0{k + 3}T10:00:00Z"} for k in range(R.randint(1, 3))]
    if R.random() < .3: i["labels"] = ["core"]
    return i
for _ in range(COUNT):
    made = [issue(n, f"zz-{n}") for n in range(4, 4 + R.randint(2, 5))]; ids = [i["id"] for i in made]; passing = [x for x in ids if R.random() < .4]; gone = [x for x in ids if R.random() < .4]; late = [x for x in ids if R.random() < .3]
    sql = "".join(f"update issues set ephemeral=1 where id='{x}'; " for x in passing)
    sql += "".join(f"update issues set status='tombstone', deleted_at='{R.choice(['2026-12-20T00:00:00Z', '2024-01-05T00:00:00Z'])}', delete_reason='x' where id='{x}'; " for x in gone)
    at = list(late); R.shuffle(at); sql += "".join(f"insert into dirty_issues(issue_id,marked_at) values('{x}','2026-12-2{k}T00:00:00+00:00'); " for k, x in enumerate(at))
    for _ in range(R.choice([0, 1, 1, 1, 1, 2, 3])):
        x = R.choice((passing + gone) * 4 + ids)
        sql += R.choice([f"update issues set {R.choice(['created_at', 'updated_at', 'due_at', 'defer_until', 'deleted_at'])}={bad()} where id='{x}'; ", f"update dependencies set created_at={bad()} where issue_id='{x}'; ",
                         f"update comments set created_at={bad()} where issue_id='{x}'; "])
    add = " ".join("--add " + quoted(json.dumps(i, ensure_ascii=False)) for i in made); more = ""
    if R.random() < .12: more = " --after --gone .beads/issues.jsonl"
    elif R.random() < .15: more = " --after --put '.beads/config.yaml=deletions_retention_days: 30\\n'"
    print(f"--db {add} --sql {quoted(sql.strip())}{more} -- sync " + R.choice(["--flush-only --force"] * 5 + ["--flush-only", "--flush-only", ""]) + R.choice(["", "", " --json"]))
