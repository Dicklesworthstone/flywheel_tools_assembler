"""sync_ways.py SEED COUNT: lines for pairs.py: every way of `sync` with the switches that can stand before and behind it, on trackers in all kinds of states: unsaved changes, a changed
issues.jsonl, both, no database, no issues.jsonl, a base of an earlier merge, conflict markers, a merge that waits, deleted issues"""
import json, random, shlex, sys
R = random.Random(int(sys.argv[1]))
def issue(i, **more):
    return {"id": i, "title": R.choice(["n", "Ninth thing"]), "created_at": "2026-01-02T03:04:05Z", "updated_at": R.choice(["2026-01-02T03:04:05Z", "2026-02-02T03:04:05Z", "2020-01-02T03:04:05Z"]), **more}
def line(d): return shlex.quote(json.dumps(d) if isinstance(d, dict) else d)
def add():
    k = R.random()
    if k < .5: return issue(R.choice(["zz-9", "zz-8"]), **({"labels": ["x"]} if R.random() < .2 else {}))
    if k < .7: return issue(R.choice(["zz-9", "zz-7"]), status="tombstone", deleted_at="2026-12-20T00:00:00Z")
    if k < .8: return issue("qq-1")
    if k < .9: return issue("zz-9", status="closed", closed_at="2026-02-02T03:04:05Z")
    return R.choice(["<<<<<<< HEAD", "{broken", "", "[]"])
MODES = ["--merge", "--merge", "--merge --force-db", "--merge --force-jsonl", "--merge --force", "--merge --dry-run", "--reconcile", "--reconcile", "--reconcile --dry-run", "--flush-only", "--flush-only --force",
         "--flush-only --allow-external-jsonl", "--import-only", "--import-only --force", "--import-only --rebuild", "--import-only --rename-prefix", "--import-only --orphans skip", "--status", "--witness", "",
         "--export --force", "--flush-only --error-policy best-effort", "--flush-only --manifest", "--migrate-source-repo-path", "--import-only --dry-run", "--flush-only --dry-run", "--merge --no-auto-import"]
BEFORE = ["update zz-1 --title Else --no-auto-flush", "close zz-3 --no-auto-flush", "delete zz-3 --force --no-auto-flush", "create Tenth --silent --no-auto-flush", "comments add zz-1 hi --no-auto-flush",
          "label add zz-2 l --no-auto-flush", "delete zz-2 --hard --force --no-auto-flush", "close zz-3", "delete zz-3 --force", "config set color true"]
SQL = ["insert into metadata values ('sync_merge_pending_v2','{}')", "insert into metadata values ('sync_merge_pending_v1','{}')", "delete from metadata where key like 'jsonl%'", "delete from export_hashes",
       "insert or replace into metadata values ('needs_flush','true')", "delete from dirty_issues"]
CONFIG = ["issue_prefix: zz\nno-db: true\n", "issue_prefix: ab\n", "issue_prefix: zz\nno-auto-flush: true\n", "issue_prefix: zz\nsync:\n  history: 2\n"]
FRONT = ["", "", "", "--no-db ", "--no-db ", "--no-auto-import ", "--no-auto-flush ", "--allow-stale ", "--lock-timeout 50 ", "--quiet ", "--no-db --allow-stale ", "--actor bob "]
for _ in range(int(sys.argv[2])):
    s = []
    db = R.random() < .75
    if db: s.append("--db")
    if R.random() < .3: s.append("--br " + shlex.quote("sync --merge --force-jsonl") if db else "--add " + line(add()))
    for _ in range(R.choice([0, 0, 1, 1, 2])):
        if db: s.append("--br " + shlex.quote(R.choice([b for b in BEFORE if "Tenth" not in b or R.random() < .1])))
    for _ in range(R.choice([0, 0, 1, 1, 2])): s.append(("--later-add " if db else "--add ") + line(add()))
    if db and R.random() < .15: s.append("--later " + shlex.quote("First thing=>Another thing"))
    if db and R.random() < .12: s.append("--sql " + shlex.quote(R.choice(SQL)))
    if R.random() < .05: s.append(R.choice(["--gone", "--after --gone"]) + " .beads/issues.jsonl")
    if R.random() < .1: s.append("--put " + shlex.quote(".beads/config.yaml=" + R.choice(CONFIG).replace("\n", "\\n")))
    print(" ".join(s), "--", f"{R.choice(FRONT)}sync {R.choice(MODES)}".rstrip() + R.choice(["", "", "", " --json", " --json", " --quiet", " --robot"]))
