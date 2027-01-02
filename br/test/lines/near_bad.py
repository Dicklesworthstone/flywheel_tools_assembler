"""near_bad.py: lines for test/pairs.py: `doctor` with two of its ways at once, an empty or blank --actor, and what --if-unchanged says of a text that is no date"""
import itertools, shlex
D = ["--robot-triage", "--repair-indexes", "--quick", "--repair", "--dry-run", "--git-runtime-files", "--allow-repeated-repair", "--no-db", "--quiet", "--json", "--format toon"]
for n in (1, 2, 3):
    for t in itertools.combinations(D, n):
        if {"--json", "--format toon"} <= set(t): continue
        print("--db -- doctor " + " ".join(t))
for a in ("''", "' '", "'\t'", "' x '", "ann", "ü"):
    for c in ("config list", "config list --json", "config get actor", "info", "q Thing", "create Thing --json", "update zz-1 --claim --json", "comments add zz-1 text", "close zz-1 --json", "config list --no-db", "delete zz-3", "config set a.b c", "audit record --kind x --json", "where --json"):
        for e in ("", " --env BD_ACTOR=", " --env BD_ACTOR=bo", " --env BEADS_ACTOR=cy"): print(f"--db{e} -- {c} --actor {a}")
S = ["x", "xx", "xxxx", "xxxxx", "nonsense", "x" * 10, "x" * 19, "x" * 20, "x" * 24, "x" * 25, "x" * 26, "x" * 30, "x" * 60, "2", "20", "2026", "2026-", "2026-1", "2026-01", "2026-01-", "2026-01-01", "2026-01-01T", "2026-01-01 ", "2026-01-01T10", "2026-01-01T10:", "2026-01-01T10:00", "2026-01-01T10:00:", "2026-01-01T10:00:00",
     "2026-01-01T10:00:00.", "2026-01-01T10:00:00.5", "2026-01-01T10:00:00Zx", "2026-01-01T10:00:00+", "2026-01-01T10:00:00+0", "2026-01-01T10:00:00+01", "2026-01-01T10:00:00+01:", "2026-01-01T10:00:00+01:0", "2026-01-01T10:00:00+25:00", "2026-01-01T10:00:00+01:99", "2026-13-01T10:00:00Z", "2026-02-30T10:00:00Z",
     "2026-01-01T25:00:00Z", "2026-01-01T10:60:00Z", "2026-01-01T10:00:61Z", "2026-01-01T10:00:60Z", "2026x01-01T10:00:00Z", "-026-01-01T10:00:00Z", "+2026-01-01T10:00:00Z", " 2026-01-01T10:00:00Z", "2026-01-01T10:00:00Z ", "ü", "üüüüüüüüüüüüüüüüüüüüüüü", "2026-01-01Ü10:00:00Z", "2026-01-01t10:00:00z",
     "2026-01-01_10:00:00Z", "202a-01-01T10:00:00Z", "2026-0a-01T10:00:00Z", "2026-01-01T1a:00:00Z", "99999-01-01T10:00:00Z", "9" * 20, "9" * 40, "{bad", "%", "--", "'", "a,b", "@nofile", "2026-01-01T10:00:00.1234567890123Z", "2026-01-01T10:00:00.Z", "0000-01-01T00:00:00Z", "2026-00-01T10:00:00Z", "2026-01-00T10:00:00Z"]
for s in S:
    for c in ("update zz-1 --title New --if-unchanged=", "update zz-1 --title New --json --if-unchanged="): print("--db -- " + c + shlex.quote(s))
for o in ("--label-any=-1", "--label=-1", "--label=-x", "--label-any=-", "--exclude-label=-1", "--label=''", "--label-any=''", "--label=' '", "--label='a b'", "--label-any=ü", "--label=--", "--assignee=-1", "--assignee=''", "--parent=-1", "--parent=''", "--type=-1", "--type=''"):
    for c in ("ready", "list", "blocked", "search thing", "count", "stale", "ready --no-db", "list --no-db", "ready --json", "list --json", "scheduler", "coordination status"): print(f"--db -- {c} {o}"); print(f"-- {c} {o}")
for k in ("none", "issue_prefix", "''", "a.b", "actor", "display.color"):
    for o in ("", " --allow-stale", " --no-auto-import", " --no-auto-flush", " --no-db", " --json", " --quiet", " --allow-stale --json"): print(f"-- config delete {k}{o}"); print(f"--db -- config delete {k}{o}")
