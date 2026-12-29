"""projects.py: links to other projects (external:PROJECT:CAPABILITY) whose folders config.yaml names, beside every state of those: lines for pairs.py"""
import json

T = "2026-01-02T03:04:05Z"


def issue(i, deps=(), **more):
    e = {"id": i, "title": f"T {i}", "status": "open", "priority": 2, "issue_type": "task", "created_at": T, "updated_at": T} | more
    if deps:
        e["dependencies"] = [{"issue_id": i, "depends_on_id": t, "type": k, "created_at": T, "created_by": "ann", "metadata": "{}", "thread_id": ""} for t, k in deps]
    return json.dumps(e, separators=(",", ":"))


CLOSED = {"status": "closed", "closed_at": T}
OTHER = "\\n".join([issue("o-1", labels=["provides:cap1", "x"], **CLOSED), issue("o-2", labels=["provides:cap2"]), issue("o-3", labels=["provides:cap3"]),
                    issue("o-4", labels=["provides:cap3"], **CLOSED), issue("o-5", labels=["provides:a:b", "provides:Cap4"], **CLOSED)]) + "\\n"
MORE = OTHER + issue("o-6", labels=["provides:cap2"], updated_at="2026-02-02T00:00:00Z", **CLOSED) + "\\n"
OWN = " ".join(f"--add '{x}'" for x in [
    issue("zz-a", [("external:other:cap1", "blocks")]), issue("zz-b", [("external:other:cap2", "blocks"), ("external:other:cap1", "waits-for")], priority=1),
    issue("zz-c", [("external:other:cap3", "conditional-blocks"), ("external:nobody:cap", "blocks")]), issue("zz-d", [("external:other:cap4", "related")]),
    issue("zz-e", [("external:other:a:b", "blocks"), ("zz-1", "blocks")], priority=0), issue("zz-p", [("external:other:cap2", "blocks")], issue_type="epic"),
    issue("zz-p.1", [("zz-p", "parent-child")]), issue("zz-p.2", [("zz-p", "parent-child"), ("external:other:cap3", "blocks")]), issue("zz-f", [("external:bad", "blocks")])])
CONF = "--put '.beads/config.yaml=external_projects:\\n  other: %s\\n'"
PUT = f"--put 'o1/.beads/issues.jsonl={OTHER}'"
MADE = "--br 'list --db o1/.beads/beads.db'"
COMMANDS = ["blocked", "blocked --json", "ready", "ready --json", "scheduler --json", "stats --json", "show zz-a", "show zz-b zz-1 --json", "dep list zz-b", "dep list zz-c --json", "dep tree zz-p",
            "dep tree zz-b --json"]
MORE_COMMANDS = ["blocked --limit 2", "blocked --priority 1 --json", "blocked --label x", "blocked --detailed", "blocked --json --quiet", "ready --limit 2", "ready --limit 2 --json", "ready --json --priority 1",
                 "ready --parent zz-p", "ready --parent zz-p --recursive --json", "scheduler", "scheduler --json --candidate-limit 2", "scheduler --json --limit 1", "stats", "stats --by-type --json",
                 "show zz-d --json", "show zz-f", "show zz-1", "show zz-1 zz-2 --json", "show zz-e --quiet", "show nope", "dep list zz-d", "dep list zz-e --direction both --json", "dep list zz-1 --direction up",
                 "dep tree zz-1 --direction up", "dep tree zz-e --format mermaid", "dep tree zz-c --depth 1", "blocked --format toon", "ready --format toon", "count", "list --json", "close zz-a", "close zz-c",
                 "update zz-a --title x + blocked", "ready --unassigned --json", "ready --assignee ann"]
