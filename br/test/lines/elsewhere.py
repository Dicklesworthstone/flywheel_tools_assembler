"""elsewhere.py: metadata.json that names a database in another folder, for the line's own tracker and for one behind a route, and odd paths and
redirects of routes, as lines for pairs.py: elsewhere.lines"""
import json

T = "2026-01-02T03:04:05Z"


def issue(i):
    return json.dumps({"id": i, "title": f"T {i}", "status": "open", "priority": 2, "issue_type": "task", "created_at": T, "updated_at": T}, separators=(",", ":"))


def meta(name, where=".beads", more=""):
    return f"--put '{where}/metadata.json={{\"database\":\"{name}\"{more}}}'"


COMMANDS = ["list", "show zz-1 --json", "create T --parent zz-2 + list", "update zz-1 --title x + show zz-1", "ready", "where", "where --json", "info", "info --json", "doctor", "sync --flush-only", "sync --status",
            "config list", "config get issue_prefix", "stats", "list --no-db", "update zz-1 --title x --no-db", "comments add zz-1 hi", "close zz-1 + sync --status --json", "history list",
            "sync --import-only", "init", "search T", "dep add zz-1 zz-3 + dep cycles", "blocked --json", "delete zz-3 --force", "audit log zz-1", "config set a b"]
out = []
for name in ["sub/x.db", "./x.db", "../x.db", "/nowhere/x.db", "sub/deep/beads.db", "sub//x.db", "sub/../x.db"]:
    for c in COMMANDS:
        out.append(f"{meta(name)} -- {c}")
        if name.startswith("sub/") and name != "sub/../x.db":
            out.append(f"{meta(name)} --put .beads/{name.rsplit('/', 1)[0]}/note=x -- {c}")
E1 = "--put 'e1/.beads/issues.jsonl=" + issue("ea-1") + "\\n'"


def route(path):
    return f"--put '.beads/routes.jsonl={{\"prefix\":\"ea-\",\"path\":\"{path}\"}}\\n'"


for show in ("show ea-1", "show ea-1 --json", "show ea-1 zz-1", "show ea-1 --no-db"):
    for name in ["sub/x.db", "./x.db", "../x.db", "/nowhere/x.db"]:
        out.append(f"--db {route('e1')} {E1} {meta(name, 'e1/.beads')} -- {show}")
        out.append(f"--db {route('e1')} {E1} {meta(name, 'e1/.beads')} --put e1/.beads/sub/note=x -- {show}")
    for path in ["e1", "e1/", "e1/.", "./e1", "e1//", "e1/.beads", "e1/.beads/", "e1/.beads/.", "e1/_beads", " e1", "e1 ", "", ".", "..", "e1/..", "e2", "/", "/nowhere", "e1/.beads/issues.jsonl", "e1/x/..", "../w/e1", "e1\\\\u0000", "é1"]:
        out.append(f"--db {route(path)} {E1} -- {show}")
    U = "--put 'e1/_beads/issues.jsonl=" + issue("ea-1") + "\\n'"
    for path in ["e1", "e1/_beads"]:
        out.append(f"--db {route(path)} {U} -- {show}")
    out.append(f"--db {route('e1')} {E1} --mode e1/.beads=000 -- {show}")
    out.append(f"--db {route('e1')} {E1} --mode e1=000 -- {show}")
    out.append(f"--db {route('e1')} {E1} --put 'e1/.beads/redirect={'x' * 4097}' -- {show}")
    out.append(f"--db {route('e1')} {E1} --put 'e1/.beads/redirect={'x' * 4096}' -- {show}")
    for n in (9, 10, 11):
        chain = " ".join(f"--put c{i}/.beads/redirect=../../c{i + 1}/.beads" for i in range(n))
        out.append(f"--db {route('c0')} {chain} --put 'c{n}/.beads/issues.jsonl={issue('ea-1')}\\n' -- {show}")
    town = "--put mayor/town.json={}"
    out.append(f"--db {town} {route('e1')} {E1} -- {show}")
for n in (9, 10, 11):                           # the line's own tracker behind a chain
    chain = "--put .beads/redirect=../c1/.beads " + " ".join(f"--put c{i}/.beads/redirect=../../c{i + 1}/.beads" for i in range(1, n))
    for c in ("list", "where", "show zz-1 --json", "create T", "doctor", "info", "config list", "init", "sync --status"):
        out.append(f"{chain} --put 'c{n}/.beads/issues.jsonl={issue('zz-1')}\\n' -- {c}")
for r in ("a\\nb", "x" * 4097, "/nowhere", ".", "..", "issues.jsonl"):
    for c in ("list", "where --json", "create T", "doctor", "version"):
        out.append(f"--put '.beads/redirect={r}' -- {c}")
lines = list(dict.fromkeys(line for line in out))
print("\n".join(lines))
