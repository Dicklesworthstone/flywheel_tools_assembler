"""foreign_keys.py: lines for test/pairs.py: rows of an issue that isn't there, which another program put into the database, and a merge behind them"""
T = "2026-01-02T03:04:05Z"; Z = "2026-01-02T03:04:05+00:00"
K = {"label": "INSERT INTO labels(issue_id, label) VALUES('zz-9', 'old')", "comment": f"INSERT INTO comments(issue_id, author, text, created_at) VALUES('zz-9', 'eve', 'left', '{Z}')", "blocks": f"INSERT INTO dependencies(issue_id, depends_on_id, type, created_at, created_by) VALUES('zz-9', 'zz-1', 'blocks', '{Z}', 'eve')",
     "related": f"INSERT INTO dependencies(issue_id, depends_on_id, type, created_at, created_by) VALUES('zz-9', 'zz-1', 'related', '{Z}', 'eve')", "child": f"INSERT INTO dependencies(issue_id, depends_on_id, type, created_at, created_by) VALUES('zz-9', 'zz-1', 'parent-child', '{Z}', 'eve')",
     "childofblocked": f"INSERT INTO dependencies(issue_id, depends_on_id, type, created_at, created_by) VALUES('zz-9', 'zz-2', 'parent-child', '{Z}', 'eve')", "event": f"INSERT INTO events(issue_id, event_type, actor, created_at) VALUES('zz-9', 'created', 'eve', '{Z}')", "toblocked": f"INSERT INTO dependencies(issue_id, depends_on_id, type, created_at, created_by) VALUES('zz-3', 'zz-9', 'blocks', '{Z}', 'eve')"}
for n, k in K.items():
    for w in ("", " --later 'First thing=>Theirs'"):
        for c in ("sync --merge", "sync --merge --force-db", "sync --merge --force-jsonl --json", "--no-auto-import update zz-1 --title q", "--no-auto-import close zz-1", "--no-auto-import dep add zz-3 zz-1", "sync --import-only --force", "ready --json", "close zz-1 --force", "sync --reconcile --json"): print(f"--db --sql \"{k}\"{w} -- {c}")
for n, k in K.items():
    for c in ("sync --migrate-source-repo-path /a", "sync --migrate-source-repo-path /a --json", "sync --merge --force-db --json", "sync --reconcile", "create q"): print(f"--db --sql \"{k}\" -- {c}")
