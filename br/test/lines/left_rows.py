"""left_rows.py: another program has deleted issues with SQL, or written rows for an issue that isn't there: rows of labels, links, comments and events without
their issue. Lines for pairs.py"""
Q = "'\"'\"'"
STATES = {
    "a label": "insert into labels (issue_id, label) values ('zz-9', 'lost')",
    "a label that others have, too": "insert into labels (issue_id, label) values ('zz-9', 'core'), ('aa-1', 'core'), ('zz-9', 'ui')",
    "zz-1 deleted": "delete from issues where id='zz-1'",
    "zz-2 deleted": "delete from issues where id='zz-2'",
    "zz-3 deleted": "delete from issues where id='zz-3'",
    "a comment": "insert into comments (issue_id, author, text, created_at) values ('zz-9', 'ann', 'Lost words', '2025-03-01T10:00:00Z')",
    "an event": "insert into events (issue_id, event_type, actor, created_at) values ('zz-9', 'created', 'ann', '2025-03-01T10:00:00Z')",
    "a link": "insert into dependencies (issue_id, depends_on_id, type, created_at, created_by) values ('zz-9', 'zz-1', 'blocks', '2025-03-01T10:00:00Z', 'ann')",
    "a link to it": "insert into dependencies (issue_id, depends_on_id, type, created_at, created_by) values ('zz-1', 'zz-9', 'blocks', '2025-03-01T10:00:00Z', 'ann')",
    "one of each": "insert into labels (issue_id, label) values ('zz-9', 'lost'); insert into comments (issue_id, author, text, created_at) values ('zz-9', 'ann', 'Lost words', "
                   "'2025-03-01T10:00:00Z'); insert into dependencies (issue_id, depends_on_id, type, created_at, created_by) values ('zz-9', 'zz-1', 'blocks', '2025-03-01T10:00:00Z', 'ann')",
}
COMMANDS = """list|list --json|list --label core --json|list --label lost|list --label-any lost --label-any ui --json|ready|ready --json|ready --label core|blocked|blocked --json|count|count --json|count --by-label --json
show zz-1|show zz-2 --json|show zz-3|show zz-9|search thing|search words --json|search lost|stats|stats --json|stats --by-label --json|label list-all|label list-all --json|label list zz-1|label list zz-9|label rename lost found
label rename core heart|label rename core heart --json|label add zz-2 lost|label remove zz-1 core|dep tree zz-2|dep tree zz-1 --direction up --json|dep list zz-1 --json|dep list zz-9|dep cycles|dep add zz-3 zz-1|dep remove zz-2 zz-1
comments list zz-2 --json|comments add zz-3 hi|comments add zz-9 hi|update zz-1 --title Other|update zz-2 --add-label lost --json|update zz-3 -p 0|update zz-1 --title Other --no-auto-flush|close zz-1|close zz-2 --json
close zz-1 --suggest-next --json|reopen zz-3|create New_one --parent zz-2|create New_one --parent zz-1 -l lost --json|create Back --id zz-9|q Quick --parent zz-2|delete zz-1 --force|delete zz-2 --force --json|delete zz-3 --force --hard
defer zz-2 --until 2027-01-01|undefer zz-2|sync --flush-only|sync --flush-only --force|sync --flush-only --force --json|sync --import-only|sync --import-only --force --json|sync --status --json|sync --merge|sync --reconcile --dry-run --json
doctor|doctor --json|lint --json|stale --days 1|orphans|graph --all --json|graph zz-1|epic status --json|epic close-eligible|changelog --json|scheduler --json|coordination status --json|query list|audit log zz-1 --json|gate list --json
capacity --json|history list|info --json|where|config set actor=x|config set issue_prefix=qq|update zz-1 --title Other + sync --flush-only --force|sync --flush-only --force + sync --import-only --force""".replace("\n", "|").split("|")
print("\n".join(f"--db --sql '{sql.replace(chr(39), Q)}' -- {c}" for sql in STATES.values() for c in COMMANDS))

