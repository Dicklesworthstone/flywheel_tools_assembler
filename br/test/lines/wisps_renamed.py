"""wisps_renamed.py SEED COUNT: lines for pairs.py: imports with --rename-prefix (and some without) where the file has ephemeral issues, with the tracker's prefix and with others. br skips those, but gives them new ids first"""
import json, random, shlex, sys
R = random.Random(int(sys.argv[1]))
def issue():
    i = R.choice(["zz-9", "zz-wisp-9", "zz-foo-9", "ab-9", "ab-wisp-9", "zz-9.1", "zz-Foo", "ab-1", "zz-3.x", "zzz-4", "zz-wisp-ab.2"])
    d = {"id": i, "title": R.choice(["n", "Ninth", "First thing"]), "created_at": "2026-01-02T03:04:05Z", "updated_at": R.choice(["2026-01-02T03:04:05Z", "2025-01-01T00:00:00Z"])}
    if R.random() < .6: d["ephemeral"] = True
    if R.random() < .2: d.update(status="tombstone", deleted_at="2026-12-20T00:00:00Z")
    if R.random() < .2: d["external_ref"] = R.choice(["X-1", "zz-9", "ab-9"])
    if R.random() < .2: d["dependencies"] = [{"issue_id": i, "depends_on_id": R.choice(["zz-1", "ab-1", "zz-77"]), "type": "blocks", "created_at": "2025-03-01T11:00:00Z"}]
    if R.random() < .15: d["comments"] = [{"id": 7, "issue_id": i, "author": "ann", "text": "hi", "created_at": "2025-03-01T11:00:00Z"}]
    if R.random() < .2: d["source_repo"] = ""
    return d
for _ in range(int(sys.argv[2])):
    n = R.choice([1, 1, 2, 3]); got = {}
    while len(got) < n: d = issue(); got.setdefault(d["id"], d)
    db = R.random() < .7
    how = ("--db " if db else "") + " ".join(("--later-add " if db else "--add ") + shlex.quote(json.dumps(d)) for d in got.values())
    print(how, "-- sync --import-only", *[w for w in (R.choice(["", "", "--force", "--rebuild"]), R.choice(["--rename-prefix", "--rename-prefix", "--rename-prefix", ""]), R.choice(["", "--json"])) if w])
