"""waiting_merge.py [no-db]: lines for pairs.py: a merge that waits in the database, in several states, or can't be looked for, and every command that writes, and some that only look"""
import shlex, sys
STATES = ["insert into metadata values ('sync_merge_pending_v2','{}')", "insert into metadata values ('sync_merge_pending_v2','')", "insert into metadata values ('sync_merge_pending_v2','x')", "insert into metadata values ('sync_merge_pending_v1','{}')",
          "insert into metadata values ('sync_merge_pending_v1','')", "insert into metadata values ('sync_merge_pending_v1',null)", "insert into metadata values ('sync_merge_pending_v2','{}'),('sync_merge_pending_v1','{}')"]
HURT = ["metadata", "idx_metadata_key", "metadata:zero", "idx_metadata_key:zero"]
COMMANDS = ["sync --merge", "sync --merge --force-db", "sync --merge --force-jsonl", "sync --merge --dry-run", "sync --reconcile", "sync --reconcile --dry-run", "sync --reconcile --json", "sync --flush-only", "sync --flush-only --force", "sync --flush-only --json", "sync --import-only", "sync --import-only --force",
            "sync --import-only --rebuild", "sync --status", "sync --witness", "sync", "comments add zz-1 hi", "create New --silent", "create New --dry-run", "q Fast", "update zz-1 --title New", "close zz-1", "reopen zz-1", "delete zz-1", "delete zz-1 --force", "delete zz-1 --dry-run", "defer zz-1", "undefer zz-1",
            "label add zz-1 l", "label remove zz-1 ui", "label rename ui x", "dep add zz-3 zz-1", "dep remove zz-2 zz-1", "epic close-eligible", "epic close-eligible --dry-run", "orphans --fix", "init", "init --force", "config set color true", "config delete color", "config set issue_prefix ab", "query save n --status open",
            "query delete n", "history prune", "history restore x", "history list", "audit record --kind llm_call", "audit label x good", "audit coordination", "agents --add --force", "agents --check", "gate report zz-1 --gate g --status pass", "gate list zz-1", "capacity exempt zz-1 --reason r", "capacity exemptions",
            "doctor --repair", "doctor --repair --dry-run", "doctor --repair-indexes", "doctor migrate-schema plan", "list", "show zz-1", "ready", "search o", "stats", "info", "where", "blocked", "count"]
front = "--no-db " if "no-db" in sys.argv[1:] else ""
for how in [f"--sql {shlex.quote(s)}" for s in STATES] + [f"--hurt {h}" for h in HURT]:
    for c in COMMANDS: print(f"--db {how} -- {front}{c}")
