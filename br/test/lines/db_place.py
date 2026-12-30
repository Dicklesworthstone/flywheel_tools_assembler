#!/usr/bin/env python3
"""db_place.py: lines for pairs.py: something odd where the database should be: the path given with --db, beads.db itself, or the one of another tracker
that an id leads to. With every mode of `sync`, the reads that may not repair anything, and ids that lead elsewhere"""
ZERO = "0" * 64
COMMANDS = f"""sync --reconcile-additive | sync --reconcile-additive --json | sync --reconcile-additive --dry-run | sync --reconcile-additive --apply
sync --reconcile-additive --apply --expect-plan-sha256 {ZERO} | sync --reconcile-additive --apply --expect-plan-sha256 abc | sync --reconcile-additive --no-db
sync --reconcile-additive --resolve-source-id zz-1=zz-2 | sync --migrate-source-repo-path | sync --migrate-source-repo-path --apply --expect-plan-sha256 {ZERO}
sync --migrate-source-repo-path --no-db | sync --import-only | sync --import-only --force | sync --import-only --rename-prefix
sync --import-only --rename-prefix --rebuild | sync --import-only --rebuild | sync --import-only --skip-invalid-records | sync --import-only --no-db
sync --reconcile --dry-run | sync --reconcile | sync --merge | sync --merge --force-db | sync --merge --no-db | sync --status | sync --witness | sync --flush-only
sync --flush-only --force | sync | list | show zz-1 | ready | stats | create X --parent zz-2 | update zz-1 --title Y | close zz-1 | list --no-db
update zz-1 --title Y --no-db | where | info | config list | doctor --quick | history list | dep cycles"""
READS = """where | update zz-1 --title Q | sync --witness | sync --status | stats | stale | show zz-9 | show zz-1 | search First | scheduler | ready | query list | orphans
list | lint | label list zz-1 | info | history list | graph --all | epic status | dep tree zz-1 | dep list zz-1 | dep cycles | create Q --parent zz-2 | count
coordination status | config list | config get issue_prefix | comments list zz-1 | close zz-1 | changelog | blocked"""
ABROAD = """show ea-1 | show ea-1 --json | show ea-1 --no-db | show ea-1 zz-1 | show zz-1 ea-1 | show eb-1 ea-1 | show zz-1 | show ea-9 | show ea-1 --allow-stale
show ea-1 --no-auto-import --no-auto-flush | comments ea-1 | comments list ea-1 | comments list ea-1 --no-db | comments add ea-1 hey | update ea-1 --title Y
close ea-1 | reopen ea-1 | label list ea-1 | dep list ea-1"""
words = lambda text: [c.strip() for c in text.replace("\n", " | ").split(" | ")]
row = lambda i: '{"id":"%s","title":"Far %s","status":"open","priority":2,"issue_type":"task","created_at":"2026-01-02T03:04:05Z","updated_at":"2026-01-02T03:04:05Z"}\\n' % (i, i)
ROUTES = "--put '.beads/routes.jsonl=%s' --put 'e1/.beads/issues.jsonl=%s' --put 'e2/.beads/issues.jsonl=%s'" % (
    "".join('{"prefix":"%s","path":"%s"}\\n' % p for p in (("ea-", "e1"), ("eb-", "e2"), ("zz-", "."))), row("ea-1"), row("eb-1"))
# given with --db: a link to the database, a folder, a link to nowhere, no database at all, a link to a file that isn't there, a link beside the tracker
GIVEN = {"LL": "--db --link .beads/l.db=beads.db", "LF": "--db --put .beads/l.db/x.txt=x", "LD": "--db --link .beads/l.db=/nowhere/x.db", "LG": "--db --put .beads/l.db=garbage",
         "LN": "--db --link .beads/l.db=n.db", "LJ": "--link .beads/l.db=n.db", "LO": "--db --link l.db=.beads/beads.db"}
OWN = {"DD": "--link .beads/beads.db=/nowhere/x.db", "DF": "--put .beads/beads.db/x.txt=x", "GA": "--put .beads/beads.db=garbage", "ZE": "--put .beads/beads.db=", "OK": "--db", "FR": ""}
# the tracker that the command begins in, and the one that the id leads to
HERE = ["--db", "", "--put .beads/beads.db/x.txt=x", "--link .beads/beads.db=/nowhere/x.db", "--put .beads/beads.db=garbage", "--no-jsonl --put .beads/issues.jsonl/x.txt=x",
        "--db --gone .beads/beads.db-shm", "--put .beads/beads.db-wal=x", "--db --put .beads/beads.db-wal=short", "--db --sql 'PRAGMA user_version=18'",
        "--db --sql 'PRAGMA user_version=99'", "--db --mode .beads/.write.lock=444", "--put .beads/.write.lock/x=y"]
THERE = ["", "--put e1/.beads/beads.db/x.txt=x", "--link e1/.beads/beads.db=/nowhere/x.db", "--put e1/.beads/beads.db= --mode e1/.beads/beads.db=000", "--put e1/.beads/beads.db=garbage",
         "--gone e1/.beads/issues.jsonl --put e1/.beads/issues.jsonl/x.txt=x"]
for name, state in {**GIVEN, **OWN}.items():
    print(f"@{name} {state}".strip())
for name in {**GIVEN, **OWN}:
    given = f"--db {'l.db' if name == 'LO' else '.beads/l.db'} " if name in GIVEN else ""
    for command in words(COMMANDS):
        print(f"@{name} -- {given}{command}")
for state in ("--link .beads/beads.db=/nowhere/x.db", "--db --after --gone .beads/beads.db --link .beads/beads.db=../x.db", "--put .beads/beads.db/x=y", "--put .beads/beads.db=garbage",
              "--put .beads/beads.db=", "--link .beads/beads.db=n.db --env BR_DISABLE_READ_ONLY_FAST_OPEN=1"):
    for command in words(READS):
        print(f"{state} -- {command} --no-auto-import --no-auto-flush")
for n, here in enumerate(HERE):
    for there in THERE[:6 if n < 3 else 1]:
        for command in words(ABROAD):
            print(f"{here} {ROUTES} {there}".strip().replace("  ", " ") + f" -- {command}")
