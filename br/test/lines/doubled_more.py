"""doubled_more.py: lines for pairs.py, beside doubled_key.py's: a key of `metadata` or `config` that is there twice or three times, beside repairs and ordinary commands"""
import shlex
KEYS = ("blocked_cache_state", "needs_flush", "sync_merge_pending_v1", "sync_merge_pending_v2", "last_export_time", "last_import_time", "jsonl_content_hash", "jsonl_mtime", "jsonl_size", "runtime_schema_witness_v1", "jsonl_fast_witness", "project", "other")
def twice(table, key, values): return "; ".join(f"insert into {table}(key, value) values ('{key}','{v}')" for v in values)
def line(sql, command, more=""): print(" ".join(x for x in ("--db", "--sql " + shlex.quote(sql), more, "--", command) if x))
for key in KEYS:
    for command in ("doctor --repair", "doctor --repair --dry-run", "doctor --json", "list --json", "update zz-1 --title other", "sync --flush-only"): line(twice("metadata", key, ("x", "y")), command)
for key in ("blocked_cache_state", "last_export_time", "other"):
    for values in (("stale", "fresh"), ("", ""), ("true", "false"), ("stale", "stale", "stale")):
        for command in ("doctor --repair --json", "doctor --repair-indexes", "ready --json", "create third", "sync --import-only"): line(twice("metadata", key, values), command)
for key in ("issue_prefix", "other"):
    for command in ("doctor --repair", "doctor --json", "config list", "config set other=3", "create third", "doctor --repair-indexes"): line(twice("config", key, ("zz", "zy")), command)
for two in (("blocked_cache_state", "needs_flush"), ("blocked_cache_state", "jsonl_content_hash"), ("last_export_time", "last_import_time")):
    for command in ("doctor --repair", "doctor --json", "close zz-1"): line(twice("metadata", two[0], ("stale",)) + "; " + twice("metadata", two[1], ("true", "x")), command)