# Somebody's own SQL has changed what blocks what, and the table of who is blocked doesn't know it. br's next write puts right only what it touches, or
# everything: `ready` and `blocked` tell which.
FAMILY = "--add '{\"id\":\"zz-4\",\"title\":\"Old epic\",\"status\":\"open\",\"priority\":1,\"issue_type\":\"epic\",\"created_at\":\"2025-03-01T10:00:00Z\",\"updated_at\":\"2025-03-01T10:00:00Z\"}' " \
         "--add '{\"id\":\"zz-5\",\"title\":\"Its child\",\"status\":\"open\",\"priority\":1,\"issue_type\":\"task\",\"created_at\":\"2025-03-01T10:00:00Z\",\"updated_at\":\"2025-03-01T10:00:00Z\"," \
         "\"dependencies\":[{\"issue_id\":\"zz-5\",\"depends_on_id\":\"zz-4\",\"type\":\"parent-child\",\"created_at\":\"2025-03-01T10:00:00Z\",\"created_by\":\"ann\"}]}' " \
         "--add '{\"id\":\"zz-6\",\"title\":\"Alone\",\"status\":\"open\",\"priority\":1,\"issue_type\":\"task\",\"created_at\":\"2025-03-01T10:00:00Z\",\"updated_at\":\"2025-03-01T10:00:00Z\"}' "
LINK = "insert into dependencies (issue_id, depends_on_id, type, created_at, created_by) values ('{}', '{}', '{}', '2025-03-01T10:00:00Z', 'ann')"
CHANGED = {
    "closed by hand": "update issues set status='closed', closed_at='2025-03-03T10:00:00Z' where id='zz-1'",
    "opened by hand": "update issues set status='open', closed_at=null where id='zz-3'",
    "a new blocker": LINK.format("zz-6", "zz-1", "blocks"),
    "one that is gone": LINK.format("zz-6", "zz-9", "blocks"),
    "the epic waits": LINK.format("zz-4", "zz-6", "blocks"),
    "a second child": LINK.format("zz-6", "zz-4", "parent-child"),
    "all links gone": "delete from dependencies",
    "the epic gone": "delete from issues where id='zz-4'",
    "its child closed": "update issues set status='closed', closed_at='2025-03-03T10:00:00Z' where id='zz-5'",
    "no longer an epic": "update issues set issue_type='task' where id='zz-4'",
    "a template": "update issues set is_template=1 where id='zz-1'",
    "marked stale": LINK.format("zz-6", "zz-1", "blocks") + "; update metadata set value='stale' where key='blocked_cache_state'",
    "a wrong row": "insert into blocked_issues_cache (issue_id, blocked_by, blocked_at) values ('zz-6', '[\"zz-7:open\"]', '2025-03-01 10:00:00')",
    "an external one in capitals": LINK.format("zz-6", "External:other:thing", "blocks"),
}
WRITES = """create New_one|create New_one --parent zz-2|create New_one --parent zz-4 --json|create New_one --deps blocks:zz-6|create New_one --deps related:zz-1|q Quick --parent zz-6|update zz-1 --title Other|update zz-1 --status open
update zz-6 --status in_progress|update zz-4 --type task|update zz-6 --type epic|update zz-4 zz-1 --type bug|update zz-5 --parent zz-6|update zz-5 --parent ''|update zz-6 --claim|close zz-1|close zz-1 --suggest-next --json|close zz-6|close zz-5 --force
close zz-6 zz-1 --force|close zz-4 --force|reopen zz-3|defer zz-6 --until 2027-01-01|undefer zz-6|delete zz-6 --force|delete zz-1 --force|delete zz-3 --force --hard|dep add zz-3 zz-6|dep add zz-5 zz-1|dep remove zz-2 zz-1|dep remove zz-5 zz-4
label add zz-6 x|comments add zz-6 hi|epic close-eligible|update zz-6 --status closed|sync --flush-only --force|update zz-6 -p 0 --no-auto-flush|close zz-6 --no-auto-flush""".replace("\n", "|").split("|")
for sql in CHANGED.values():
    for c in WRITES: print(f"--db {FAMILY}--sql '{sql.replace(chr(39), Q)}' -- {c} + ready + blocked --json")
