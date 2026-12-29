"""doctor_places.py: doctor in all its forms behind redirects and beside databases elsewhere; other commands that lock for themselves there; and control lines
whose only difference is a hash over times: doctor3.lines"""
import json

T = "2026-01-02T03:04:05Z"


def issue(i):
    return json.dumps({"id": i, "title": f"T {i}", "status": "open", "priority": 2, "issue_type": "task", "created_at": T, "updated_at": T}, separators=(",", ":"))


FORMS = ["doctor", "doctor --json", "doctor --quick", "doctor --robot-triage", "doctor --no-db", "doctor health", "doctor health --json", "doctor capabilities --json", "doctor --repair", "doctor --repair --dry-run",
         "doctor -q", "doctor ls-runs"]
C1 = "--put 'c1/.beads/issues.jsonl=" + issue("zz-1") + "\\n'"
STATES = ["--put .beads/redirect=../c1/.beads " + C1, "--db --put .beads/redirect=../c1/.beads " + C1, "--put .beads/redirect=.", "--db --put .beads/redirect=.", "--put .beads/redirect=/nowhere", "--put .beads/redirect=..",
          "--put .beads/redirect=../c1/.beads --put c1/.beads/redirect=../../.beads", "--put .beads/redirect=../c1/.beads --put c1/.beads/redirect=../../c2/.beads " + C1.replace("c1", "c2"),
          "--env BEADS_DIR=.beads --put .beads/redirect=/nowhere", "--env BEADS_DIR=.beads --put .beads/redirect=../c1/.beads " + C1,
          "--put '.beads/metadata.json={\"database\":\"sub/x.db\"}'", "--put '.beads/metadata.json={\"database\":\"sub/x.db\"}' --put .beads/sub/note=x", "--db --put '.beads/metadata.json={\"database\":\"../x.db\"}'",
          "--put '.beads/metadata.json={\"database\":\"/nowhere/x.db\"}'"]
lines = [f"{s} -- {f}" for s in STATES for f in FORMS]
OTHERS = ["config delete a", "config set issue_prefix qq", "audit record --kind note --issue-id zz-1", "agents --check", "history list", "history prune", "capacity show", "epic status", "epic close-eligible", "gate list zz-1",
          "gate report zz-1 --gate g --status pass", "vcs-status", "version", "schema", "sync --merge", "sync --reconcile --dry-run", "sync --reconcile", "sync --import-only --force", "sync --flush-only --force", "query list",
          "changelog", "lint", "orphans", "dep tree zz-2", "label list zz-1", "info --schema", "config path", "config list --json", "coordination status", "scheduler", "q new", "reopen zz-1", "defer zz-1 --until 2030-01-01",
          "delete zz-1 --dry-run", "stale", "count", "graph", "dep import x"]
for s in STATES[10:]:
    lines += [f"{s} -- {o}" for o in OTHERS]
lines += ["--db -- close zz-1 + sync --status --json", "-- close zz-1 + sync --status --json"]
print("\n".join(lines))
