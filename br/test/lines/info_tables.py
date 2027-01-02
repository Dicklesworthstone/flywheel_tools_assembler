"""info_tables.py: lines for test/pairs.py: what `info` shows of databases that lack a table or have one more, in every form"""
C = ["info --schema --projections", "info --schema --projections --format toon", "--quiet info --schema", "info --schema --json"]
Q = ["", "DROP TABLE child_counters;", "DROP TABLE gate_results; DROP TABLE capacity_occupancy;", "ALTER TABLE issues DROP COLUMN prerequisites;", "DROP TABLE blocked_issues_cache;", "DROP TABLE metadata;", "DROP TABLE config;", "DROP TABLE dependencies;",
     "CREATE TABLE extra(a);", "CREATE TABLE Zoo(a); CREATE TABLE _a(b);", "CREATE TABLE \\\"two words\\\"(a);", "DROP TABLE blocked_issues_cache; DROP TABLE child_counters;", "UPDATE metadata SET value='stale' WHERE key='blocked_cache_state'; DROP TABLE child_counters;",
     "DELETE FROM blocked_issues_cache;", "ALTER TABLE issues RENAME COLUMN pinned TO pinnt;", "ALTER TABLE issues ADD COLUMN more TEXT;"]
for v in (0, 4, 19, 20):
    for q in Q:
        for c in C:
            for t in ("", " --tty 80", " --tty 200"):
                if t and "toon" not in c and "json" not in c or not t: print(f"""--db --sql "{q} PRAGMA user_version={v}"{t} -- --no-db {c}""")
