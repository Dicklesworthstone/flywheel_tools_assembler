"""kept_copy.py: lines for pairs.py: states in which br first copies the database into .br_recovery and then names that copy in its error. pairs.py says so where only the port names it, and has made none"""
COMMANDS = ["doctor migrate-schema recover", "doctor migrate-schema recover --json", "list --json", "comments add zz-1 hi --json", "sync --flush-only", "count"]
STATES = ["--after --gone .beads/beads.db-wal", "--after --gone .beads/beads.db-wal --gone .beads/beads.db-shm", '--lost ""', '--lost "" --index old', '--lost "" --index none',
          '--lost "" --after --put .beads/beads.db-wal=01234567890123456789012345678901']
for state in STATES:
    for command in COMMANDS: print(f"--db {state} -- {command}")
