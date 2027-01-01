"""unread_kept.py SEED COUNT: an import of a changed file whose lines leave most issues alone, of which several have dates that `br` can't read, in themselves, their links and comments: which of them it comes to
first hangs on the order of the lines, and on where it stores one in between. Lines for pairs.py"""
import json, random, sys
R = random.Random(int(sys.argv[1])); COUNT = int(sys.argv[2])
def quoted(t): return "'" + t.replace("'", "'\"'\"'") + "'"
DATE = "2026-01-02T03:04:05Z"
COMMANDS = ["sync --import-only"] * 6 + ["sync --import-only --json", "sync --reconcile", "sync --reconcile", "sync --reconcile --dry-run", "list", "show zz-4", "graph --all", "graph --all --json", "count", "ready", "update zz-5 -p 0",
            "close zz-6", "comments add zz-4 more", "dep add zz-4 zz-5", "q New", "stats", "sync --status"]
for _ in range(COUNT):
    n = R.randint(3, 8); names = [f"zz-{k}" for k in range(4, 4 + n)]; add = []; notes = 20
    for k in names:
        i = {"id": k, "title": f"Title {k}", "updated_at": DATE, "status": R.choice(["open", "open", "in_progress", "closed"]), "priority": 2, "issue_type": "task", "created_at": DATE}
        if i["status"] == "closed": i["closed_at"] = DATE
        if R.random() < .45:
            i["comments"] = []
            for _ in range(R.randint(1, 2)): notes += 1; i["comments"].append({"id": notes, "issue_id": k, "author": "bob", "text": "hi", "created_at": DATE})
        others = [o for o in names if o > k]
        if others and R.random() < .55: i["dependencies"] = [{"issue_id": k, "depends_on_id": o, "type": R.choice(["related", "blocks", "discovered-from"]), "created_at": DATE} for o in R.sample(others, min(len(others), R.randint(1, 2)))]
        add.append(i)
    R.shuffle(add); sql = ""; word = iter(R.sample(["soon", "never", "later", "x1", "x2", "x3", "x4", "x5", "2025-02-30"], 9))
    for k in R.sample(names, min(n, R.randint(1, 4))):
        for w in R.sample(["issue", "link", "note"], R.choice([1, 1, 2])):
            d = next(word, "y")
            if w == "issue": sql += f"update issues set {R.choice(['created_at', 'due_at', 'defer_until'])}='{d}' where id='{k}';"
            elif w == "link": sql += f"update dependencies set created_at='{d}' where issue_id='{k}';"
            else: sql += f"update comments set created_at='{d}' where issue_id='{k}';"
    if R.random() < .15: sql += f"update issues set status='tombstone',deleted_at='{DATE}' where id='{R.choice(names)}';"
    later = ""; same = R.random() < .25                                     # no line is newer
    if R.random() < .2:                                                     # a line has a comment that the database lacks
        for i in R.sample(add, 1):
            for c in i.get("comments", [])[:1]: later += " --later " + quoted(f'"id": {c["id"]}, "issue_id": "{i["id"]}", "author": "bob", "text": "hi=>"id": {c["id"]}, "issue_id": "{i["id"]}", "author": "bob", "text": "ho')
    for k in R.sample(names, R.choice([1, 1, 1, 2])): later += " --later " + quoted(f'Title {k}", "updated_at": "2026-01=>New {k}", "updated_at": "{"2026-01" if same else R.choice(["2026-02"] * 4 + ["2026-01"])}')
    print("--db " + " ".join("--add " + quoted(json.dumps(i)) for i in add) + f" --sql {quoted(sql)}{later} -- {R.choice(['', '', '', '--no-auto-flush '])}{R.choice(COMMANDS)}")
