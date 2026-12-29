"""doubled_key.py: the table `config` holds a key twice, as SQL of another program leaves it. br makes the database anew for most commands, and for some it only
reads the last one. Lines for pairs.py"""
Q = "'\"'\"'"
ROW = "insert into config (key, value) values ('{}', '{}')"
DIRTY = "; insert into dirty_issues (issue_id, marked_at) values ('zz-1', '2025-03-01T10:00:00Z')"
STATES = {
    "another prefix": ROW.format("issue_prefix", "qq"),
    "the same prefix": "insert into config (key, value) select key, value from config where key='issue_prefix'",
    "another key": ROW.format("display.color", "false") + "; " + ROW.format("display.color", "true"),
    "an unknown key": ROW.format("team", "a") + "; " + ROW.format("team", "b") + "; " + ROW.format("team", "a"),
    "and a changed issue": ROW.format("team", "a") + "; " + ROW.format("team", "b") + DIRTY,
    "only once": ROW.format("team", "a"),
}
COMMANDS = """list --json|show zz-1|ready|blocked --json|stats --json|search thing|count|scheduler --json|coordination status|comments list zz-1|label list zz-1|audit log --json|audit summary|capacity show
info|info --json|where|where --json|config list|config list --json|config get issue_prefix|config get team|config get display.color --json|config path|config set team c|config set issue_prefix rr
config set other x --json|config delete team|config delete issue_prefix|config delete display.color|config schema --json|history list|doctor --json|agents|schema all --json|version|vcs-status
create New_one --parent zz-2 --json|update zz-1 --title X|close zz-1|comments add zz-1 hi|q Quick --parent zz-2|sync --status --json|sync --flush-only|sync --import-only|sync --merge|query list
query save mine --status open|list --no-db|list --no-auto-import|list --no-auto-import --no-auto-flush|update zz-1 --title X --no-auto-flush|update zz-1 --title X --no-auto-import""".replace("\n", "|").split("|")
for sql in STATES.values():
    for c in COMMANDS:
        print(f"--db --sql '{sql.replace(chr(39), Q)}' -- {c} + config list --json")
