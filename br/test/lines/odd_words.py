"""odd_words.py: lines for test/pairs.py: a status and an issue type that stand in the database in another form than br writes them: capital letters, `inprogress`, words of the user, empty ones"""
import sys
T = "2026-01-02T03:04:05Z"
ST = ["in-progress", "In_Progress", "inprogress", "OPEN", "WIP", "\u00c9T\u00c9", "", "Blocked", "Deferred", "closed ", "Pinned", "DRAFT"]
TY = ["Bug", "EPIC", "in-type", "\u00dcnit", "", "Question", "My Kind"]
S = [f"""--sql "UPDATE issues SET status='{x}' WHERE id='zz-1'\"""" for x in ST] + [f"""--sql "UPDATE issues SET issue_type='{x}' WHERE id='zz-1'\"""" for x in TY]
S += [f"""--sql "UPDATE issues SET status='{x}', issue_type='{y}' WHERE id='zz-1'; INSERT OR REPLACE INTO dirty_issues(issue_id, marked_at) VALUES('zz-1', '{T}')\"""" for x, y in (("in-progress", "Bug"), ("InProgress", "\u00dcnit"), ("Open", "EPIC"))]
S += [f"""--later 'OLD=>NEW'""" for _ in ()]
C = ["create hello", "create hello --json", "update zz-1 --title x", "update zz-1 --title x --json", "update zz-2 --title x", "update zz-1 --status in-progress", "update zz-2 --status in-progress --json", "update zz-1 --type Bug", "update zz-1 --claim --json", "close zz-1 --json",
     "close zz-2", "reopen zz-1", "delete zz-1", "defer zz-1", "dep add zz-1 zz-2 --json", "label add zz-1 k", "comments add zz-1 hi", "sync --flush-only --json", "sync --flush-only --force", "sync --status --json", "sync --import-only --force --json", "sync --import-only --rebuild",
     "list", "list --json", "list --all --json", "list --status in-progress --json", "list --type bug --json", "show zz-1", "show zz-1 --json", "ready --json", "ready", "blocked", "stats", "stats --by-type --json", "count --by status --json", "count --by type", "search Issue --json",
     "stale --days 0", "lint --json", "epic status --json", "graph --all --json", "changelog --json", "scheduler --json", "query list", "orphans --json", "--no-db list --json", "--no-db update zz-1 --title x", "-q update zz-1 --priority 0", "update zz-1 zz-2 --priority 3 --json", "--no-auto-flush update zz-1 --title y", "coordination status --json", "history list --json"]
for s in S:
    for c in C: print(f"--db {s} -- {c}")
