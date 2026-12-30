"""close_gates.py: closing against the project's policy, with a bypass, in part, and gate reports that are repeated or from an earlier status. Lines for pairs.py"""
ISSUE = '{{"id":"{}","title":"{}","description":"{}","status":"{}","priority":2,"issue_type":"task","created_at":"2025-03-01T10:00:00Z","updated_at":"2025-03-01T10:00:00Z"{}}}'
WAITS = ',"dependencies":[{"issue_id":"zz-6","depends_on_id":"zz-5","type":"blocks","created_at":"2025-03-01T10:00:00Z","created_by":"ann"}]'
FAMILY = "".join(f"--add '{ISSUE.format(*a)}' " for a in (
    ("zz-4", "With criteria", "## Acceptance Criteria\\n- [ ] one\\n- [x] two\\n", "open", ""),
    ("zz-5", "A plain one", "", "open", ""),
    ("zz-6", "Put off", "", "deferred", WAITS)))
REASON = "close_policy: {require_close_reason: {enabled: true, min_length: 20}}"
GATES = 'workflow: {strict: true, gates: {"open -> closed": {require_all: [ci_green]}, "in_progress -> closed": {require_all: [ci_green, review]}}}'
POLICY = {
    "reason": "{" + REASON + "}",
    "criteria": "{close_policy: {require_acceptance_criteria_satisfied: {enabled: true}}}",
    "self": "{close_policy: {forbid_self_close_after_in_progress: {enabled: true}}}",
    "put off": "{close_policy: {forbid_close_with_deferred_dependents: {enabled: true}}}",
    "references": "{close_policy: {require_typed_references: {enabled: true, required_kinds: [commit, pr]}}}",
    "several": "{close_policy: {require_close_reason: {enabled: true, min_length: 20}, require_acceptance_criteria_satisfied: {enabled: true}, "
               "require_typed_references: {enabled: true, required_kinds: [commit]}, forbid_close_with_deferred_dependents: {enabled: true}}}",
    "gates": "{" + GATES + "}",
    "both": "{" + REASON + ", " + GATES + "}",
    "no bypass": "{allow_bypass: false, " + REASON + "}",
}
PAST = "--bypass-policy --bypass-reason 'the owner said so'"
CLOSES = f"""close zz-5|close zz-5 --reason done|close zz-4 zz-5 --reason done|close zz-5 --reason done {PAST}|close zz-4 --reason done {PAST}|close zz-4 zz-5 --reason done {PAST}
close zz-4 zz-5 --reason done {PAST} --json|close zz-5 --reason done {PAST} -q|close zz-5 nope-1 --reason done {PAST}|close zz-5 zz-3 --reason done {PAST}|close zz-5 zz-2 --reason done {PAST}
close zz-5 zz-2 --reason done {PAST} --json|close zz-5 zz-2 zz-3 nope-1 --reason done {PAST}|close zz-2 --reason done {PAST}|close zz-2 --reason done {PAST} --force|close zz-5 --reason done {PAST} --no-db
close zz-5 --reason done {PAST} --suggest-next|close zz-5 --reason done {PAST} --no-auto-flush|close zz-5 --reason 'long enough to pass the rule, commit:abc123' {PAST}
close zz-5 zz-2 --reason 'long enough to pass the rule, commit:abc123'|update zz-5 --status closed|update zz-5 --status in_progress + close zz-5 --reason done {PAST}
update zz-5 --status in_progress + close zz-5 --reason done""".replace("\n", "|").split("|")
PASS = "gate report zz-5 --gate ci_green --provider ci --status pass --to closed"
FAIL = "gate report zz-5 --gate ci_green --provider ci --status fail --to closed"
REPORTS = f"""{PASS} + close zz-5|{PASS} + {PASS} + close zz-5|{PASS} + {FAIL} + close zz-5|{FAIL} + {PASS} + close zz-5|{FAIL} + {PASS} --note again + gate list zz-5 --json
{PASS} + gate report zz-5 --gate ci_green --provider other --status fail --to closed + close zz-5|{PASS} + update zz-5 --status in_progress + update zz-5 --status open + close zz-5
{PASS} + update zz-5 --status in_progress + update zz-5 --status open + gate list zz-5 --json|{PASS} + update zz-5 --status in_progress + update zz-5 --status open + close zz-5 --json
{PASS} + update zz-5 --status in_progress + update zz-5 --status open + {PASS} + close zz-5|{PASS} + update zz-5 --status in_progress + close zz-5
{PASS} + update zz-5 --title Other + close zz-5|{PASS} + close zz-5 + reopen zz-5 + close zz-5|{PASS} + close zz-5 + reopen zz-5 + close zz-5 {PAST}
{PASS} + close zz-5 + reopen zz-5 + gate list zz-5|{FAIL} + close zz-5 {PAST}|{FAIL} + close zz-5 {PAST} --json|{PASS} + close zz-5 zz-4 {PAST}""".replace("\n", "|").split("|")
for name, policy in POLICY.items():
    head = f"--db {FAMILY}--put '.beads/policy.yaml={policy}' -- "
    for c in CLOSES:
        print(f"{head}{c} + show zz-5 --json")
    if name in ("gates", "both"):
        for c in REPORTS:
            print(head + c)
