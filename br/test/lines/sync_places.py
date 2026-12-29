"""sync_places.py: the merging modes of sync, and init, where the database lies elsewhere, beside every state of the two files: syncplace.lines"""
ISSUE = '{"id":"zz-9","title":"Nine","status":"open","priority":2,"issue_type":"task","created_at":"2025-05-01T00:00:00Z","updated_at":"2025-05-01T00:00:00Z"}'
MODES = ["sync --merge", "sync --merge --force-db", "sync --merge --force-jsonl", "sync --merge --json", "sync --reconcile", "sync --reconcile --json", "sync --reconcile --dry-run", "sync --reconcile-additive --dry-run",
         "sync --reconcile-additive --dry-run --json", "sync --reconcile-additive --apply --expect-plan-sha256 00", "sync --import-only", "sync --import-only --rename-prefix", "sync --flush-only", "sync --flush-only --force", "sync --status", "sync --status --json", "sync",
         "sync --merge --no-db", "sync --reconcile --no-db", "init", "init --force", "init --json", "init --force --json", "init --prefix qq", "init --force --prefix qq --json"]
M = "--put '.beads/metadata.json={\"database\":\"%s\"}'"
PLACES = {"standard": "", "named": M % "x.db", "sub": M % "sub/x.db" + " --put .beads/sub/note=x", "up": M % "../x.db", "cache": "--env BEADS_CACHE_DIR=HERE/cache --put cache/note=x", "cache, relative": "--env BEADS_CACHE_DIR=cache --put cache/note=x",
          "cache and a name": "--env BEADS_CACHE_DIR=HERE/cache --put cache/note=x " + M % "x.db", "gone": M % "gone/x.db", "cache gone": "--env BEADS_CACHE_DIR=HERE/cache/deep"}
STATES = {"made": "--db", "made, changed": f"--db --later-add '{ISSUE}'", "import": "", "no file": "--no-jsonl"}
lines = []
for p, place in PLACES.items():
    for s, state in STATES.items():
        if "gone" in p and "--db" in state:
            continue
        lines += [" ".join(x for x in (state, place, "--", mode) if x) for mode in MODES]
print("\n".join(lines))
