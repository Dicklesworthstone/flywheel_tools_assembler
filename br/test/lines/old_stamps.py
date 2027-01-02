"""old_stamps.py: lines for test/pairs.py: beside times of 2020 in the tables that only br itself reads, which of them does a command write anew, and which stay?"""
T = "2026-01-02T03:04:05Z"; O = "2020-01-02T03:04:05.000000006+00:00"
OLD = f"UPDATE export_hashes SET exported_at='{O}'; UPDATE metadata SET value='{O}' WHERE key IN ('last_export_time','last_import_time'); UPDATE blocked_issues_cache SET blocked_at='{O}'; UPDATE close_metadata SET recorded_at='{O}'; UPDATE events SET created_at='{O}'"
def I(i, t, **k):
    import json; return "'" + json.dumps({"id": i, "title": t, "status": "open", "priority": 2, "issue_type": "task", "created_at": T, "updated_at": T, **k}) + "'"
D = f"INSERT OR REPLACE INTO dirty_issues(issue_id, marked_at) VALUES('zz-1', '{O}')"
def S(*q): return '--sql "' + "; ".join((OLD,) + q) + '"'
NEW = {"id": "zz-1", "title": "theirs", "updated_at": "2026-09-01T00:00:00Z"}
SET = {"plain": S(), "mine": S("UPDATE issues SET title='mine', updated_at='2026-08-01T00:00:00+00:00' WHERE id='zz-1'", D), "dirty": S(D),
       "other hash": S("UPDATE export_hashes SET content_hash='ab' WHERE issue_id='zz-2'"), "lost row": S("DELETE FROM export_hashes WHERE issue_id='zz-2'"), "too many": S(f"INSERT INTO export_hashes(issue_id, content_hash, exported_at) VALUES('zz-gone', 'ab', '{O}')"),
       "flush due": S("DELETE FROM metadata WHERE key='needs_flush'", "INSERT INTO metadata(key, value) VALUES('needs_flush', 'true')"), "gone in db": S("DELETE FROM issues WHERE id='zz-2'"),
       "theirs new": S() + f" --later-add {I('zz-9', 'Nine')}", "theirs changed": S() + " --later 'First thing=>Theirs'", "both": S("UPDATE issues SET title='mine', updated_at='2026-08-01T00:00:00+00:00' WHERE id='zz-1'", D) + f" --later-add {I('zz-9', 'Nine')}"}
C = [f"{g}sync {m}" for m in ("--merge", "--merge --force-db", "--merge --force-jsonl", "--merge --json", "--flush-only", "--flush-only --force", "--import-only", "--import-only --force", "--import-only --rebuild", "--reconcile --json", "--reconcile --dry-run", "--reconcile-additive", "--migrate-source-repo-path /a --json", "--flush-only --force --json", "--import-only --orphans allow") for g in ("",)]
C += ["update zz-1 --title x", "update zz-2 --priority 0 --json", "create hello", "close zz-1", "close zz-1 zz-2 --force", "delete zz-2", "delete zz-2 --hard", "dep add zz-1 zz-2", "dep remove zz-1 zz-2", "label add zz-1 zz-2 k", "label rename a b", "comments add zz-1 hi", "reopen zz-2", "update zz-1 --title 'First thing'",
      "--no-auto-flush update zz-1 --title x", "--no-auto-import update zz-1 --title x", "list --json", "ready --json", "epic close-eligible", "config set a.b c", "config delete a.b", "query save q --status open", "audit record --kind x --model m", "defer zz-1", "undefer zz-1", "doctor --repair --json", "history restore x", "gate list --json", "orphans --fix", "blocked --json", "stats --json"]
for s in SET.values():
    for c in C: print(f"--db {s} -- {c}")
