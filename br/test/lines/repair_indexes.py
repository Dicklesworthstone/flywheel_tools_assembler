"""repair_indexes.py: lines for pairs.py: `doctor --repair-indexes`: the name of its copy and what is in it, and a database that lacks a table or an index"""
TABLES = ("blocked_issues_cache", "capacity_exemptions", "capacity_exemption_history", "capacity_occupancy", "child_counters", "close_metadata", "comments", "config", "dependencies", "dirty_issues", "events", "export_hashes",
          "gate_result_history", "gate_results", "issues", "labels", "metadata")
INDEXES = ("idx_events_type", "idx_labels_label", "idx_issues_status", "idx_metadata_key", "idx_blocked_cache_blocked_at")
for name in ("copy.sqlite", "copy.db", "copy", "a.b.c", ".hid", "x.db.old"):
    for command in ("doctor --repair-indexes", "doctor --repair-indexes --dry-run"): print(f"--db --br '--db {name} list' -- --db {name} {command}")
print("--db --br '--db copy.db list' --br '--db copy.db create Third' -- --db copy.db doctor --repair-indexes")
for lack in [f"table {t}" for t in TABLES] + [f"index {i}" for i in INDEXES] + ["table gate_results; drop table events; drop index idx_labels_label", "table issues; drop table comments; drop table labels; drop table dependencies"]: print(f'--db --sql "drop {lack}" -- doctor --repair-indexes')
