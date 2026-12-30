#!/usr/bin/env python3
"""renames.py: lines for pairs.py: `sync --import-only --rename-prefix` on issues whose new id is free, taken or can't be made, with references that are there
twice; and `sync` with an issues.jsonl outside .beads, with and without --allow-external-jsonl"""
import json
import shlex

DAY = "2026-01-0%dT03:04:05Z"


def line(name, title="Other", day=5, **more):
    row = {"id": name, "title": title, "status": "open", "priority": 2, "issue_type": "task", "created_at": DAY % day, "updated_at": DAY % day, **more}
    return "--add " + shlex.quote(json.dumps({k: v for k, v in row.items() if v is not None}))


def link(name, target):
    return [{"issue_id": name, "depends_on_id": target, "type": "blocks", "created_at": DAY % 6, "created_by": "ann"}]


def talk(name):
    return [{"id": 7, "issue_id": name, "author": "ann", "text": "hi", "created_at": DAY % 6}]


GONE = {"status": "tombstone", "deleted_at": DAY % 7, "deleted_by": "ann", "delete_reason": "x", "original_type": "task"}
ISSUES = {
    "FREE": [line("old-abc")], "DEEP": [line("old-lib-core-x1")], "TWICE": [line("old-old-abc")], "THRICE": [line("old-old-old-abc")],
    "TAKEN": [line("old-1")], "TAKEN2": [line("old-1", description="why", created_by="ann")], "BOTH": [line("old-abc"), line("new-abc", "Third")],
    "THREE": [line("a-q1", "A"), line("b-q1", "B"), line("c-q1", "C")], "SAME": [line("a-1", "A"), line("b-1", "A"), line("c-1", "A")],
    "BARE": [line("nohyphen")], "ENDS": [line("old-")], "FIRST": [line("-abc")], "DOTS": [line("old-abc.1"), line("old-abc")], "CAPS": [line("Old-AbC")],
    "LINKS": [line("old-abc", dependencies=link("old-abc", "old-def")), line("old-def", "Third", dependencies=link("old-def", "zz-1"))],
    "TOWARD": [line("old-1", dependencies=link("old-1", "zz-1")), line("zz-8", "Eight", dependencies=link("zz-8", "old-1"))],
    "TALK": [line("old-abc", comments=talk("old-abc"))], "TALK1": [line("old-1", comments=talk("old-1"))],
    "REF": [line("old-abc", external_ref="gh-1")], "REFS": [line("old-abc", external_ref="gh-1"), line("old-def", "Third", external_ref="gh-1")],
    "REFOWN": [line("zz-8", external_ref="gh-1"), line("zz-9", "Nine", external_ref="gh-1")], "REFOLD": [line("old-abc"), line("zz-9", "Nine", external_ref="old-abc")],
    "OLDREF": [line("zz-9", "Nine", external_ref="old-abc"), line("old-abc")], "REFESC": [line("old-abc", external_ref="a\"b"), line("old-def", external_ref="a\"b")],
    "REFGONE": [line("old-abc", external_ref="gh-1", **GONE), line("zz-9", external_ref="gh-1")], "GONE": [line("old-abc", **GONE)], "GONE1": [line("old-1", **GONE)],
    "OVERGONE": [line("zz-abc", **GONE), line("old-abc")], "WISP": [line("old-abc", ephemeral=True)], "WISPS": [line("zz-abc", ephemeral=True), line("old-abc")],
    "WORDS": [line("old-1", "Ä \"x\"\ttab", description="line\nline")], "BLANK": [line("old-1", " First thing ")], "LABELS": [line("old-abc", labels=["b", "a"])],
    "NONE": [line("zz-8")], "NESTED": [line("old-1.1", dependencies=[{"issue_id": "old-1.1", "depends_on_id": "old-1", "type": "parent-child", "created_at": DAY % 6}]), line("old-1")],
}
HOW = """--rename-prefix | --rename-prefix --json | --rename-prefix --force | --rename-prefix --force --json | --rename-prefix --rebuild | --rename-prefix --no-db --json
--rename-prefix --no-db"""
HOW = HOW.replace("\n", " | ").split(" | ")
for name, rows in ISSUES.items():
    print(f"@{name} {' '.join(rows)}")
for name in ISSUES:
    for how in HOW:
        after = "" if "no-db" in how else " + list --all --json + sync --flush-only --force"
        print(f"--put '.beads/config.yaml=issue_prefix: zz' @{name} -- sync --import-only {how}{after}")
    print(f"--db --after @{name} -- sync --import-only --rename-prefix --json + list --all --json + sync --flush-only --force")
    print(f"--db --after @{name} -- sync --import-only --rename-prefix + show zz-abc")
    print(f"--db --after @{name} -- sync --import-only --json")

PLACES = {"out": "--env BEADS_JSONL=HERE/other.jsonl", "none": "--env BEADS_JSONL=HERE/none/deep/other.jsonl", "in": "--env BEADS_JSONL=HERE/.beads/other.jsonl",
          "gone": "--env BEADS_JSONL=HERE/.beads/none/other.jsonl", "git": "--env BEADS_JSONL=HERE/.git/other.jsonl", "up": "--env BEADS_JSONL=HERE/.beads/../other.jsonl",
          "there": "--put 'other.jsonl=' --env BEADS_JSONL=HERE/other.jsonl"}
MODES = """--flush-only | --flush-only --json | --import-only | --import-only --json | --status | --status --json | --merge | --rebuild | --flush-only --force | --import-only --rename-prefix"""
OWN = {"db": "--db", "jl": "", "pfx": "--db --after --put '.beads/config.yaml=issue_prefix: \"\"'", "bad": "--db --after --put '.beads/config.yaml=issue_prefix: 5'"}
for own, state in OWN.items():
    for place, setting in PLACES.items():
        for mode in MODES.replace("\n", " | ").split(" | "):
            for more in ("", " --allow-external-jsonl"):
                if own != "db" and (place not in ("out", "in") or "--json" in mode):
                    continue
                print(f"{state} {setting} -- sync {mode}{more}".strip())
    for mode in MODES.split(" | "):
        print(f"{state} -- sync {mode} --allow-external-jsonl".strip())
for place, setting in PLACES.items():
    for command in "where | where --json | info | info --json | config list | config get issue_prefix | config path | config set a b".split(" | "):
        print(f"--db {setting} -- {command}")
