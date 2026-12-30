#!/usr/bin/env python3
"""capacity_moves.py: lines for pairs.py: commands that move a status under a capacity policy: limits that warn and limits that refuse, for a status, a group, an
admission rule and each scope, with an exemption or without, for one issue and several, as text, JSON, TOON and on a terminal"""
ISSUE = '{{"id":"{}","title":"{}","status":"{}","priority":2,"issue_type":"{}","assignee":"{}","created_at":"2025-03-01T10:00:00Z","updated_at":"2025-03-01T10:00:00Z"{}}}'
CHILD = ',"dependencies":[{"issue_id":"zz-8","depends_on_id":"zz-7","type":"parent-child","created_at":"2025-03-01T10:00:00Z","created_by":"ann"}]'
FAMILY = "".join(f"--add '{ISSUE.format(*a)}' " for a in (
    ("zz-4", "Put off", "deferred", "bug", "ann", ""), ("zz-5", "A plain one", "open", "task", "ann", ""), ("zz-6", "Closed too", "closed", "task", "bob", ',"closed_at":"2025-03-02T10:00:00Z"'),
    ("zz-7", "An epic", "open", "epic", "", ""), ("zz-8", "Its child", "open", "task", "bob", CHILD)))
BOTH = "statuses: {deferred: {%s}, open: {%s}, closed: {%s}, in_progress: {%s}}"
POLICIES = {
    "warn": BOTH % (("soft: 1",) * 4),
    "refuse": BOTH % (("soft: 1, hard: 1",) * 4),
    "far": BOTH % (("soft: 90, hard: 100",) * 4),
    "group": "groups: {later: {statuses: [deferred, closed], soft: 2, hard: 4}, now: {statuses: [open, in_progress], soft: 3, hard: 90}}",
    "admission": "admission: [{name: calm, transitions: {from: [open, closed, deferred, in_progress], to: [deferred, open]}, require_below: {statuses: {open: 3}}}]",
    "assignee": "scopes: {assignee: {statuses: {deferred: {soft: 1, hard: 2}, open: {soft: 1}, in_progress: {soft: 1}}}}",
    "actor": "scopes: {actor: {statuses: {deferred: {soft: 1}, open: {soft: 1}}}, session: {statuses: {deferred: {soft: 1}}}, harness: {statuses: {open: {soft: 1, hard: 1}}}}",
    "subtree": "scopes: {subtree: {statuses: {deferred: {soft: 1}, open: {soft: 1}}}}",
    "leaf": "counting: {hierarchy: leaf_work}, " + BOTH % (("soft: 1",) * 4),
    "weighted": "counting: {hierarchy: weighted, weights: {default: 2, types: {epic: 5}, issues: {zz-5: 3}}}, " + BOTH % (("soft: 4, hard: 9",) * 4),
}
MOVES = """defer zz-5 | defer zz-5 zz-1 | defer zz-4 | defer zz-4 zz-5 zz-7 | defer zz-5 --until 2027-01-02 | defer nope-1 | defer zz-5 nope-1 | defer zz-6 | undefer zz-4 | undefer zz-4 zz-5 | undefer zz-5 | reopen zz-6 | reopen zz-6 zz-3 | reopen zz-6 zz-5 | reopen zz-5
close zz-5 | close zz-5 zz-1 | close zz-2 --suggest-next | update zz-5 --status deferred | update zz-5 zz-1 --status deferred | update zz-6 --status open | update zz-5 --claim | epic close-eligible"""
MORE = """defer zz-5 -q | undefer zz-4 -q | reopen zz-6 -q | close zz-5 -q | defer zz-5 --no-color | defer zz-5 --actor eve --session s1 | defer zz-5 --harness h1 | undefer zz-4 --harness h1 | defer zz-5 --no-db | undefer zz-4 --no-db | reopen zz-6 --no-db | close zz-5 --no-db
defer zz-5 --transition-comment why | reopen zz-6 --reason again | defer zz-5 + undefer zz-5 | defer zz-5 + defer zz-1 + undefer zz-1 zz-5 | close zz-5 + reopen zz-5 | defer zz-5 --robot | undefer zz-4 --robot | reopen zz-6 --robot"""
words = lambda text: [c.strip() for c in text.replace("\n", " | ").split(" | ")]
for name, policy in POLICIES.items():
    head = f"--db {FAMILY}--put '.beads/policy.yaml={{workflow: {{strict: true, statuses: [open, in_progress, blocked, deferred, closed], capacity: {{{policy}, exemptions: {{providers: [ops]}}}}}}}}'"
    for move in words(MOVES):
        print(f"{head} -- {move}")
        print(f"{head} -- {move} --json")
    if name in ("warn", "refuse", "actor"):
        for move in words(MORE):
            print(f"{head} -- {move}")
    if name in ("warn", "refuse", "group"):
        for move in words("defer zz-5 | defer zz-5 zz-1 | undefer zz-4 | undefer zz-4 zz-5 | reopen zz-6 | reopen zz-6 zz-3 | close zz-5 | close zz-5 zz-1 | update zz-5 --status deferred | update zz-5 --claim"):
            print(f"--tty 100 {head} -- {move}")
            print(f"--tty 60 {head} -- {move}")
            print(f"{head} --env BR_OUTPUT_FORMAT=toon -- {move}")
        for exempt, move in (("zz-5 --status deferred", "defer zz-5"), ("zz-4 --status open", "undefer zz-4"), ("zz-6 --status open", "reopen zz-6"), ("zz-5 --status closed", "close zz-5"), ("zz-5 --status open", "defer zz-5"), ("zz-5 --status deferred", "defer zz-5 zz-1")):
            print(f"{head} -- capacity exempt {exempt} --provider ops --reason because + {move} + capacity exemptions --json + undefer zz-5 + capacity exemptions --history --json")
