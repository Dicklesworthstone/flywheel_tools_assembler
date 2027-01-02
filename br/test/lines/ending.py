"""ending.py: lines for pairs.py: databases whose name doesn't end in .db, beside files that look like parts of theirs"""
for name in ("copy.sqlite", "copy", "a.b.c", ".hid", ".beads/other.sqlite3", "x.db.old"):
    stem = {"copy.sqlite": "copy", "copy": "copy", "a.b.c": "a.b", ".hid": ".hid", ".beads/other.sqlite3": ".beads/other", "x.db.old": "x.db"}[name]
    for cmd in ("doctor", "doctor --json", "doctor --quick", "info --json", "doctor health --json", "doctor --repair --dry-run", "doctor --repair-indexes", "list"):
        print(f"--db --br '--db {name} list' -- --db {name} {cmd}")
    for end in ("-wal", "-shm", "-journal"):
        for cmd in ("doctor --json", "doctor", "list --json", "doctor --repair --dry-run"):
            print(f"--db --br '--db {name} list' --put {stem}.db{end}=x -- --db {name} {cmd}")
