"""jsonl_names.py: where issues.jsonl has another place or name, how each message spells it: lines for pairs.py"""
T = "2026-01-02T03:04:05Z"
OK = '{"id":"zz-1","title":"A","status":"open","priority":2,"issue_type":"task","created_at":"%s","updated_at":"%s"}\\n' % (T, T)
TEXTS = [None, OK, OK + "{\\n", "<<<<<<< a\\n" + OK, OK + OK, OK + '{"title":"x"}\\n']
PLACES = [
    ("--db --after --mode other=755", "--db other/x.db ", "other/issues.jsonl"),
    ("--db --after --mode other=755", "--db ./other/../other/x.db ", "other/issues.jsonl"),
    ("--db --after --mode .beads/sub=755 --put '.beads/metadata.json={\"jsonl_export\":\"sub/x.jsonl\"}'", "", ".beads/sub/x.jsonl"),
    ("--db --after --mode .beads/sub=755 --put '.beads/metadata.json={\"jsonl_export\":\"sub/../y.jsonl\"}'", "", ".beads/y.jsonl"),
    ("--db --after --put '.beads/metadata.json={\"jsonl_export\":\"y.jsonl\"}'", "", ".beads/y.jsonl"),
    ("--db --after --put '.beads/metadata.json={\"jsonl_export\":\"/nonexistent/y.jsonl\"}'", "", ".beads/issues.jsonl"),
    ("--db --after --mode .beads/deep=755 --link .beads/sub=deep --put '.beads/metadata.json={\"jsonl_export\":\"sub/x.jsonl\"}'", "", ".beads/deep/x.jsonl"),
    ("--db --after --mode real=755 --link other=real", "--db other/x.db ", "real/issues.jsonl"),
    ("--db --after --env BEADS_JSONL=.beads/y.jsonl", "", ".beads/y.jsonl"),
    ("--db --after --env BEADS_JSONL=HERE/y.jsonl", "", ".beads/y.jsonl"),
    ("--db --after --env BEADS_JSONL=./.beads/y.jsonl", "", ".beads/y.jsonl"),
]
COMMANDS = ["sync --import-only", "sync --import-only --json", "list", "show zz-1 --no-db", "sync --merge", "sync --status", "query run x", "update zz-1 --title b", "doctor", "where", "config list", "vcs-status", "history list"]

for put, words, file in PLACES:
    for text in TEXTS:
        for command in COMMANDS:
            print(put + (f" --put '{file}={text}'" if text is not None else "") + f" -- {words}{command}")
