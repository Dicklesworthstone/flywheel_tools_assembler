"""elsewhere_moves.py [COMMAND ..]: commands that change or read an issue of another tracker, by routes.jsonl, as lines for pairs.py: every option form with
the other tracker with and without a database, and with odd states of either. Without a COMMAND: all that the port can do there. COMMAND may also be
tty (every form on a terminal), owed (rows of the own tracker that wait for their export, behind every kind of end) or theirs (every command beside each odd
state of the other tracker, with a database and without)"""
import json
import sys

T = "2026-01-02T03:04:05Z"


def issue(i, **more):
    return json.dumps({"id": i, "title": f"T {i}", "status": "open", "priority": 2, "issue_type": "task", "created_at": T, "updated_at": T, **more}, separators=(",", ":"))


ROUTES = "--put '.beads/routes.jsonl={\"prefix\":\"ea-\",\"path\":\"e1\"}\\n{\"prefix\":\"eb-\",\"path\":\"e2\"}\\n{\"prefix\":\"zz-\",\"path\":\".\"}\\n'"
E1 = "--put 'e1/.beads/issues.jsonl=" + "\\n".join([
    issue("ea-1", labels=["core"], description="Old text", assignee="bob"),
    issue("ea-2", status="in_progress", dependencies=[{"issue_id": "ea-2", "depends_on_id": "ea-1", "type": "blocks", "created_at": T, "created_by": "ann"}]),
    issue("ea-3", status="closed", closed_at=T, close_reason="Done"),
    issue("ea-4", status="deferred", defer_until="2030-01-01T00:00:00Z")]) + "\\n'"
E2 = "--put 'e2/.beads/issues.jsonl=" + issue("eb-1") + "\\n'"
# the other tracker has its database, too: br itself makes it there, from the line's folder
MADE = "--br 'show ea-1 --json'"

