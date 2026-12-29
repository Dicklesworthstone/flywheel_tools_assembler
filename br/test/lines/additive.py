"""additive.py: `sync --reconcile-additive` in many states, as lines for pairs.py: the plan alone, the plan as text, and what --apply leaves"""
import json

T = "2025-01-02T03:04:05Z"


def issue(i, **more):
    return json.dumps({"id": i, "title": f"T {i}", "status": "open", "priority": 2, "issue_type": "task", "created_at": T, "updated_at": T} | more, separators=(",", ":"))


LABELS = issue("zz-7", labels=["b", "a"])
COMMENTS = issue("zz-8", comments=[{"id": 3, "issue_id": "zz-8", "author": "bob", "text": "hi", "created_at": "2025-03-04T10:00:00Z"}])
LINK = issue("zz-9", dependencies=[{"issue_id": "zz-9", "depends_on_id": "zz-1", "type": "blocks", "created_at": "2025-03-01T11:00:00Z"}])
CHILD = issue("zz-1.4", dependencies=[{"issue_id": "zz-1.4", "depends_on_id": "zz-1", "type": "parent-child", "created_at": "2025-03-01T11:00:00Z"}])
CLOSED = issue("zz-5", status="closed", closed_at=T, close_reason="why")
TOMB = issue("zz-6", status="tombstone", deleted_at=T, deleted_by="ann", delete_reason="no")
WISP = issue("zz-4", ephemeral=True)
STATES = {
    "nothing": "",
    "one": f"--later-add '{issue('zz-4')}'",
    "labels": f"--later-add '{LABELS}'",
    "comments": f"--later-add '{COMMENTS}'",
    "link": f"--later-add '{LINK}'",
    "child": f"--later-add '{CHILD}'",
    "closed": f"--later-add '{CLOSED}'",
    "tomb": f"--later-add '{TOMB}'",
    "wisp": f"--later-add '{WISP}'",
    "all": " ".join(f"--later-add '{x}'" for x in (LABELS, COMMENTS, LINK, CHILD, CLOSED, TOMB)),
    "dangling": "--later-add '" + issue("zz-9", dependencies=[{"issue_id": "zz-9", "depends_on_id": "zz-77", "type": "related", "created_at": T}]) + "'",
    "foreign": f"--later-add '{issue('yy-1')}'",
    "closing": "--later '\"status\":\"open\"=>\"status\":\"closed\",\"closed_at\":\"2025-03-09T10:00:00Z\"'",
    "title": "--later 'First thing=>Other thing'",
    "priority": "--later '\"priority\":1=>\"priority\":0'",
    "older": "--later '2025-03-02T10:00:00Z=>2025-02-02T10:00:00Z'",
    "newer": "--later '2025-03-02T10:00:00Z=>2025-06-02T10:00:00Z'",
    "newer_title": "--later '2025-03-02T10:00:00Z=>2025-06-02T10:00:00Z' --later 'First thing=>Other thing'",
    "broken": "--later-add '{\"id\":'",
    "blank_title": "--later-add '" + issue("zz-9", title="") + "'",
    "twice": f"--later-add '{issue('zz-4')}' --later-add '{issue('zz-4')}'",
    "same_ref": "--later-add '" + issue("zz-4", external_ref="gh-1") + "' --later-add '" + issue("zz-5", external_ref="gh-1") + "'",
    "unknown_field": "--later-add '" + issue("zz-4", unknown_field=1) + "'",
    "unicode": "--later-add '" + issue("zz-4", title="Ä — 日本 \\u0001") + "'",
    "due": "--later-add '" + issue("zz-4", due_at="2025-05-05T05:05:05+02:00", defer_until="2025-06-05T05:05:05Z", estimated_minutes=90, assignee="ann", owner="bob", notes="n", design="d", acceptance_criteria="- [ ] a") + "'",
}
WORDS = ["sync --reconcile-additive --json", "sync --reconcile-additive", "sync --reconcile-additive --dry-run --json", "sync --reconcile-additive --apply --json + list --json",
         "sync --reconcile-additive --apply", "sync --reconcile-additive --json --no-db", "--db other.db sync --reconcile-additive --json"]
out = [f"--db {state} -- {words}".replace("  ", " ") for state in STATES.values() for words in WORDS]
for state in ("one", "all"):
    out += [f"{STATES[state]} -- {words}" for words in WORDS[:4]]
print("\n".join(out))
