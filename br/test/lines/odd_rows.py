"""odd_rows.py: lines for pairs.py: `doctor --repair` beside rows that belong to nothing, rows of `metadata` that say what isn't so, and each state of issues.jsonl; each alone, and two at a time"""
import itertools, shlex
ROWS = ("insert into labels(issue_id, label) values ('zz-gone','red')", "insert into comments(issue_id, author, text, created_at) values ('zz-gone','ann','x','2026-01-01T00:00:00Z')",
        "insert into dependencies(issue_id, depends_on_id, type, created_at, created_by) values ('zz-gone','zz-gone2','blocks','2026-01-01T00:00:00Z','ann')", "insert into dirty_issues(issue_id, marked_at) values ('zz-gone','2026-01-01T00:00:00Z')",
        "insert or replace into metadata(key, value) values ('blocked_cache_state','stale')", "delete from blocked_issues_cache", "insert into blocked_issues_cache(issue_id, blocked_by, blocked_at) values ('zz-gone','[]','2026-01-01T00:00:00Z')",
        "update metadata set value='abc' where key='jsonl_content_hash'", "delete from metadata where key='last_export_time'", "insert into metadata(key, value) values ('needs_flush','true')",
        "insert into metadata(key, value) values ('last_import_time','x')", "insert into config(key, value) values ('issue_prefix','zz')")
FILES = ("", "--later-add '{\"id\":\"zz-new1\",\"title\":\"Outside\",\"status\":\"open\",\"priority\":2,\"issue_type\":\"task\",\"created_at\":\"2026-01-01T00:00:00Z\",\"updated_at\":\"2026-01-01T00:00:00Z\"}'", "--after --put .beads/issues.jsonl=", "--gone .beads/issues.jsonl")
def line(rows, file, command="doctor --repair"): print(" ".join(x for x in ("--db", "--sql " + shlex.quote("; ".join(rows)) if rows else "", file, "--", command) if x))
for file in FILES:
    line((), file)
    for row in ROWS: line((row,), file)
for two in itertools.combinations(ROWS, 2): line(two, "")
