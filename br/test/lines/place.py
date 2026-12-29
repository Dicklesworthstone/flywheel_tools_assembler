"""place.py: the commands that open the tracker for themselves, beside a database in all places and in odd states: place.lines"""
CMDS = ["audit record --kind note --issue-id zz-1", "audit label int-1 --label good", "audit log zz-1", "agents --check", "agents --add --force", "capacity show", "capacity exemptions", "epic status", "epic close-eligible",
        "epic close-eligible --dry-run", "gate list zz-1", "gate list zz-1 --json", "gate report zz-1 --gate g --status pass", "query list", "query save q1 --status open", "sync --flush-only", "sync --import-only",
        "sync --status", "epic close-eligible --no-db", "gate list zz-1 --no-db", "capacity exempt zz-1 --reason x"]
M = "--put '.beads/metadata.json={\"database\":\"%s\"}'"
PLACES = {"standard": "", "named": M % "x.db", "sub": M % "sub/x.db" + " --put .beads/sub/note=x", "up": M % "../x.db", "cache": "--env BEADS_CACHE_DIR=HERE/cache --put cache/note=x"}
STATES = {"made": "--db %s", "import": "%s", "empty": "--no-jsonl %s", "wal": "%s --put %s-wal=x", "zero": "%s --put %s="}
DB = {"standard": ".beads/beads.db", "named": ".beads/x.db", "sub": ".beads/sub/x.db", "up": "x.db", "cache": "cache/beads.db"}
lines = []
for p, setting in PLACES.items():
    for s, form in STATES.items():
        text = form % ((setting, DB[p]) if form.count("%s") == 2 else (setting,))
        lines += [f"{' '.join(text.split(' '))} -- {c}".strip() for c in CMDS]
lines = [" ".join(x.split()) if "'" not in x else x.replace("  ", " ") for x in lines]
print("\n".join(lines))
