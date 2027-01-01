"""routed_ids.py: lines for pairs.py: ids that lead to another tracker (routes.jsonl), while the line's own tracker is sound, has an export file that br refuses, or a policy.yaml
that isn't YAML, and with the import or the export switched off. br doesn't open the own tracker then, or opens it only for its locks."""
import json


def quoted(text):
    return "'" + text.replace("'", "'\"'\"'") + "'"


def issue(name):
    return json.dumps({"id": name, "title": "There", "created_at": "2026-01-02T03:04:05Z", "updated_at": "2026-01-02T03:04:05Z"}, separators=(",", ":")) + "\\n"


def put(file, text):
    return "--put " + quoted(f"{file}={text}") + " "


def named(file):
    return put(".beads/metadata.json", json.dumps({"database": "beads.db", "jsonl_export": file}))


ROUTES = put(".beads/routes.jsonl", '{"prefix":"ea-","path":"e1"}\\n') + put("e1/.beads/issues.jsonl", issue("ea-1") + issue("ea-2"))
OWN = ["", "--gone .beads/issues.jsonl ", put(".beads/beads.base.jsonl", "x"), put(".beads/policy.yaml", "a: ["), named("y.txt") + put(".beads/y.txt", issue("zz-1")),
       named("../.beads/y.txt") + put(".beads/y.txt", issue("zz-1")), named("../out/y.jsonl") + put("out/y.jsonl", issue("zz-1")), named("gone.txt"),
       "--mode .beads/issues.jsonl=000 ", named(".git/y.jsonl") + put(".beads/.git/y.jsonl", issue("zz-1"))]
COMMANDS = ["show ea-1", "show ea-1 zz-1", "show zz-1", "comments ea-1", "comments list ea-1", "label list ea-1", "dep list ea-1", "dep tree ea-1", "graph ea-1", "lint ea-1",
            "audit log ea-1", "update ea-1 --title N", "close ea-1", "label add ea-1 l", "create T --parent ea-1"]
for before in ("--after ", "--db --after "):
    for own in OWN:
        for command in COMMANDS:
            for options in ("", " --no-auto-import", " --allow-stale", " --no-auto-import --no-auto-flush", " --no-db"):
                print(before + ROUTES + own + "-- " + command + options)
