"""short_schema.py: lines for pairs.py: what `doctor --repair` mends where it stands (rows that belong to nothing, the table of blocked issues), beside a schema that lacks a table or an index; what a later command and
`doctor undo` find then; and odd statuses and kinds of links in the table of blocked issues. Without --json: how many bytes of its log br copies before it looks (copied_bytes) differs from run to run of its own engine.
A table whose absence is an error has everything made anew, and then br keeps more files than this port (README)"""
import shlex
LINK = "insert into dependencies(issue_id, depends_on_id, type, created_at, created_by) values ('zz-1','zz-gone','related','2026-01-02T03:04:05Z','ann')"
LABEL = "insert into labels(issue_id,label) values ('zz-gone','x')"
NOTE = "insert into comments(issue_id,author,text,created_at) values ('zz-gone','ann','x','2026-01-02T03:04:05Z')"
MARK = "insert into dirty_issues(issue_id, marked_at) values ('zz-gone','2026-01-02T03:04:05Z')"
GONE = "update issues set status='tombstone', deleted_at='2026-01-02T03:04:05Z' where id='zz-1'"
FORM = "update issues set is_template=1 where id='zz-1'"
STALE = "update metadata set value='stale' where key='blocked_cache_state'"
LACKS = ("table gate_results", "table gate_result_history", "table close_metadata", "table capacity_exemptions", "table capacity_occupancy", "index idx_events_type", "index idx_labels_label", "index idx_dependencies_type",
         "index idx_dependencies_depends_on", "index idx_comments_issue", "index idx_dirty_issues_marked_at", "index idx_issues_status", "index idx_blocked_cache_blocked_at")
def line(sql, command, *settings): print(" ".join(["--db", "--sql", shlex.quote("; ".join(x for x in sql if x)), *settings, "--", command]))
for fault in (LINK, LABEL, NOTE, MARK, GONE, FORM, STALE, "; ".join((LINK, LABEL, NOTE, MARK)), "; ".join((LINK, LABEL, NOTE, MARK, GONE))):
    for lack in ("", *(f"drop {x}" for x in LACKS), "drop table gate_results; drop table close_metadata"):
        line((fault, lack), "doctor --repair")
for fault in (LINK, LABEL, NOTE, MARK, GONE):
    for lack in ("", "drop table gate_results", "drop index idx_events_type", "drop index idx_labels_label"):
        for command in ("doctor undo latest", "doctor undo latest --dry-run", "doctor undo latest --json", "update zz-2 --title New"): line((fault, lack), command, "--br", "'doctor --repair'")
for status in ("", "weird", "OPEN", "In_Progress", "in-progress", "done", "deferred", 'a"b', "\u00c4"):
    for lack in ("", "drop table gate_results"):
        for command in ("doctor --repair", "doctor"): line((f"update issues set status='{status}' where id='zz-1'", lack), command)
for kind in ("BLOCKS", "waits-for", "conditional-blocks", "", "parent-child"): line((f"update dependencies set type='{kind}'",), "doctor --repair")
for cache in ("delete from blocked_issues_cache", "update blocked_issues_cache set blocked_by='x'", "update blocked_issues_cache set blocked_by='[]'", "update blocked_issues_cache set blocked_by='[\"zz-1:\"]'; update issues set status='' where id='zz-1'",
              "insert into blocked_issues_cache(issue_id, blocked_by, blocked_at) values ('zz-9','[\"zz-1:open\"]','x')", "update dependencies set depends_on_id='external:a:b'", "delete from dependencies"):
    for command in ("doctor --repair", "doctor"): line((cache,), command)
for odd in ("update issues set compaction_level=NULL where id='zz-1'", "update issues set created_at=1767322800 where id='zz-1'", "update issues set owner=NULL, created_by=NULL, sender=NULL where id='zz-1'", "update dependencies set metadata=NULL", "update events set comment=NULL"):
    for command in ("list --json", "update zz-2 --title New", "doctor --repair"): line((odd, "drop table gate_results"), command)
