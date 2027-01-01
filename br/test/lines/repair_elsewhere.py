"""repair_elsewhere.py: lines for pairs.py: doctor's repairs where BEADS_JSONL or metadata.json names another file for issues.jsonl, with a database and with a text in its place"""
ISSUE = '{"id":"zz-1","title":"A","status":"open","priority":2,"issue_type":"task","created_at":"2026-01-02T03:04:05Z","updated_at":"2026-01-02T03:04:05Z"}\\n'


def named(file): return f"""--put '.beads/metadata.json={{"database":"beads.db","jsonl_export":"{file}"}}\\n'"""


STATES = [("--env BEADS_JSONL=HERE/y.jsonl", f"--put 'y.jsonl={ISSUE}'"), ("--env BEADS_JSONL=HERE/.beads/y.jsonl", f"--put '.beads/y.jsonl={ISSUE}'"), ("--env BEADS_JSONL=HERE/y.jsonl", ""),
          ("", f"--put '.beads/y.jsonl={ISSUE}' {named('y.jsonl')}"), ("", named("y.jsonl")), ("", f"--put '.beads/deletions.jsonl={ISSUE}' {named('deletions.jsonl')}")]
for before, after in STATES:
    for text in ("", "--put .beads/beads.db=text"):
        for form in ("--repair", "--repair --dry-run", "--repair --no-db", "--repair-indexes", "migrate-schema heal"):
            print(" ".join(f"--db {before} --after {after} {text} -- doctor {form}".split()))