FORMS = {
    "update": ["update ea-1 --title New", "update ea-1 --title New --json", "update ea-1 --title New --format toon", "update ea-1 --title New -q", "update ea-1 --status in_progress", "update ea-1 --claim",
               "update ea-1 --claim --json", "update ea-2 --claim", "update ea-1 --priority 0 --type bug", "update ea-1 --add-label a --remove-label core", "update ea-1 --set-labels x,y",
               "update ea-1 --assignee ''", "update ea-1 --description 'New text'", "update ea-1 --status closed", "update ea-3 --status open", "update ea-1 --parent ea-2", "update ea-1 --parent zz-1",
               "update ea-1 --status nonsense", "update ea-1 --priority 9", "update ea-9 --title x", "update ea-9 --title x --json", "update ea-1 ea-3 --title Both", "update ea-3 ea-1 --priority 1 --json",
               "update ea-1", "update ea-1 --title New --actor eve", "update ea-1 --title New --no-auto-flush", "update ea-1 --title New --no-auto-import", "update ea-1 --title 'T ea-1'", "update ea-1 --due 2027-01-01",
               "update ea-1 --external-ref gh-7", "update ea-1 ea-2 --external-ref gh-7", "update ea-1 --title New + show ea-1", "update ea-1 --title New + update --priority 1", "update ea-1 zz-1 --title Mixed",
               "update ea-1 eb-1 --title Mixed --json", "update zz-1 --title Own", "update ea-1 --title New --no-db", "update ea-1 --title New --lock-timeout 5"],
    "close": ["close ea-1", "close ea-1 --json", "close ea-1 --format toon", "close ea-1 -q", "close ea-1 --reason 'All done'", "close ea-2", "close ea-2 --force", "close ea-3", "close ea-3 --json", "close ea-9", "close ea-9 --json",
              "close ea-1 ea-3", "close ea-1 --suggest-next", "close ea-1 --suggest-next --json", "close ea-1 + show ea-1", "close ea-1 + reopen", "close ea-1 zz-1", "close ea-1 --actor eve", "close ea-1 --session s1",
              "close ea-1 --no-auto-flush", "close ea-1 --bypass-policy", "close ea-1 --no-db", "close ea-1 --robot"],
    "reopen": ["reopen ea-3", "reopen ea-3 --json", "reopen ea-3 -q", "reopen ea-3 --reason Again", "reopen ea-1", "reopen ea-1 --json", "reopen ea-9", "reopen ea-3 ea-1", "reopen ea-3 zz-3", "reopen ea-3 --format toon",
               "reopen ea-3 + show ea-3", "reopen ea-3 --no-db", "reopen ea-3 --robot"],
    "defer": ["defer ea-1", "defer ea-1 --json", "defer ea-1 --until 2030-02-02", "defer ea-1 --until nonsense", "defer ea-4", "defer ea-3", "defer ea-9", "defer ea-1 ea-2 --json", "defer ea-1 zz-1", "defer ea-1 -q",
              "defer ea-1 --format toon", "defer ea-1 + undefer ea-1", "defer ea-1 --no-db", "defer ea-1 --robot"],
    "undefer": ["undefer ea-4", "undefer ea-4 --json", "undefer ea-1", "undefer ea-9", "undefer ea-4 ea-1 --json", "undefer ea-4 zz-1", "undefer ea-4 -q", "undefer ea-4 --format toon", "undefer ea-4 --no-db", "undefer ea-4 --robot"],
    "delete": ["delete ea-1", "delete ea-1 --force", "delete ea-1 --force --json", "delete ea-1 --cascade", "delete ea-1 --cascade --json", "delete ea-3", "delete ea-3 --json", "delete ea-3 --reason 'Not needed'", "delete ea-3 --dry-run",
               "delete ea-1 --dry-run --json", "delete ea-9", "delete ea-3 ea-4", "delete ea-3 zz-3", "delete ea-3 -q", "delete ea-3 --hard", "delete ea-3 --no-db", "delete ea-3 + show ea-3"],
    "comments": ["comments add ea-1 hi", "comments add ea-1 hi --json", "comments add ea-1 hi -q", "comments add ea-1 hi --format toon", "comments add ea-1 hi --author eve", "comments add ea-9 hi", "comments add ea-1 ''", "comments ea-1",
                 "comments list ea-1", "comments list ea-1 --json", "comments add ea-1 hi + comments list ea-1", "comments add ea-1 hi + update --title x", "comments add ea-1 hi --no-db", "comments add ea-1 zz-1 hi",
                 "comments add ea-1 --message hi", "comments add zz-1 ea-1"],
    "label": ["label add ea-1 a", "label add ea-1 a --json", "label add ea-1 core", "label add ea-1 ea-2 a", "label add ea-1 a -q", "label add ea-9 a", "label remove ea-1 core", "label remove ea-1 core --json", "label remove ea-1 nope",
              "label list ea-1", "label list ea-1 --json", "label list ea-9", "label add ea-1 zz-1 a", "label add ea-1 a --no-db", "label add ea-1 a + label list ea-1", "label add ea-1 'bad label'"],
    "dep": ["dep add ea-1 ea-3", "dep add ea-1 ea-3 --json", "dep add ea-1 ea-2", "dep add ea-1 ea-1", "dep add ea-1 zz-1", "dep add zz-1 ea-1", "dep add ea-1 ea-9", "dep add ea-1 eb-1", "dep add ea-1 ea-3 --type related",
            "dep remove ea-2 ea-1", "dep remove ea-2 ea-1 --json", "dep remove ea-1 ea-3", "dep list ea-2", "dep list ea-2 --json", "dep list ea-1 --direction up", "dep tree ea-2", "dep tree ea-2 --json", "dep list ea-9",
            "dep add ea-1 external:p:c", "dep add ea-1 ea-3 --no-db"],
    "graph": ["graph ea-1", "graph ea-1 --json", "graph ea-9", "graph ea-1 --compact", "graph ea-1 --no-db"],
    "lint": ["lint ea-1", "lint ea-1 --json", "lint ea-1 ea-2", "lint ea-1 zz-1", "lint ea-9", "lint ea-1 --no-db"],
    "audit": ["audit log ea-1", "audit log ea-1 --json", "audit log ea-9", "audit log ea-1 --no-db"],
}
# one plain form of each, for the odd states
PLAIN = {"update": ["update ea-1 --title New", "update ea-1 --title New --json", "update ea-1 --status in_progress"], "close": ["close ea-1", "close ea-1 --json"], "reopen": ["reopen ea-3"], "defer": ["defer ea-1"], "undefer": ["undefer ea-4"],
         "delete": ["delete ea-3"], "comments": ["comments add ea-1 hi", "comments list ea-1"], "label": ["label add ea-1 a", "label list ea-1"], "dep": ["dep add ea-1 ea-3", "dep list ea-2"], "graph": ["graph ea-1"], "lint": ["lint ea-1"],
         "audit": ["audit log ea-1"]}
# without an id: the one that was touched last
UNNAMED = {"update": ["update --title New", "update --title New --json", "update --title New --actor eve", "update --status closed", "update --title New -q"], "close": ["close", "close --json", "close --actor eve"], "reopen": ["reopen", "reopen --json"],
           "defer": ["defer"], "delete": ["delete", "delete --hard"], "comments": ["comments"], "label": ["label list"], "graph": ["graph", "graph --all"], "lint": ["lint"]}
