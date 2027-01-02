"""orphan_rows.py: lines for test/pairs.py: another program deleted an issue and left its labels, links, comments and other rows; or put such rows there. Nothing may come twice when the issue comes again"""
import json
T = "2026-01-02T03:04:05Z"; Z = "2026-01-02T03:04:05+00:00"
def I(i, t, **k): return "'" + json.dumps({"id": i, "title": t, "status": "open", "priority": 2, "issue_type": "task", "created_at": T, "updated_at": T, **k}) + "'"
REL = f"INSERT OR IGNORE INTO labels(issue_id, label) VALUES('zz-2', 'old'); INSERT INTO comments(issue_id, author, text, created_at) VALUES('zz-2', 'eve', 'left', '{Z}')"
ORPH = f"INSERT INTO labels(issue_id, label) VALUES('zz-9', 'old'); INSERT INTO comments(issue_id, author, text, created_at) VALUES('zz-9', 'eve', 'left', '{Z}'); INSERT INTO dependencies(issue_id, depends_on_id, type, created_at, created_by) VALUES('zz-9', 'zz-1', 'blocks', '{Z}', 'eve')"
NINE = "--later-add " + I("zz-9", "Nine", labels=["old", "new"], comments=[{"id": 1, "issue_id": "zz-9", "author": "ann", "text": "hey", "created_at": T}], dependencies=[{"issue_id": "zz-9", "depends_on_id": "zz-1", "type": "blocks", "created_at": T, "created_by": "ann"}])
G = "DELETE FROM issues WHERE id='zz-2'"
SET = [f'--sql "{G}"', f'--sql "{G}" --later-add {I("zz-8", "Eight")}', f'--sql "{G}" --later "First thing=>Theirs"', f'--sql "{G}" --later "Second thing=>Theirs"', f'--sql "{REL}; {G}" --later "Second thing=>Theirs"', f'--sql "{ORPH}" {NINE}', f'--sql "{ORPH}" --later "First thing=>Theirs"', f'--sql "{G}; DELETE FROM export_hashes WHERE issue_id=\'zz-2\'"',
       f"--sql \"{G}; INSERT INTO dirty_issues(issue_id, marked_at) VALUES('zz-2', '{Z}')\"", f"--sql \"INSERT OR REPLACE INTO close_metadata(issue_id, bypassed_policy, bypass_reason, recorded_at) VALUES('zz-9', 1, 'why', '{Z}'); INSERT INTO events(issue_id, event_type, actor, created_at) VALUES('zz-9', 'created', 'eve', '{Z}')\" {NINE}"]
C = ["sync " + x for x in ("--merge", "--merge --force-db", "--merge --force-jsonl", "--merge --force-newer", "--import-only", "--import-only --force", "--import-only --rebuild", "--import-only --orphans allow", "--import-only --orphans skip", "--import-only --orphans resurrect", "--flush-only", "--flush-only --force", "--reconcile", "--reconcile --dry-run", "--reconcile-additive --json", "--status")]
C += ["list --json", "show zz-2 --json", "show zz-9 --json", "create hello", "update zz-1 --title x", "update zz-9 --title x", "dep add zz-1 zz-2", "close zz-1", "delete zz-1", "ready --json", "stats --json", "comments zz-9", "label list-all", "--no-db sync --merge", "--no-auto-import update zz-1 --title q", "--allow-stale list --json"]
for s in SET:
    for c in C: print(f"--db {s} -- {c}")
