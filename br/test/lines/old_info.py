"""old_info.py: lines for test/pairs.py: `info` and `where` with --no-db beside databases of other schemas"""
C = ["info", "info --json", "info --schema", "info --schema --json", "info --projections", "info --projections --json", "info --thanks", "info --whats-new --json", "where", "where --json", "config get issue_prefix", "config list --json"]
Q = ["", "DROP TABLE child_counters;", "DROP TABLE gate_results; DROP TABLE capacity_occupancy;", "DROP TABLE close_metadata;", "ALTER TABLE issues DROP COLUMN prerequisites;", "DELETE FROM config;", "DELETE FROM issues;", "DROP TABLE blocked_issues_cache;", "UPDATE metadata SET value='stale' WHERE key='blocked_cache_state';"]
for v in (0, 4, 18, 19, 20):
    for q in Q:
        for c in C: print(f"""--db --sql "{q} PRAGMA user_version={v}" -- --no-db {c}""")
    for c in C: print(f"""--db --sql "PRAGMA user_version={v}" -- {c}""")
