"""loose_more.py: lines for pairs.py, beside loose_locks.py's: lock files that others may read, beside everything else that a repair meets"""
M = (("both", "--mode .beads/beads.db-fsqlite-ns-gate=664 --mode .beads/beads.db-fsqlite-ns-use=664"), ("gate", "--mode .beads/beads.db-fsqlite-ns-gate=644"), ("use", "--mode .beads/beads.db-fsqlite-ns-use=666"), ("tight db", "--mode .beads/beads.db=600 --mode .beads/beads.db-fsqlite-ns-gate=640"))
S = (("", ""), ("label", "insert into labels(issue_id,label) values ('zz-gone','x')"), ("tomb", "update issues set status='tombstone', deleted_at='2026-01-02T03:04:05Z' where id='zz-1'"), ("stale", "update metadata set value='stale' where key='blocked_cache_state'"),
     ("short", "drop table gate_results"), ("short2", "insert into labels(issue_id,label) values ('zz-gone','x'); drop index idx_labels_label"), ("counters", "drop table child_counters"), ("v18", "pragma user_version=18"), ("v20", "pragma user_version=20"), ("v0", "pragma user_version=0"),
     ("merge", "insert into metadata(key,value) values('sync_merge_pending','{}')"), ("unsaved", "update issues set title='Unsaved', updated_at='2026-03-06T10:00:00Z' where id='zz-1'; insert into dirty_issues(issue_id,marked_at) values('zz-1','2026-03-06T10:00:00Z')"))
C = ("doctor --repair", "doctor --repair --dry-run", "doctor --repair-indexes")
E = "--link bin/git=/usr/bin/git --env PATH=HERE/bin"
for _, sql in S:
    for n, m in M:
        for c in C: print(E, "--db", f'--sql "{sql}"' if sql else "", "--after", m, "--", c)
for c in (*C, "doctor --repair --json", "doctor --repair --no-db", "doctor --repair --no-db --dry-run", "doctor --repair --only fm-state_files-db-sidecar-mode", "doctor --repair --only fm-configs-jsonl-crlf", "doctor --repair -q", "doctor --repair --allow-repeated-repair", "doctor undo latest", "doctor --repair --lock-timeout 100"):
    for h in ("", "--hurt idx_events_type", "--hurt idx_events_type:zero", "--hurt issues"):
        for n, m in M[:2]: print(E, "--db", h, "--after", m, "--", c)
for c in C:
    for x in ("--put .beads/beads.db=text", "--put .beads/beads.db=", "--gone .beads/issues.jsonl", "--gone .beads/beads.db"): print(E, "--db", "--after", M[0][1], x, "--", c)
