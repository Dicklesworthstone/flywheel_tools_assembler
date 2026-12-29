"""missing_issues.py: dep tree, dep list, graph and show around issues that aren't there: links in both directions, shared ones, chains of them. Lines for pairs.py"""
def iss(i, deps=(), typ="task"):
    d = ",".join('{"issue_id":"%s","depends_on_id":"%s","type":"%s","created_at":"2025-03-01T10:00:00Z","created_by":"ann"}' % (i, t, k) for t, k in deps)
    return "--add '" + '{"id":"%s","title":"T %s","status":"open","priority":1,"issue_type":"%s","created_at":"2025-03-01T10:00:00Z","updated_at":"2025-03-01T10:00:00Z"%s}' % (i, i, typ, ',"dependencies":[%s]' % d if d else "") + "'"
def link(a, b, k="blocks"):
    return "insert into dependencies (issue_id, depends_on_id, type, created_at, created_by) values ('\"'\"'%s'\"'\"', '\"'\"'%s'\"'\"', '\"'\"'%s'\"'\"', '\"'\"'2025-03-01T10:00:00Z'\"'\"', '\"'\"'ann'\"'\"')" % (a, b, k)
FAM = " ".join([iss("zz-4", [("zz-1", "blocks")]), iss("zz-5", [("zz-4", "blocks"), ("zz-1", "related")]), iss("zz-6", [("zz-5", "parent-child")], "epic")])
gone = lambda i: "delete from issues where id='\"'\"'%s'\"'\"'" % i
STATES = [gone("zz-4"), gone("zz-5"), gone("zz-4") + "; " + gone("zz-5"), gone("zz-1"),
          link("zz-4", "zz-8") + "; " + link("zz-5", "zz-8"), link("zz-8", "zz-4") + "; " + link("zz-8", "zz-5"),
          link("zz-4", "zz-8") + "; " + link("zz-8", "zz-9") + "; " + link("zz-9", "zz-5"),
          link("zz-8", "zz-4") + "; " + link("zz-8", "external:other:thing") + "; " + link("zz-6", "zz-8", "parent-child"),
          link("zz-8", "zz-9") + "; " + link("zz-9", "zz-8") + "; " + link("zz-8", "zz-6", "Odd")]
CMDS = [f"dep tree {i} --direction {d}{o}" for i in ("zz-1", "zz-4", "zz-5", "zz-6") for d in ("up", "down", "both") for o in ("", " --json", " --max-depth 2 --json")]
CMDS += [f"dep tree {i} --direction both --format mermaid" for i in ("zz-1", "zz-6")]
CMDS += [f"{c} {i}{o}" for c in ("graph", "show", "dep list") for i in ("zz-1", "zz-4", "zz-5", "zz-6") for o in ("", " --json")]
CMDS += ["graph --all", "graph --all --json", "dep cycles", "dep cycles --json", "list --json", "stats --json", "blocked", "ready", "dep list zz-5 --direction both", "epic status", "scheduler --json", "coordination status --json"]
for s in STATES:
    for c in CMDS:
        print(f"--db {FAM} --sql '{s}' -- {c}")
