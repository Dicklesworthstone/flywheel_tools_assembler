"""folder_db.py: lines for pairs.py: a folder behind --db, for commands that read, write or only look, also with --no-db and without the two automatic steps"""
COMMANDS = """list|show zz-1|ready|blocked|search o|stats|count|graph --all|lint|stale|orphans|changelog|version|create New --dry-run|update zz-1 --title New|close zz-1|reopen zz-1|delete zz-1 --force|defer zz-1|undefer zz-1
label add zz-1 red|label list zz-1|label list-all|dep add zz-3 zz-1|dep list zz-1|dep cycles|dep tree zz-1|comments add zz-1 hi|comments list zz-1|epic status|epic close-eligible|query list|query save x --status open|history list|audit record --kind note|audit log zz-1
scheduler|schema issue|where|info|info --json|config list|config get a.b|config set a.b=1|config path|sync --status|sync --flush-only|sync --import-only|sync --merge|gate list zz-1|capacity exemptions|agents --check|doctor|doctor --repair""".replace("\n", "|").split("|")
for command in COMMANDS:
    for after in ("", " --no-db", " --no-auto-import --no-auto-flush"): print(f"--db --mode o=755 -- --db o {command}{after}")
for command in ("list", "create New --silent", "sync --flush-only", "config set a.b=1", "where"):
    for folder in (".", "o/.beads"):
        for after in ("", " --no-db"): print(f"--db --mode {folder if folder != '.' else 'o'}=755 -- --db {folder} {command}{after}")
