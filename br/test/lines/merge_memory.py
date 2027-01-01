"""merge_memory.py SEED COUNT [db]: lines for pairs.py: `sync --merge` with --no-db (with `db`: on a tracker without beads.db), where issues.jsonl and the base of the last merge hold what an import
repairs: deleted and closed issues without closed_at, old names of a status, labels, links and comments that stand there twice, dates in the wrong order, wisps, empty texts"""
import json, random, shlex, sys
R = random.Random(int(sys.argv[1])); DB = len(sys.argv) > 3; C = "2026-01-02T03:04:05Z"
DATES = ["2026-01-02T03:04:05Z", "2026-02-02T03:04:05Z", "2020-01-02T03:04:05Z", "2026-02-02T03:04:05.123456789Z", "2026-02-02T04:04:05+01:00"]
def issue(i):
    d = {"id": i, "title": R.choice(["n", "Ninth thing", "Else"]), "created_at": C, "updated_at": R.choice(DATES)}
    k = R.random()
    if k < .2: d |= {"status": "tombstone", "deleted_at": "2026-12-20T00:00:00Z"} | ({"closed_at": "2026-02-03T00:00:00Z"} if R.random() < .3 else {}) | ({"deleted_by": "ann", "delete_reason": "no use"} if R.random() < .4 else {})
    elif k < .4: d |= {"status": "closed"} | ({"closed_at": "2026-02-02T03:04:05Z"} if R.random() < .6 else {}) | ({"close_reason": "done"} if R.random() < .4 else {})
    elif k < .5: d |= {"status": R.choice(["done", "Completed", "odd", "in_progress", "blocked"])}
    elif k < .55: d |= {"status": "open", "closed_at": "2026-02-02T03:04:05Z"}
    if R.random() < .2: d["labels"] = R.choice([["b", "a"], ["a", "a"], ["x"]])
    if R.random() < .25: d["comments"] = [{"id": R.choice([0, 1, 1, 2, 7, 40]), "issue_id": i, "author": R.choice(["bob", "ann"]), "text": R.choice(["hi", "ho"]), "created_at": R.choice(DATES)} for _ in range(R.choice([1, 2, 2, 3]))]
    if R.random() < .2: d["dependencies"] = [{"issue_id": i, "depends_on_id": R.choice(["zz-1", "zz-2", "zz-404"]), "type": R.choice(["blocks", "related", "parent_child"]), "created_at": R.choice(DATES)} for _ in range(R.choice([1, 1, 2]))]
    for key, values, often in (("description", ["", "text"], .15), ("external_ref", ["", " gh-1 ", "gh-2"], .15), ("assignee", ["", "bob"], .15), ("ephemeral", [True], .06), ("source_repo", ["other"], .05), ("original_size", [5], .05), ("due_at", DATES, .08), ("priority", [0, 4], .2),
                               ("bypassed_policy", [True], .05), ("source_repo_path", ["/x/y"], .05), ("estimated_minutes", [0, 30], .05), ("pinned", [True], .05)):
        if R.random() < often: d[key] = R.choice(values)
    return d
def line(d): return shlex.quote(json.dumps(d))
IDS = ["zz-9", "zz-8", "zz-7", "qq-1", "aa-1", "zz-wisp-1"]
for _ in range(int(sys.argv[2])):
    s = []; mine = [issue(i) for i in R.sample(IDS, R.choice([0, 1, 1, 2, 3]))]
    for d in mine: s.append("--add " + line(d))
    if R.random() < .55:                                 # the base: some as they are, some otherwise, some that are gone by now
        base = [d if R.random() < .5 else issue(d["id"]) for d in mine if R.random() < .7] + [issue(i) for i in IDS if i not in {d["id"] for d in mine} and R.random() < .2]
        s.append("--put " + shlex.quote(".beads/beads.base.jsonl=" + "".join(json.dumps(d).replace("\\", "\\\\") + "\\n" for d in base)))
    if R.random() < .04: s.append("--gone .beads/issues.jsonl")
    way = R.choice(["--merge"] * 3 + ["--merge --force-db", "--merge --force-jsonl", "--merge --force"] * 2 + ["--merge --dry-run", "--merge --force-jsonl --json"])
    print(" ".join(s), "--", ("" if DB else "--no-db ") + R.choice(["", "", "", "--actor bob ", "--quiet "]) + "sync " + way + R.choice(["", "", " --json", " --robot"] if "json" not in way else [""]))