BIG = f"--db {OWN}"
SOUND = f"{BIG} {CONF % 'o1'} {PUT} {MADE}"
FLAGS = ["", " --no-auto-import", " --allow-stale", " --no-db", " --no-auto-flush"]
STATES = {
    "nothing there": f"{BIG} {CONF % 'o1'}",
    "only issues.jsonl": f"{BIG} {CONF % 'o1'} {PUT}",
    "its file is newer": f"{SOUND} --after --put 'o1/.beads/issues.jsonl={MORE}'",
    "its file is gone": f"{SOUND} --after --gone o1/.beads/issues.jsonl",
    "the folder of the tracker itself": f"{BIG} {CONF % 'o1/.beads'} {PUT} {MADE}",
    "with a slash": f"{BIG} {CONF % 'o1/'} {PUT} {MADE}",
    "_beads": f"{BIG} {CONF % 'o1'} --put 'o1/_beads/issues.jsonl={OTHER}'",
    "both": f"{BIG} {CONF % 'o1'} --put 'o1/_beads/issues.jsonl={OTHER}' --put 'o1/.beads/issues.jsonl={issue('o-9')}\\n'",
    "a held lock": f"{SOUND} --after --put 'o1/.beads/issues.jsonl={MORE}' --held o1/.beads/.write.lock",
    "bytes": f"{BIG} {CONF % 'o1'} {PUT} --put 'o1/.beads/beads.db=not a database'",
    "empty": f"{BIG} {CONF % 'o1'} {PUT} --put 'o1/.beads/beads.db='",
    "another name": f"{BIG} {CONF % 'o1'} {PUT} --put 'o1/.beads/metadata.json={{\"database\":\"x.db\"}}'",
    "broken metadata": f"{BIG} {CONF % 'o1'} {PUT} --put 'o1/.beads/metadata.json={{'",
    "broken settings": f"{SOUND} --after --put 'o1/.beads/config.yaml=a: [1\\n'",
    "it doesn't import": f"{SOUND} --after --put 'o1/.beads/issues.jsonl={MORE}' --put 'o1/.beads/config.yaml=no-auto-import: true\\n'",
    "it has no database": f"{BIG} {CONF % 'o1'} {PUT} --put 'o1/.beads/config.yaml=no-db: true\\n'",
    "a broken line": f"{SOUND} --after --put 'o1/.beads/issues.jsonl={MORE}{{\\n'",
    "merge marks": f"{SOUND} --after --put 'o1/.beads/issues.jsonl=<<<<<<< a\\n{MORE}'",
    "unreadable": f"{SOUND} --after --mode o1/.beads/beads.db=000",
    "read-only": f"{SOUND} --after --mode o1/.beads/beads.db=444",
    "a redirect": f"{BIG} {CONF % 'o1'} --put 'o1/.beads/redirect=../../o2/.beads' --put 'o2/.beads/issues.jsonl={OTHER}'",
    "the own one": f"{BIG} {CONF % '.'}",
    "own database gone": f"{OWN} {CONF % 'o1'} {PUT} {MADE}",
    "own doesn't import": f"{BIG} --put '.beads/config.yaml=no-auto-import: true\\nexternal_projects:\\n  other: o1\\n' {PUT} {MADE} --after --put 'o1/.beads/issues.jsonl={MORE}'",
    "two projects": f"{BIG} --put '.beads/config.yaml=external_projects:\\n  other: o1\\n  nobody: o2\\n' {PUT} --put 'o2/.beads/issues.jsonl={issue('q-1', labels=['provides:cap'], **CLOSED)}\\n'",
    "names in other letters": f"{BIG} --put '.beads/config.yaml=external-projects:\\n  Other: o1\\n  \" nobody \": o1\\n' {PUT} {MADE}",
    "from the environment, which names none": f"{BIG} --env BD_EXTERNAL_PROJECTS_OTHER=o1 {PUT} {MADE}",
    "with dots, never imported": f"{BIG} {CONF % 'x/../o1'} --put x/note=x {PUT}",
    "with dots, and a database": f"{BIG} {CONF % 'x/../o1'} --put x/note=x {PUT} {MADE} --after --put 'o1/.beads/issues.jsonl={MORE}'",
}
lines = [f"{SOUND} -- {c}{f}" for c in COMMANDS + MORE_COMMANDS for f in FLAGS]
lines += [f"{s} -- {c}{f}" for s in STATES.values() for c in COMMANDS for f in ("", " --no-auto-import", " --no-db")]
print("\n".join(dict.fromkeys(lines)))
