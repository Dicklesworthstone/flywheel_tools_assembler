#!/usr/bin/env python3
"""omitted.py: lines for pairs.py: an import that leaves out what the database has, tombstones among it, old ones and new ones, with and without a number of
days for which they are kept; and imports and `init` beside a merge that hasn't ended"""
import json
import shlex

DAY = "20%02d-01-0%dT03:04:05Z"


WRITTEN = {}


def row(name, year, **more):
    at = {"created_at": DAY % (year, 1), "updated_at": DAY % (year, 2)}
    WRITTEN[name] = json.dumps({"id": name, "title": "Gone " + name, "status": "tombstone", "priority": 2, "issue_type": "task", **at, **more})
    return "--add " + shlex.quote(WRITTEN[name])


def without(lines):
    """the same file later, without these"""
    return " ".join("--later " + shlex.quote(text + "=>") for name, text in WRITTEN.items() if name in lines)


OLD, NEW = row("zz-t1", 20, deleted_at=DAY % (20, 2)), row("zz-t2", 26, deleted_at="2099-01-01T00:00:00Z")
BARE, ODD = row("zz-t3", 20), row("zz-t4", 20, deleted_at="yesterday")
OPEN = row("zz-t5", 20, status="open", closed_at=None)
ROWS = {"old": OLD, "new": NEW, "both": f"{OLD} {NEW}", "bare": BARE, "odd": ODD, "all": f"{OLD} {NEW} {BARE} {OPEN}"}
DAYS = {"none": "", "0": "0", "30": "30", "1": "1", "40000": "40000", "big": "18446744073709551615"}
STORED = {"": "", "own": "[\"zz-t1\"]", "other": "[\"zz-9\"]", "two": "[\"zz-9\", \"zz-t1\"]", "empty": "[]", "dup": "[\"zz-9\",\"zz-9\"]", "bad": "x", "esc": "[\"zz\\u002dt1\"]"}
LOOK = "sync --import-only --json + list --all --json + sync --flush-only --json + sync --merge --json"
for days, number in DAYS.items():
    meta = f"""--put '.beads/metadata.json={{"deletions_retention_days":{number}}}' """ if number else ""
    for rows, lines in ROWS.items():
        print(f"{meta}--db {lines} {without(lines)} -- {LOOK}")
        print(f"{meta}--db {lines} {without(lines[:len(lines) // 2])} -- {LOOK}")
        print(f"{meta}--db {lines} {without(lines)} -- list --json + sync --status --json + update zz-1 --title x")
        print(f"{meta}--db {lines} {without(lines)} -- sync --import-only --force + sync --import-only --rebuild --json")
    if days in ("none", "30"):
        for name, text in STORED.items():
            if name:
                sql = shlex.quote(f"insert into metadata(key,value) values ('import_omitted_ids','{text}')")
                print(f"{meta}--db {ROWS['all']} --sql {sql} {without(ROWS['all'])} -- {LOOK}")
PENDING = {"v2": "{}", "v1": "{}", "full": '{"schema_version":2}'}
for name, text in PENDING.items():
    key = "sync_merge_pending_" + (name if name.startswith("v") else "v2")
    state = "--db --sql " + shlex.quote(f"insert into metadata(key,value) values ('{key}','{text}')")
    for mode in """init | init --force | init --prefix qq | init --json | sync --import-only | sync --import-only --json | sync --import-only --force | sync --import-only --rebuild
sync --import-only --no-db | sync --import-only --no-db --json | sync --import-only --rebuild --no-db | sync --import-only --rename-prefix | sync --import-only --rename-prefix --no-db
sync --flush-only | sync --flush-only --no-db | sync --rebuild | create X | create X --no-db | update zz-1 --title Y --no-db | list | sync --status""".replace("\n", " | ").split(" | "):
        print(f"{state} -- {mode}")
        print(f"{state} --after --add '{{\"id\":\"zz-8\",\"title\":\"Eight\",\"status\":\"open\",\"priority\":2,\"issue_type\":\"task\",\"created_at\":\"2026-01-05T03:04:05Z\",\"updated_at\":\"2026-01-05T03:04:05Z\"}}' -- {mode}")
