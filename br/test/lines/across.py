"""across.py: `show` with ids of several trackers, as lines for pairs.py: single.lines (one foreign tracker) and across.lines (several)"""
import json

T = "2026-01-02T03:04:05Z"


def issue(i, **more):
    return json.dumps({"id": i, "title": f"T {i}", "status": "open", "priority": 2, "issue_type": "task", "created_at": T, "updated_at": T} | more, separators=(",", ":"))


def put(path, *lines):
    return "--put '" + path + "=" + "".join(l.replace("'", "’") + "\\n" for l in lines) + "'"


ROUTES = put(".beads/routes.jsonl", '{"prefix":"ea-","path":"e1"}', '{"prefix":"eb-","path":"e2"}', '{"prefix":"ec-","path":"nowhere"}', '{"prefix":"zz-","path":"."}')
E1 = put("e1/.beads/issues.jsonl", issue("ea-1", description="Text of one", labels=["b", "a"], comments=[{"id": 1, "issue_id": "ea-1", "author": "bob", "text": "hi", "created_at": T}]),
         issue("ea-2", dependencies=[{"issue_id": "ea-2", "depends_on_id": "ea-1", "type": "blocks", "created_at": T}]), issue("ea-2.1", issue_type="bug", status="closed", closed_at=T,
               dependencies=[{"issue_id": "ea-2.1", "depends_on_id": "ea-2", "type": "parent-child", "created_at": T}]), issue("ea-ab1"), issue("ea-ab2"))
E2 = put("e2/.beads/issues.jsonl", issue("eb-1", priority=0, issue_type="epic", assignee="ann"), issue("eb-2", agent_context="Mind the gap"),
         issue("eb-2.1", dependencies=[{"issue_id": "eb-2.1", "depends_on_id": "eb-2", "type": "parent-child", "created_at": T}]))
FORMS = ["", "--json", "--format toon", "--robot", "-q", "--no-db", "--no-db --json", "--no-wrap", "--format toon --stats", "--no-color", "--no-auto-import --json"]
CONFIGS = {
    "plain": "",
    "color": put("e1/.beads/config.yaml", "display.color: false"),
    "nodb": put("e1/.beads/config.yaml", "no-db: true"),
    "prefix": put("e1/.beads/config.yaml", "issue_prefix: ea"),
    "inherit": put("e2/.beads/config.yaml", "agent_context:", "  inherit: true") + " " + put(".beads/config.yaml", "agent_context:", "  inherit: true"),
    "bad_config": put("e1/.beads/config.yaml", "a: [1"),
    "bad_policy": put("e1/.beads/policy.yaml", "close_policy: 3"),
    "unknown_policy": put("e1/.beads/policy.yaml", "other: 3"),
    "local_unknown_policy": put(".beads/policy.yaml", "other: 3") + " " + put("e2/.beads/policy.yaml", "another: 3"),
    "no_autoimport": put("e1/.beads/config.yaml", "no-auto-import: true"),
    "metadata": put("e1/.beads/metadata.json", '{"database":"x.db","jsonl_export":"issues.jsonl"}'),
}
BROKEN = {
    "broken_line": put("e1/.beads/issues.jsonl", '{"id":'),
    "twice": put("e1/.beads/issues.jsonl", issue("ea-1"), issue("ea-1")),
    "no_file": put("e1/.beads/config.yaml", "issue_prefix: ea"),
    "empty": "--put 'e1/.beads/issues.jsonl='",
    "zero_db": E1 + " --put 'e1/.beads/beads.db='",
}
single, across = [], []
SINGLE_WORDS = ["ea-1", "ea-1 ea-2", "ea-2.1 ea-1 ea-2.1", "ea-9", "ea-ab"]
ACROSS_WORDS = ["zz-1 ea-1", "ea-1 zz-1", "ea-1 eb-1", "ea-1 zz-1 eb-2.1 zz-2 ea-2.1", "zz-1 ea-1 zz-1 ea-1", "zz-9 ea-1", "ea-1 zz-9", "ea-9 zz-9", "zz-9 ea-9", "zz-1 ea-ab", "1 ea-1", "zz-1 ea",
                "ec-1 zz-1", "zz-1 ec-1", "zz-3 eb-2 zz-2"]
for local in ("--db", ""):
    for form in FORMS:
        for i, words in enumerate(SINGLE_WORDS):
            if local or i < 2:
                single.append(f"{local} {ROUTES} {E1} {E2} -- show {words} {form}")
        for i, words in enumerate(ACROSS_WORDS):
            if local or i < 4:
                across.append(f"{local} {ROUTES} {E1} {E2} -- show {words} {form}")
    for name, extra in CONFIGS.items():
        for form in ("", "--json", "--no-db"):
            single.append(f"{local} {ROUTES} {E1} {E2} {extra} -- show ea-2.1 {form}")
            across.append(f"{local} {ROUTES} {E1} {E2} {extra} -- show ea-1 zz-1 eb-2.1 {form}")
            if local:
                across.append(f"{local} {ROUTES} {E1} {E2} {extra} -- show zz-1 ea-1 {form}")
    for name, extra in BROKEN.items():
        for form in ("", "--json", "--no-db"):
            single.append(f"{local} {ROUTES} {extra} {E2} -- show ea-1 {form}")
            across.append(f"{local} {ROUTES} {extra} {E2} -- show zz-1 ea-1 {form}")
            across.append(f"{local} {ROUTES} {extra} {E2} -- show ea-1 zz-1 {form}")
# a second time, when the foreign databases are there, and after the foreign file has changed
for form in ("", "--json"):
    single.append(f"--db {ROUTES} {E1} {E2} -- show ea-1 {form} + show ea-2 {form} + show ea-1 ea-2 {form}")
    across.append(f"--db {ROUTES} {E1} {E2} -- show ea-1 {form} + show zz-1 ea-2 eb-1 {form} + show ea-1 zz-2 {form} + list --json")
    across.append(f"--db {ROUTES} {E1} {E2} --later 'First thing=>Other thing' -- show ea-1 zz-1 {form} + show zz-1 eb-1 {form}")
    across.append(f"--db {ROUTES} {E1} {E2} --later-add '{issue('zz-8')}' -- show zz-8 ea-1 {form} + show zz-8 {form}")
    across.append(f"--db {ROUTES} {E1} {E2} --later-add '{{\"id\":' -- show ea-1 zz-1 {form}")
    across.append(f"--db {ROUTES} {E1} {E2} -- update zz-1 --title New + show ea-1 zz-1 {form} + show {form}")
squeeze = lambda lines: list(dict.fromkeys(" ".join(l.split(" ")) .strip().replace("  ", " ") for l in lines))
if __name__ == "__main__":
    print("\n".join(squeeze(single) + squeeze(across)))
