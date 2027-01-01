"""dotted_names.py SEED COUNT: metadata.json or BEADS_JSONL names the export file through `.` and `..`: back into the folder, out of it, through a folder that isn't there, with a bad
end. With and without a database, a changed file, and one command. Lines for pairs.py.
What `br` does depends on the command: some open the file as it is spelled, some refuse the name, some never look, and some make the folder on their way"""
import json, random, shlex, sys
R = random.Random(int(sys.argv[1])); q = shlex.quote
def line(i, **more): return json.dumps({"id": i, "title": "other " + i, "created_at": "2026-01-02T03:04:05Z", "updated_at": "2026-01-02T03:04:05Z", **more})
# the name, and the files that can stand where it leads, seen from the folder of the tracker
NAMES = [("../.beads/issues.jsonl", [""]), ("../.beads/issues.jsonl", [""]), ("./issues.jsonl", [""]), ("../out/y.jsonl", ["out/y.jsonl", ""]), ("../.beads/y.jsonl", [".beads/y.jsonl", "", "out/y.jsonl"]), ("../y.jsonl", ["y.jsonl", ""]),
         ("./y.jsonl", [".beads/y.jsonl", ""]), (".//./y.jsonl", [".beads/y.jsonl", ""]), ("sub/./y.jsonl", [".beads/sub/y.jsonl", ""]), ("sub/../y.jsonl", ["", ".beads/y.jsonl"]), ("sub/../issues.jsonl", [""]), ("sub/../../y.jsonl", ["", "y.jsonl"]), ("../none/../.beads/issues.jsonl", [""]), ("../.beads/../.beads/issues.jsonl", [""]),
         ("../out/../y.jsonl", ["y.jsonl", "out/z.jsonl", ""]), ("../.beads/y.txt", [".beads/y.txt", ""]), ("../out/y.txt", ["out/y.txt", ""]), ("sub/y.jsonl", [".beads/sub/y.jsonl", ""]), ("../.beads/beads.jsonl", [".beads/beads.jsonl", ""])]
COMMANDS = ["config list", "config list --json", "config get issue_prefix", "config get prefix --json", "config path", "config set a.b c", "list --json", "list", "show zz-1", "show zz-1 --json", "ready --json", "stats", "count", "search thing", "where", "where --json",
            "info --json", "label list-all", "comments zz-1", "dep list zz-1", "doctor --json", "sync --status", "sync --status --json", "sync --flush-only", "sync --flush-only --force", "sync --import-only", "sync --import-only --force", "sync --merge",
            "sync --reconcile --dry-run", "sync --reconcile", "sync", "create New", "update zz-1 --title N", "close zz-1", "comments add zz-1 hi", "label add zz-1 l", "dep add zz-1 zz-3", "delete zz-3", "reopen zz-3", "history list", "blocked", "stale --days 0", "gate list", "audit log"]
for _ in range(int(sys.argv[2])):
    name, files = R.choice(NAMES); f = R.choice(files); o = []
    if R.random() < .6: o.append("--db")
    if R.random() < .25: o.append("--later " + q("First thing=>First of all"))
    o.append("--after")
    if R.random() < .2 and name.startswith("../") and o[0] != "--db": o.append("--env " + q("BEADS_JSONL=HERE/.beads/" + name))
    else: o.append("--put " + q(".beads/metadata.json=" + json.dumps({"database": "beads.db", "jsonl_export": name})))
    if f: o.append("--put " + q(f + "=" + "".join(line(i) + "\\n" for i in R.sample(["a-1", "a-9", "zz-1", "zz-9"], 2))))
    c = R.choice(COMMANDS)
    if R.random() < .12: c += " --no-db"
    if R.random() < .06: c += R.choice([" --no-auto-import", " --allow-stale", " --no-auto-flush"])
    if c.startswith("sync") and R.random() < .2: c += " --allow-external-jsonl"
    print(" ".join(o), "--", c)
