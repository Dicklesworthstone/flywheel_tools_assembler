"""kept_columns.py: lines for pairs.py: one column of an issue that only the database has in this form is NULL or odd, and the database is made anew: what becomes of it"""
import shlex
SETS = ["content_hash=NULL", "content_hash='abc'", "content_hash=''", "assignee=NULL", "assignee=''", "owner=NULL", "estimated_minutes=NULL", "estimated_minutes=5", "created_by=NULL", "close_reason=NULL", "closed_by_session=NULL", "external_ref=''",
        "source_system=NULL", "deleted_by=NULL", "delete_reason=NULL", "original_type=NULL", "compaction_level=NULL", "compaction_level=3", "compacted_at='2026-01-02T03:04:05Z'", "compacted_at_commit='c'", "original_size=NULL", "original_size=7",
        "sender=NULL", "sender='s'", "pinned=1", "is_template=1", "source_repo_path='/x'", "source_repo_path=''", "agent_context='{\"a\":1}'", "agent_context=''", "prerequisites='p'", "description='d'", "due_at='2026-01-02T03:04:05Z'", "ephemeral=1", "priority=4",
        "content_hash=NULL, original_size=NULL, compaction_level=NULL, source_system=NULL"]
WHO = {"unsaved": "insert or replace into dirty_issues(issue_id, marked_at) values ('zz-1','2026-01-02T03:04:05Z')", "deleted": "update issues set status='tombstone', deleted_at='2026-01-02T03:04:05Z' where id='zz-1'"}
for who, mark in WHO.items():
    for one in SETS:
        sql = f"update issues set {one} where id='zz-1'; {mark}"
        for more, command in (("", "sync --import-only --rebuild"), ("", "sync --flush-only"), ("; drop table gate_results", "doctor --repair")):
            print(f"--db --sql {shlex.quote(sql + more)} -- {command}")
