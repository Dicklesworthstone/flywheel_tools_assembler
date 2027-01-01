"""plan_short.py: lines for pairs.py: doctor migrate-schema beside a database that is empty, a text or cut off, with and without what lies beside it"""
TEN = "0123456789"
SHORT = ["--put .beads/beads.db=", "--put .beads/beads.db=text", "--put .beads/beads.db=" + TEN * 13] + [f"--cut .beads/beads.db={n}" for n in (1, 99, 100, 4095, 4096, 8192)]
BESIDE = ["", " --put .beads/beads.db-wal=x", f" --put .beads/beads.db-wal={TEN * 3}01", f" --put .beads/beads.db-wal={TEN * 3}012", " --put .beads/beads.db-journal=", " --put .beads/beads.db-journal=x", " --put .beads/beads.db-shm=x",
          " --mode .beads/beads.db=000", " --mode .beads/beads.db=444"]
for short in SHORT:
    for beside in BESIDE: print(f"--db --after {short}{beside} -- doctor migrate-schema plan")
    for lost in ("", "update issues set title='z'"): print(f'--db --lost "{lost}" --after {short} -- doctor migrate-schema plan')
    for form in ("plan --json", "plan --no-db", "plan --quiet", "apply --plan-token x", "heal", "heal --dry-run", "heal --no-db", "apply --plan-token x --no-db"): print(f"--db --after {short} -- doctor migrate-schema {form}")
for text in ("", "text"):
    for form in ("plan", "plan --json", "apply --plan-token x"): print(f"--db --after --put x.db={text} -- --db x.db doctor migrate-schema {form}")
    print(f"--db --after --put x.db={text} --link y.db=x.db -- --db y.db doctor migrate-schema plan")
    print(f"--db --after --put x.db={text} --link .beads/beads.db=../x.db -- doctor migrate-schema plan")
