"""loose_locks.py: lines for pairs.py: the engine's two lock files and the database's other files with a mode that others can read, beside doctor in all its forms, on a whole and a damaged database.
A live repair of a damaged one keeps other files than br's: doctor_random.py LIVE=1 KNOWN=1 compares it"""
GIT = "--link bin/git=/usr/bin/git --env PATH=HERE/bin"
G, U = ".beads/beads.db-fsqlite-ns-gate", ".beads/beads.db-fsqlite-ns-use"
MODES = [f"--mode {G}=664 --mode {U}=664", f"--mode {G}=644", f"--mode {U}=660", "--mode .beads/beads.db=664", f"--mode .beads/beads.db=644 --mode {G}=644 --mode .beads/beads.db-wal-cert=644"]
for hurt in ("", "--hurt idx_events_type ", "--hurt issues:zero "):
    for m in MODES:
        for command in ("doctor --repair --dry-run", "doctor --repair --dry-run --json", "doctor --json", "doctor", "doctor --repair", "doctor --repair --json", "doctor --repair-indexes --dry-run"):
            if hurt and command in ("doctor --repair", "doctor --repair --json"): continue
            print(f"{GIT} --db {hurt}--after {m} -- {command}")
