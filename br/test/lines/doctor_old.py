"""doctor_old.py: lines for test/pairs.py: `doctor explain` and the other parts of `doctor` beside databases of other schemas"""
C = ["doctor explain fm-configs-yaml-malformed", "doctor explain fm-configs-yaml-malformed --json", "doctor explain schema.tables --json", "doctor explain sqlite.integrity_check", "doctor explain nothing-like-it", "doctor health", "doctor health --json", "doctor --quick --json", "doctor --json", "doctor ls --json", "doctor undo --list", "doctor migrate-schema plan --json", "doctor robot-docs"]
Q = ["", "DROP TABLE child_counters;", "DROP TABLE gate_results; DROP TABLE capacity_occupancy;", "ALTER TABLE issues DROP COLUMN prerequisites;", "DROP INDEX idx_issues_status;", "CREATE TABLE extra(a);", "DELETE FROM export_hashes;"]
for v in (0, 4, 9, 18, 19, 20):
    for q in Q:
        for c in C: print(f"""--db --sql "{q} PRAGMA user_version={v}" -- {c}""")
