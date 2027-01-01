"""repair_metadata.py: lines for pairs.py: doctor and its repairs where the table metadata lacks a row that br always has, or says that something is stale"""
KEYS = ["blocked_cache_state", "needs_flush", "jsonl_content_hash", "jsonl_mtime", "jsonl_size", "last_export_time", "last_import_time"]
STALE = "INSERT OR REPLACE INTO metadata(key, value) VALUES ('blocked_cache_state', 'stale')"
for key in KEYS:
    gone = f"DELETE FROM metadata WHERE key = '{key}'"
    for form in ("doctor", "doctor --repair", "doctor --repair --dry-run", "doctor --repair-indexes"): print(f'--db --sql "{gone}" -- {form}')
    for more in (STALE, "DROP TABLE gate_results", "DROP INDEX idx_issues_status", "INSERT INTO labels(issue_id, label) VALUES ('zz-gone', 'red')"): print(f'--db --sql "{gone}; {more}" -- doctor --repair')
    print(f"""--db --sql "UPDATE metadata SET value = 'abc' WHERE key = '{key}'" -- doctor --repair""")
    print(f'--db --sql "{gone}" --link bin/git=/usr/bin/git --env PATH=HERE/bin --after --hurt idx_issues_status -- doctor --repair')