TOUCHED = ["--db --put '.beads/last-touched=ea-1\\nann\\n'", "--db --put '.beads/last-touched=ea-3\\nann\\n'", "--db --put '.beads/last-touched=ea-1'", "--db --put '.beads/last-touched=ea-1\\nbob\\n'", "--db --put '.beads/last-touched=ea-9\\nann'",
           "--db --put 'e1/.beads/last-touched=ea-1\\nann'"]
CONFIG = "--put '{}/config.yaml={}\\n'"
POLICY = "--put '{}/policy.yaml={}\\n'"
STATES = [
    # the line's own tracker
    "--db --put '.beads/last-touched=ea-1\\nann\\n'", "--db --put '.beads/last-touched=zz-1'", "--db " + CONFIG.format(".beads", "issue_prefix: zz\\nactor: carl"), "--db " + CONFIG.format(".beads", "a: [b"),
    "--db " + CONFIG.format(".beads", "context:\\n  inherited: true"), "--db " + CONFIG.format(".beads", "no-db: true"), "--db " + CONFIG.format(".beads", "lock-timeout: 7"), "--db --env BR_ACTOR=eve", "--db --env BD_ACTOR=",
    "--db --env BEADS_CACHE_DIR=HERE/cache", "--db --env BEADS_DIR=HERE/.beads", "--db --env BR_OUTPUT_FORMAT=json", "--db --env BR_OUTPUT_FORMAT=toon", "--db --later 'First thing=>Changed'",
    "--db --later-add '{\"id\":\"zz-8\",\"title\":\"More\",\"status\":\"open\",\"priority\":2,\"issue_type\":\"task\",\"created_at\":\"" + T + "\",\"updated_at\":\"" + T + "\"}'",
    "--db --sql \"insert into dirty_issues values('zz-1','" + T + "')\"", "--db --sql \"update metadata set value='true' where key='needs_flush'\"", "--db --sql \"insert or replace into metadata values('needs_flush','true')\"",
    "--db --sql 'delete from issues'", "--db --gone .beads/issues.jsonl", "--db --gone .beads/beads.db", "", "--db --swap", "--db --no-jsonl", "--db --held .beads/.write.lock", "--db --lost \"\"",
    "--db " + POLICY.format(".beads", "close_policy:\\n  require_reason: true"), "--db " + POLICY.format(".beads", "close_policy:\\n  min_reason_length: 30"),
    "--db " + POLICY.format(".beads", "a: 1") + " " + POLICY.format("e1/.beads", "b: 1"),
    # the other one
    "--db " + CONFIG.format("e1/.beads", "issue_prefix: ea\\nactor: carl"), "--db " + CONFIG.format("e1/.beads", "a: [b"), "--db " + CONFIG.format("e1/.beads", "no-db: true"), "--db " + CONFIG.format("e1/.beads", "issue_prefix: qq"),
    "--db " + CONFIG.format("e1/.beads", "no-auto-flush: true"), "--db " + POLICY.format("e1/.beads", "close_policy:\\n  require_reason: true"), "--db " + POLICY.format("e1/.beads", "a: [b"),
    "--db --put 'e1/.beads/metadata.json={\"database\":\"o.db\",\"jsonl_export\":\"issues.jsonl\"}'", "--db --put 'e1/.beads/metadata.json=x'", "--db --put 'e1/.beads/routes.jsonl={\"prefix\":\"ea-\",\"path\":\"../e2\"}\\n'",
    "--db --put 'e1/.beads/last-touched=ea-3'", "--db --held e1/.beads/.write.lock", "--db --put e1/.beads/beads.db=garbage", "--db --put e1/.beads/beads.db=", "--db --put e1/.beads/beads.db/x=y", "--db --mode e1/.beads/issues.jsonl=444",
    "--db --mode e1/.beads=555", "--db --gone e1/.beads/issues.jsonl", "--db --gone e1/.beads", "--db --put 'e1/.beads/.gitignore=x'",
]
OF_MADE = ["--db", "--db --after --later-other", "--db --after --mode e1/.beads/beads.db=444", "--db --after --mode e1/.beads/beads.db=000", "--db --after --put e1/.beads/beads.db=garbage", "--db --after --gone e1/.beads/beads.db",
           "--db --after --gone e1/.beads/issues.jsonl", "--db --after --held e1/.beads/.write.lock"]

