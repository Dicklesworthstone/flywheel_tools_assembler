"""own.py: `show` and `comments list` with an id of another tracker while something is wrong with the line's own one (or with the other one): own.lines"""
import pathlib
import runpy

M = runpy.run_path(str(pathlib.Path(__file__).with_name("across.py")))
put, issue, ALL = M["put"], M["issue"], f"{M['ROUTES']} {M['E1']}"
MADE = "--br 'list --db e1/.beads/beads.db'"
NEW = put("e1/.beads/issues.jsonl", issue("ea-1", title="Newer", updated_at="2026-02-02T00:00:00Z"), issue("ea-7"))
STATES = {                                       # DB: the database's path in the tracker that is meant
    "sound": "",
    "no database at all": "--after --put DB=nothing",
    "bytes behind the name": "--after --put 'DB=SQLite format 3'",
    "empty": "--after --put DB=",
    "18": "--sql 'pragma user_version=18'",
    "3": "--sql 'pragma user_version=3'",
    "0": "--sql 'pragma user_version=0'",
    "20": "--sql 'pragma user_version=20'",
    "no table": "--sql 'drop table comments'",
    "no column": "--sql 'drop index if exists idx_issues_pinned; drop index if exists idx_issues_ready' --sql 'alter table issues drop column pinned'",
    "lost index": "--lost ''",
    "lost index, a change": "--lost 'update issues set title='\"'\"'Changed'\"'\"' where id='\"'\"'zz-1'\"'\"''",
    "unreadable": "--after --mode DB=000",
    "read only": "--after --mode DB=444",
    "a changed file": "--later 'First thing=>Other thing'",
    "a broken file": "--later-add '{\"id\":'",
    "a merge's marks": "--after --put '.beads/issues.jsonl=<<<<<<< HEAD\\n'",
    "no file": "--after --lostfile",
    "a locked one": "--after --held .beads/.write.lock",
    "bad config": "--after --put '.beads/config.yaml=a: [1\\n'",
    "bad metadata": "--after --put '.beads/metadata.json={'",
    "bad policy": "--after --put '.beads/policy.yaml=close_policy: 3\\n'",
}
WORDS = ["show ea-1", "show ea-1 zz-1", "show zz-1 ea-1", "comments list ea-1"]
FLAGS = ["", "--json", "--no-auto-import", "--no-auto-import --json", "--allow-stale", "--no-db", "--no-auto-flush"]
lines = []
for name, state in STATES.items():
    if "lostfile" in state:
        continue
    wait = " --lock-timeout 100" if "held" in state else ""
    own = state.replace("DB", ".beads/beads.db")
    for words in WORDS:
        for flags in FLAGS:
            lines.append(f"--db {ALL} {MADE} {own} -- {words} {flags}{wait}")
    after = own if "--after" in own else own + " --after"        # the other tracker's file is newer than its database
    for flags in ("", "--no-auto-import", "--json"):
        lines.append(f"--db {ALL} {MADE} {after} {NEW} -- show ea-1 {flags}{wait}")
        lines.append(f"--db {ALL} {MADE} {after} {NEW} -- show ea-7 {flags}{wait}")
    if "DB" in state:                            # the same in the other one
        for words in WORDS:
            for flags in ("", "--json", "--no-auto-import", "--no-db"):
                lines.append(f"--db {ALL} {MADE} {state.replace('DB', 'e1/.beads/beads.db')} -- {words} {flags}")
lines = [" ".join(l.split(" ")).strip() for l in lines]
print("\n".join(lines))