# epics whose children are all closed; the rules for each move beside the limits for all; who acts; and several limits that one new issue reaches
EPICS = "".join(f"--add '{ISSUE.format(*a)}' " for a in (
    ("zz-a", "Done one", "open", "epic", "ann", ""), ("zz-b", "Done two", "in_progress", "epic", "", ""),
    ("zz-c", "Shut", "closed", "task", "", ',"closed_at":"2025-03-02T10:00:00Z"' + CHILD.replace("zz-8", "zz-c").replace("zz-7", "zz-a")),
    ("zz-d", "Shut, too", "closed", "task", "", ',"closed_at":"2025-03-02T10:00:00Z"' + CHILD.replace("zz-8", "zz-d").replace("zz-7", "zz-b"))))
SEVERAL = "statuses: {open: {soft: 1}, closed: {soft: 1}, deferred: {soft: 1}}, groups: {all: {statuses: [open, closed, deferred], soft: 1}, a_few: {statuses: [closed, open], soft: 2}}, scopes: {repository: {statuses: {open: {soft: 1}, closed: {soft: 1}}}, actor: {statuses: {open: {soft: 1}, closed: {soft: 1}}}, harness: {statuses: {closed: {soft: 1}, open: {soft: 1}}}, session: {statuses: {closed: {soft: 1}, deferred: {soft: 1}}}}"
RULES = {
    "gates": "gates: {'open -> closed': {require_all: [ci]}, 'closed -> open': {require_all: [ci]}, 'open -> deferred': {require_all: [ci]}, 'deferred -> open': {require_all: [ci]}}, ",
    "transitions": "transitions: {open: [in_progress], deferred: [closed], closed: [deferred], in_progress: [open]}, ",
    "fields": "required_fields: {'open -> closed': [transition_comment], 'closed -> open': [transition_comment], 'open -> deferred': [transition_comment]}, ",
    "none": "",
}
TIERS = ("", "close_policy: {attribution: {tier: capture}}, ", "close_policy: {attribution: {tier: 'off'}}, ")
STATUSES = "statuses: [open, in_progress, blocked, deferred, closed]"
def policy_line(capacity, rules="", more=""):
    return f"--put '.beads/policy.yaml={{{more}workflow: {{strict: true, {STATUSES}, {rules}capacity: {{{capacity}}}}}}}'".replace("'open -> ", "\"open -> ").replace("'closed -> ", "\"closed -> ").replace("'deferred -> ", "\"deferred -> ").replace("closed':", "closed\":").replace("open':", "open\":").replace("deferred':", "deferred\":").replace("'off'", "\"off\"")
for limits in (POLICIES["warn"], POLICIES["refuse"], POLICIES["far"], SEVERAL, POLICIES["weighted"], POLICIES["subtree"]):
    for place in ("--db", "--jsonl"):
        head = f"{place if place == '--db' else ''} {FAMILY}{EPICS}{policy_line(limits)}"
        for move in words("epic close-eligible | epic close-eligible --json | epic close-eligible -q | epic close-eligible --format toon | epic close-eligible --dry-run | epic close-eligible --transition-comment done | create New --parent zz-2 | create New --parent zz-2 --json | q New --parent zz-2 | create New --parent zz-2 --status deferred --json | create New --parent zz-2 --silent | create New --parent zz-2 -q | create New --parent zz-2 --format toon | create New --parent zz-2 --dry-run | create New --parent zz-7 --assignee ann --harness h1 --session s1 --json | create New --parent zz-7 --type epic --assignee bob | update zz-5 zz-7 --status closed --json"):
            print(f"{head} -- {move}{' --no-db' if place != '--db' else ''}")
    print(f"--tty 100 --db {FAMILY}{EPICS}{policy_line(limits)} -- epic close-eligible")
    print(f"--tty 60 --db {FAMILY}{EPICS}{policy_line(limits)} -- epic close-eligible")
    for move in words("create New --parent zz-2 | create New --parent zz-2 --silent | create New --parent zz-2 -q | q New --parent zz-2"):
        print(f"--tty 100 --db {FAMILY}{EPICS}{policy_line(limits)} -- {move}")
for rules in RULES.values():
    for tier in TIERS:
        for limits in (SEVERAL, POLICIES["refuse"]):
            head = f"--db {FAMILY}{policy_line(limits, rules, tier)}"
            for move in words("close zz-5 --harness h1 --session s1 | close zz-5 zz-1 --bypass-policy --bypass-reason hurry | close zz-5 --bypass-policy --bypass-reason hurry --json | close zz-5 zz-2 --harness h1 | defer zz-5 zz-1 | undefer zz-4 | reopen zz-6 zz-3 | update zz-5 --status closed --harness h1"):
                print(f"{head} -- {move}")
            print(f"{head} --env BR_SESSION=s9 --env BR_HARNESS=h9 -- close zz-5 --json + close zz-1 --json + defer zz-7 --json")
for size in (100, 60):
    for move in words("close zz-5 zz-2 | close zz-5 --suggest-next | close zz-1 --suggest-next | close zz-5 zz-1 --bypass-policy --bypass-reason hurry | reopen zz-6 zz-5 | reopen zz-6 --reason again | reopen zz-6 -q | defer zz-5 zz-4 | defer zz-5 -q | undefer zz-4 zz-5 | update zz-5 --status deferred -q | update zz-5 zz-1 --status closed | close zz-5 -q"):
        for rules in ("none", "fields"):
            print(f"--tty {size} --db {FAMILY}{policy_line(SEVERAL, RULES[rules], TIERS[1])} -- {move}")