# the own tracker has something to store behind the command, if that ends well
OWED = ["", "--db --sql \"insert into dirty_issues values('zz-1','" + T + "')\"", "--db --sql \"insert or replace into metadata values('needs_flush','true')\"", "--db --no-jsonl", "--db --later 'First thing=>Changed'",
        "--db --sql \"insert into dirty_issues values('zz-1','" + T + "')\" --later 'First thing=>Changed'", "--db --sql \"insert into dirty_issues values('zz-1','" + T + "')\" --after --add '<<<<<<< HEAD'"]
ENDS = ["update ea-9 --title x", "update ea-1 --title New --no-auto-flush", "update ea-1 --title New --no-auto-import", "update ea-1 --title New --allow-stale", "update ea-1 --title New --no-db", "update ea-1 --title 'T ea-1'",
        "update ea-1 --status nonsense", "update ea-1 --title New + list --json", "close ea-3", "close ea-1 ea-3", "close ea-9", "reopen ea-1", "defer ea-3", "delete ea-1", "delete ea-1 --dry-run", "delete ea-9",
        "comments add ea-1 ''", "comments list ea-9", "label add ea-1 core", "label add ea-1 'bad label'", "dep add ea-1 zz-1", "dep add ea-1 ea-1", "dep add ea-1 external:p:c", "dep remove ea-1 ea-3", "graph ea-9",
        "lint ea-1", "audit log ea-9", "show ea-1", "show ea-9", "update ea-1 --title New --format toon", "update ea-1 --title New -q", "close ea-1 --json"]


def terminal():
    out = []
    for forms in FORMS.values():
        for form in forms:
            out += [f"--tty 100 --db {ROUTES} {E1} {E2} -- {form}", f"--tty 60 {ROUTES} {E1} {E2} -- {form}"]
    return out


def owed():
    return [f"{ROUTES} {E1} {E2} {more} {state} -- {end}" for end in ENDS for state in OWED for more in ("", "--put '.beads/config.yaml=sync:\\n  history_enabled: false\\n'")[:1 if state == "" else 2]]


# the other tracker, before it has a database and after
THEIRS = ["", "--put e1/.beads/beads.db=garbage", "--put e1/.beads/beads.db=", "--put 'e1/.beads/config.yaml=no-db: true\\n'", "--held e1/.beads/.write.lock", "--mode e1/.beads=555", "--gone e1/.beads", "--gone e1/.beads/issues.jsonl",
          "--put e1/.beads/issues.jsonl=", "--put e1/.beads/issues.jsonl=garbage", "--put e1/.beads/policy.yaml=a", "--put 'e1/.beads/config.yaml=a: [1'"]
THEIRS_MADE = ["--put e1/.beads/beads.db=garbage", "--put e1/.beads/beads.db=", "--mode e1/.beads/beads.db=444", "--mode e1/.beads/beads.db=000", "--gone e1/.beads/beads.db", "--gone e1/.beads/beads.db-wal", "--held e1/.beads/.write.lock"]
ASKED = ["show ea-1", "comments ea-1", "comments list ea-1 --json", "label list ea-1", "dep list ea-1", "dep tree ea-1 --json", "graph ea-1", "lint ea-1", "audit log ea-1", "audit log ea-1 --json", "update ea-1 --title New",
         "close ea-1", "delete ea-3", "label add ea-1 a", "comments add ea-1 hi", "dep add ea-1 ea-3"]


def theirs():
    out = []
    for ask in ASKED:
        for state in THEIRS:
            out += [f"--db {ROUTES} {E1} {E2} {state} -- {ask}{more}" for more in ("", " --no-db")]
        out += [f"--db {ROUTES} {E1} {E2} {MADE} --after {state} -- {ask}" for state in THEIRS_MADE]
    return out


def lines(names):
    out = []
    for name in names:
        if name in ("tty", "owed", "theirs"):
            out += terminal() if name == "tty" else owed() if name == "owed" else theirs()
            continue
        for form in FORMS[name]:
            out += [f"--db {ROUTES} {E1} {E2} -- {form}", f"--db {ROUTES} {E1} {E2} {MADE} -- {form}", f"{ROUTES} {E1} {E2} -- {form}"]
        for form in UNNAMED.get(name, []):
            out += [f"{ROUTES} {E1} {E2} {state} -- {form}" for state in TOUCHED]
        for form in PLAIN[name]:
            out += [f"{ROUTES} {E1} {E2} {state} -- {form}" for state in STATES]
            for state in OF_MADE:
                if "--later-other" not in state:
                    out.append(f"{ROUTES} {E1} {E2} {MADE} {state} -- {form}")
    return list(dict.fromkeys(out))


if __name__ == "__main__":
    print("\n".join(lines(sys.argv[1:] or ["update"])))
