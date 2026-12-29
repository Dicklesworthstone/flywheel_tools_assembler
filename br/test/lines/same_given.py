"""same_given.py: an update that names a status or a parent, also the one that is there already, and somebody's own SQL has gone by before. Lines for pairs.py"""
Q = "'\"'\"'"
ISSUE = '{{"id":"{}","title":"{}","status":"open","priority":1,"issue_type":"{}","created_at":"2025-03-01T10:00:00Z","updated_at":"2025-03-01T10:00:00Z"{}}}'
CHILD = ',"dependencies":[{"issue_id":"zz-5","depends_on_id":"zz-4","type":"parent-child","created_at":"2025-03-01T10:00:00Z","created_by":"ann"}]'
FAMILY = "".join(f"--add '{ISSUE.format(*a)}' " for a in (("zz-4", "Old epic", "epic", ""), ("zz-5", "Its child", "task", CHILD), ("zz-6", "Alone", "task", "")))
LINK = "insert into dependencies (issue_id, depends_on_id, type, created_at, created_by) values ('{}', '{}', '{}', '2025-03-01T10:00:00Z', 'ann')"
SQL = {
    "nothing": "select 1",
    "a new blocker": LINK.format("zz-6", "zz-1", "blocks"),
    "all links gone": "delete from dependencies",
    "marked stale": LINK.format("zz-6", "zz-1", "blocks") + "; update metadata set value='stale' where key='blocked_cache_state'",
    "a wrong row": "insert into blocked_issues_cache (issue_id, blocked_by, blocked_at) values ('zz-6', '[\"zz-7:open\"]', '2025-03-01 10:00:00')",
    "an empty table": "delete from blocked_issues_cache",
}
UPDATES = """update zz-6 --status open|update zz-6 --status open --json|update zz-6 --status open --title Other|update zz-6 --status open --add-label x|update zz-1 zz-6 --status open
update zz-1 zz-2 --status open|update zz-5 --parent zz-4|update zz-5 --parent zz-4 --json|update zz-5 --parent zz-4 --title Other|update zz-5 --parent zz-4 --add-label x|update zz-6 --parent ''
update zz-6 --parent '' --title Other|update zz-5 zz-6 --parent zz-4|update zz-5 zz-6 --parent ''|update zz-6 --status open --no-auto-flush|update zz-5 --parent zz-4 --no-auto-flush|update zz-6 --title Alone
update zz-6 -p 1|update zz-6 --add-label x|update zz-6 --remove-label x|update zz-6 --status open --parent ''|update zz-2 --status in_progress|update zz-2 --claim|update zz-3 --status closed
update zz-6 --status open --no-db|update zz-6 --status open -q|update zz-5 --parent zz-9|update zz-6 --status open --parent zz-9|update zz-4 --parent zz-5|update zz-6 --status open --add-label 'a b'""".replace("\n", "|").split("|")
for sql in SQL.values():
    for c in UPDATES:
        print(f"--db {FAMILY}--sql '{sql.replace(chr(39), Q)}' -- {c} + ready + blocked --json")
