"""row_dates.py: rows of `issues` whose dates another program wrote: SQLite's own form, other zones, other digits, numbers. br reads them all, and its SQL sorts them
by the text as it stands there, where br sorts itself it goes by the time. Lines for pairs.py: every fifth, so that each form meets other commands. With `all` all of them"""
import sys
def line(n, c, sql, command):
    if "all" in sys.argv or (n + c) % 5 == 0: print(f"--db --sql {quoted(sql)} -- {command}")
def quoted(t): return "'" + t.replace("'", "'\"'\"'") + "'"
def value(d): return str(d) if isinstance(d, int) else f"'{d}'"
FORMS = [("2025-03-05 23:00:00", "2025-03-05T10:00:00+00:00"), ("2025-03-05 10:00:00", "2025-03-05T10:00:00+00:00"), ("2025-03-05T10:00:00Z", "2025-03-05T10:00:00+00:00"),
    ("2025-03-05T10:00:00Z", "2025-03-05T10:00:00.5+00:00"), ("2025-03-05T10:00:00-05:00", "2025-03-05T12:00:00+00:00"), ("2025-03-05T10:00:00+05:30", "2025-03-05T09:00:00+00:00"),
    ("2025-03-05T10:00:00.5Z", "2025-03-05T10:00:00.250000+00:00"), ("2025-03-05T10:00:00.000Z", "2025-03-05T10:00:01Z"), ("2025-03-05 12:00:00+00:00", "2025-03-05T10:00:00.123456789+00:00"),
    ("2025-03-05 22:00:00.25-08:00", "2025-03-06 03:00:00"), ("2025-03-05t10:00:00z", "2025-03-05T09:00:00+00:00"), (1741168800, "2025-03-05T09:00:00+00:00"), (1741168800123, 1741168800),
    (1741168800123456, 1741168801000), (1741168800123456789, "2025-03-05 09:00:00"), ("2025-03-05T10:00:00.1234567+00:00", "2025-03-05T10:00:00.12+00:00"), ("2025-03-05T23:59:59-00:30", "2025-03-06T00:10:00Z")]
COMMANDS = """list --json|list|list --sort created --json|list --sort updated --json|list --sort created_at -r|ready --json|ready --sort oldest --json|ready|search e --json|stale --days 0 --json|stale|blocked --json
show zz-1 --json|show zz-2|show zz-3 --json|count --by status --json|stats --json|graph --all --json|scheduler --json|changelog --json|epic status --json|orphans --json|lint --json|close zz-1 --json|update zz-2 --title x --json
comments add zz-2 x --json|create T --json|sync --flush-only --json|coordination status --json|dep list zz-3 --json|dep tree zz-3|sync --status --json|audit log zz-1|doctor --quick --json|delete zz-2 --force --json|label add zz-1 l --json""".replace("\n", "|").split("|")
for n, (a, b) in enumerate(FORMS):
    sql = "update issues set priority=2, issue_type='task';" + "".join(f"update issues set created_at={value(d)}, updated_at={value(d)} where id='zz-{i}';" for i, d in ((1, a), (2, b)))
    sql += "insert into dependencies (issue_id, depends_on_id, type, created_at, created_by) select 'zz-3', id, 'related', '2025-03-01T10:00:00+00:00', 'ann' from issues where id<'zz-3'"
    for k, c in enumerate(COMMANDS): line(n, k, sql, c)
for n, (a, b) in enumerate(FORMS):
    sql = f"update issues set due_at={value(a)}, defer_until={value(b)} where id='zz-1'; update issues set closed_at={value(b)}, due_at={value(b)} where id='zz-3'"
    for k, c in enumerate(COMMANDS[n % 4::4] + ["list --overdue --json", "list --deferred --json", "show zz-1 --json", "ready --json"]): line(n, k, sql, c)

# Several issues of one kind, so that the order shows: br sorts some lists in SQL, by the text, and some itself, by the time
OPEN = """list|list --json|list --limit 0|list --limit 0 --json|list --limit 100 --json|list --limit 95 --json|list --long|list --long --limit 0|list --pretty --limit 0|list --limit 0 --offset 1|list --offset 1 --json
list --format csv|list --format csv --limit 0|list --all --limit 0|list --all --limit 0 --json|list --status open --limit 0|list --status open --json|list --label core --limit 0|list --priority-min 1 --json|list --priority-min 1 --sort updated
list --fields id,title --limit 0 --json|list --fields id,owner --limit 0 --json|list -r --limit 0|list --sort priority --limit 0 --json|list --format toon --limit 0
ready|ready --json|ready --limit 0 --json|ready --sort priority|ready --sort oldest|ready --exclude-label ui --json|ready --exclude-label none --json|ready --limit 2|ready --limit 2 --json
search i|search i --json|search i --priority-min 1|search i --priority-min 1 --sort updated --json|search i --sort created|search i -r --json|stale --days 0|graph --all|lint|orphans|scheduler --json|blocked|coordination status|count --by type""".replace("\n", "|").split("|")
EPICS = "epic status|epic status --json|epic close-eligible --dry-run|list --type epic|list --type epic --limit 0 --json|ready".split("|")
DONE = "changelog|changelog --json|list --all|list --status closed --limit 0 --json|stats --json|search i --all".split("|")
def several(a, b, more):
    dates = {"zz-1": a, "zz-2": b, "zz-3": "2025-03-05T10:00:00.300+00:00", "zz-5": "2025-03-05T11:00:00+00:00", "zz-6": "2025-03-04T23:30:00-03:00"}
    sql = "delete from dependencies; create temp table t as select * from issues where id='zz-1'; " + "".join(f"update t set id='{i}', title='Thing {i}'; insert into issues select * from t; " for i in ("zz-5", "zz-6"))
    return sql + more + "".join(f"update issues set created_at={value(d)}, updated_at={value(d)} where id='{i}'; " for i, d in dates.items())
for n, (a, b) in enumerate(FORMS):
    for commands, more in ((OPEN, "update issues set priority=2, issue_type='task', status='open', closed_at=null; "), (EPICS, "update issues set priority=2, issue_type='epic', status='open', closed_at=null; "),
                           (DONE, "update issues set priority=2, issue_type='task', status='closed', closed_at='2025-03-07T10:00:00+00:00'; ")):
        for k, c in enumerate(commands): line(n, k, several(a, b, more).strip(), c)
