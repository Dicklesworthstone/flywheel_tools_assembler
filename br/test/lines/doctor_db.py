"""doctor_db.py: lines for pairs.py: doctor in every form with --db: a copy, one that isn't there, an empty one, a text, a link, a dead link, a folder; and a copy with a damaged root page.
br repairs nothing outside .beads and .doctor: with an issues.jsonl beside the copy it gets as far as saying so"""
FORMS = ["doctor", "doctor --json", "doctor --quick", "doctor --robot-triage", "doctor --no-db", "doctor --no-db --json", "doctor health", "doctor health --json", "doctor capabilities --json", "doctor explain db.exists",
         "doctor --repair", "doctor --repair --dry-run", "doctor --repair --dry-run --json", "doctor --repair-indexes", "doctor undo latest", "doctor migrate-schema plan"]
PLACES = [("x.db", ""), ("n/x.db", ""), ("empty.db", "--after --put empty.db="), ("text.db", "--after --put text.db=text"), ("link.db", "--after --link link.db=HERE/.beads/beads.db"), ("dead.db", "--after --link dead.db=nowhere"),
          ("o", "--mode o=755"), (".beads/o", "--mode .beads/o=755"), (".beads/beads.db", ""), ("./.beads/../.beads/beads.db", "")]
for place in ("copy.db", ".beads/b.db"):        # made by a read: `create` would give its issue another random id on each side
    for form in FORMS: print(f"--db --br '--db {place} list' -- --db {place} {form}")
    for tree in ("idx_issues_status", "idx_events_issue", "labels", "sqlite_autoindex_issues_1"):
        for form in ("doctor", "doctor --no-db", "doctor --repair --dry-run", *(["doctor --repair"] if place == "copy.db" else [])):
            print(f"--db --link bin/git=/usr/bin/git --env PATH=HERE/bin --br '--db {place} list' --after --hurt {place}={tree} -- --db {place} {form}")
ROW = '{"id":"zz-1","title":"A","status":"open","priority":2,"issue_type":"task","created_at":"2026-01-02T03:04:05Z","updated_at":"2026-01-02T03:04:05Z"}'
GIT = f"--link bin/git=/usr/bin/git --env PATH=HERE/bin --put 'issues.jsonl={ROW}\\n'"
for tree in ("labels", "idx_issues_status", "idx_issues_status:zero", "events", "blocked_issues_cache", "metadata"):
    for form in ("doctor", "doctor --repair", "doctor --repair --json", "doctor --repair --dry-run"):
        print(f"--db {GIT} --br '--db copy.db list' --after --hurt copy.db={tree} -- --db copy.db {form}")
for how in ("", "--put copy.db=", "--put copy.db=text"):
    for form in ("doctor", "doctor --repair", "doctor --repair --dry-run"): print(f"--db {GIT} {how} -- --db copy.db {form}".replace("  ", " "))
for place, how in PLACES:
    for form in FORMS: print(f"--db {how} -- --db {place} {form}".replace("  ", " "))
