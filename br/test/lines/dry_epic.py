"""dry_epic.py: lines for test/pairs.py: epic close-eligible --dry-run, which changes nothing and counts as a command that reads; and the errors of `status`, the other name of `stats`, in each format"""
T = "2026-01-02T03:04:05Z"
E = f"""--db --add '{{"id": "zz-e", "title": "E", "status": "open", "priority": 1, "issue_type": "epic", "created_at": "{T}", "updated_at": "{T}"}}' --add '{{"id": "zz-d", "title": "D", "status": "closed", "priority": 1, "issue_type": "task", "created_at": "{T}", "updated_at": "{T}", "closed_at": "{T}", "dependencies": [{{"issue_id": "zz-d", "depends_on_id": "zz-e", "type": "parent-child", "created_at": "{T}", "created_by": "a"}}]}}'"""
NEW = f"""--later-add '{{"id": "zz-9", "title": "Nine", "status": "open", "priority": 1, "issue_type": "task", "created_at": "{T}", "updated_at": "{T}"}}'"""
S = ["", "--sql 'PRAGMA user_version=0'", "--sql 'PRAGMA user_version=9'", "--sql 'PRAGMA user_version=18'", "--sql 'PRAGMA user_version=25'", NEW, "--later-add '<<<<<<< HEAD'", "--later-add '{bad'", """--sql "UPDATE issues SET title='mine' WHERE id='zz-1'; INSERT OR REPLACE INTO dirty_issues(issue_id, marked_at) VALUES('zz-1', '2026-01-02T03:04:05Z')\"""",
     """--sql "INSERT INTO metadata(key, value) VALUES('sync_merge_pending_v1', '{}')\"""", "--gone .beads/issues.jsonl", "--after --mode .beads=555"]
C = [f"{g}epic close-eligible{o}" for g in ("", "--no-db ", "--no-auto-import ", "--no-auto-flush ", "--no-auto-import --no-auto-flush ", "--allow-stale ") for o in (" --dry-run", " --dry-run --json", "")]
C += ["epic close-eligible --dry-run --transition-comment x", "--no-db epic close-eligible --dry-run --transition-comment x --json", "-q epic close-eligible --dry-run", "status --format json", "status --format toon", "status --robot", "stats --format toon", "status --format text", "--no-db status --format toon", "status --format toon --activity-hours 0"]
for s in S:
    for c in C: print(f"{E} {s} -- {c}".replace("  ", " "))
for c in ("status", "stats"):
    for f in ("json", "toon", "text", "bad"):
        for w in ("", "--lock-timeout x ", "--db nix/x.db ", "--db issues.jsonl "): print(f"--db -- {w}{c} --format {f}"); print(f"--db --after --put .beads/config.yaml='a: [' -- {w}{c} --format {f}")
