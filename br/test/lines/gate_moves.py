"""gate_moves.py: moves that need reported gate results: by name, by the number of reviewers, by label and priority, with results that fail, repeat or are
from an earlier time in the same status, for every command that moves a status. Lines for pairs.py"""
ISSUE = '{{"id":"{}","title":"{}","status":"{}","priority":{},"issue_type":"{}","labels":[{}],"created_at":"2025-03-01T10:00:00Z","updated_at":"2025-03-01T10:00:00Z"{}}}'
CHILD = ',"dependencies":[{"issue_id":"zz-8","depends_on_id":"zz-7","type":"parent-child","created_at":"2025-03-01T10:00:00Z","created_by":"ann"}],"closed_at":"2025-03-02T10:00:00Z"'
FAMILY = "".join(f"--add '{ISSUE.format(*a)}' " for a in (
    ("zz-4", "Labelled", "open", 0, "bug", '"security","Core"', ""),
    ("zz-5", "A plain one", "open", 2, "task", "", ""),
    ("zz-7", "An epic", "open", 2, "epic", "", ""),
    ("zz-8", "Its child", "closed", 2, "task", "", CHILD)))
WORKFLOW = {
    "named": '"open -> closed": {require_all: [ci_green, Review]}',
    "reviewers": '"open -> closed": {require_all: [min_reviewers: 2]}',
    "mixed": '"open -> closed": {require_all: [ci_green, min_reviewers: 1], require_if: [{label: security, gate: audit}, {priority: [0, 1], gate: {min_reviewers: 2}}]}',
    "others": '"open -> in_progress": {require_all: [ready]}, "open -> deferred": {require_all: [ready]}, "closed -> open": {require_all: [ready]}, "deferred -> open": {require_all: [ready]}',
}
PAST = "--bypass-policy --bypass-reason 'the owner said so'"


def says(gate, provider, status="pass", to="closed", of="zz-5"):
    return f"gate report {of} --gate {gate} --provider {provider} --status {status} --to {to}"


AWAY = "update zz-5 --status in_progress + update zz-5 --status open"
CI, RE = says("ci_green", "ci"), says("review", "ann")
ENDS = ["close zz-5", "close zz-5 --json", f"close zz-5 {PAST}", f"close zz-5 {PAST} --json", "update zz-5 --status closed", "update zz-5 --status closed --json"]
STEPS = {
    "named": [(CI,), (CI, RE), (CI, says("REVIEW", "Ann")), (CI, says("review", "ann", "fail")), (says("ci_green", "a", "fail"), says("ci_green", "B", "fail"), says("ci_green", "c", "fail")),
              (CI, says("ci_green", "CI", "fail"), RE), (says("ci_green", "ci", "fail"), CI, RE), (CI, RE, AWAY), (CI, RE, AWAY, CI, RE, AWAY), (CI, RE, AWAY, CI), (CI, AWAY, RE, AWAY, RE),
              (CI, RE, AWAY, CI, RE), (CI, says("review", "ann", "fail"), says("review", "bob"))],
    "reviewers": [(says("min_reviewers", "reviewer:ann"),), (says("min_reviewers", "reviewer:ann"), says("min_reviewers", "reviewer-bob")), (says("min_reviewers", "ann"), says("min_reviewers", "bob")),
                  (says("min_reviewers", "reviewer:ann"), says("min_reviewers", "Reviewer:Ann")), (says("min_reviewers", "reviewer:zed"), says("min_reviewers", "reviewer:bob", "fail"), says("min_reviewers", "reviewer")),
                  (says("min_reviewers", "reviewer:ann"), says("min_reviewers", "reviewer-bob"), AWAY), (says("min_reviewers", "reviewer:ann"), AWAY, says("min_reviewers", "reviewer-bob"))],
    "mixed": [(CI,), (CI, says("min_reviewers", "reviewer:ann")), (says("min_reviewers", "reviewer:ann"),), (CI, says("min_reviewers", "reviewer:ann"), AWAY)],
}
for name, all_steps in STEPS.items():
    head = f"--db {FAMILY}--put '.beads/policy.yaml={{workflow: {{strict: true, gates: {{{WORKFLOW[name]}}}}}}}' -- "
    for end in ENDS:
        print(head + end)
        for steps in all_steps:
            print(head + " + ".join(steps) + " + " + end)
    if name == "mixed":
        for steps in ((), (CI,), ("security", "reviewer:a", "reviewer:b"), (CI, "audit", "reviewer:a"), (CI, "audit", "reviewer:a", "reviewer:b")):
            put = [s.replace("zz-5", "zz-4") if s.startswith("gate") else says("audit", "sec", of="zz-4") if s in ("audit", "security") else says("min_reviewers", s, of="zz-4") for s in steps]
            for end in ENDS:
                print(head + " + ".join([*put, end.replace("zz-5", "zz-4")]))
    if name == "named":
        for steps in all_steps[:3]:
            print(head + " + ".join([s.replace("zz-5", "zz-7") for s in steps] + ["epic close-eligible"]))
            print(head + " + ".join([s.replace("zz-5", "zz-7") for s in steps] + ["epic close-eligible --json"]))
            print(head + " + ".join([*steps, "gate list zz-5"]))
            print(head + " + ".join([*steps, "gate list zz-5 --json", "close zz-5 --suggest-next", "gate list zz-5 --json"]))
            print(head + " + ".join([*steps, "close zz-5 zz-4"]))
            print(head + " + ".join([*steps, f"close zz-5 zz-4 {PAST}"]))
            print(head + " + ".join([*steps, f"close zz-5 zz-5 {PAST}"]))
            print(head + " + ".join([*steps, "close zz-5 --no-db"]))
            print(head + " + ".join([*steps, f"close zz-5 --no-db {PAST}"]))
head = f"--db {FAMILY}--put '.beads/policy.yaml={{workflow: {{strict: true, gates: {{{WORKFLOW['others']}}}}}}}' -- "
for before, to, ends in (((), "in_progress", ("update zz-5 --status in_progress", "update zz-5 --claim", "update zz-5 --claim --json", "update zz-5 zz-4 --status in_progress")),
                         ((), "deferred", ("defer zz-5", "defer zz-5 --json", "update zz-5 --status deferred", "defer zz-5 zz-4")),
                         (("close zz-5",), "open", ("reopen zz-5", "reopen zz-5 --json", "update zz-5 --status open")),
                         (("gate report zz-5 --gate ready --provider ci --status pass --to deferred", "defer zz-5"), "open", ("undefer zz-5", "undefer zz-5 --json", "update zz-5 --status open"))):
    for end in ends:
        for steps in ((), (says("ready", "ci", to=to),), (says("ready", "ci", "fail", to),), (says("ready", "ci", to=to), says("ready", "ci", "fail", to))):
            print(head + " + ".join([*before, *steps, end]))
