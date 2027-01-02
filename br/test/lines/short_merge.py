"""short_merge.py: lines for pairs.py: a schema that lacks something (br makes it when it opens the database), beside what makes br refuse or stop before that: a waiting merge, and words that it doesn't take"""
import shlex
SHORT = ("drop table gate_results", "drop table events", "drop index idx_events_type", "drop index idx_issues_status; drop table child_counters")
WAITS = ("insert into metadata(key, value) values ('sync_merge_pending_v1','{}')", "insert into metadata(key, value) values ('sync_merge_pending_v2','{}')")
COMMANDS = ("config delete other", "config set no-db=true", "config list", "update zz-1 --title other", "create third", "close zz-1", "reopen zz-1", "delete zz-1 --force", "comments add zz-1 hello", "label add zz-1 red", "label remove zz-1 core",
            "dep add zz-1 zz-3", "dep remove zz-2 zz-1", "defer zz-1", "undefer zz-1", "list", "ready --json", "show zz-1", "blocked", "stats", "count", "search First", "sync --flush-only", "sync --import-only", "sync --status", "info", "where", "epic status",
            "gate list", "capacity exemptions", "history list", "q quick", "stale", "orphans", "changelog", "lint", "graph", "doctor", "audit record --kind note --response hi", "update zz-9 --title other", "update zz-1 --status nonsense", "close", "create", "query list")
for short in SHORT[:1]:
    for waits in WAITS[1:]:
        for command in COMMANDS: print("--db --sql", shlex.quote(short + "; " + waits), "--", command)
for short in SHORT[1:]:
    for waits in WAITS:
        for command in COMMANDS[:6] + ("sync --flush-only", "sync --import-only", "q quick", "list"): print("--db --sql", shlex.quote(short + "; " + waits), "--", command)
for short in SHORT[:2]:
    for command in COMMANDS: print("--db --sql", shlex.quote(short), "--", command)
ODD = ("insert into metadata(key, value) values ('sync_merge_pending_v1','{}'), ('sync_merge_pending_v2','{}')", "insert into metadata(key, value) values ('sync_merge_pending_v1','')", "insert into metadata(key, value) values ('sync_merge_pending_v2',' ')",
       "insert into metadata(key, value) values ('sync_merge_pending_v1','{}'), ('sync_merge_pending_v1','{}')", "insert into metadata(key, value) values ('sync_merge_pending_v2','{}'), ('sync_merge_pending_v2','{}'), ('sync_merge_pending_v2','')")
for short in ("", SHORT[0] + "; "):
    for waits in WAITS + ODD:
        for command in ("config list", "config list --json", "config get actor", "config get actor --json", "list", "ready --json", "sync --status --json", "sync --merge", "sync --merge --json", "update zz-1 --title other --json", "where", "info --json", "sync --reconcile --dry-run"):
            print("--db --sql", shlex.quote(short + waits), "--", command)
