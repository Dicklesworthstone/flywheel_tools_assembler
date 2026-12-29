"""cache.py: every kind of command with BEADS_CACHE_DIR in all shapes; and commands without an id behind one that touched an issue: cache.lines"""
W = ["create new", "q new", "update zz-1 --title x", "close zz-1", "close zz-1 --force", "reopen zz-1", "defer zz-1 --until 2030-01-01", "undefer zz-1", "delete zz-1", "delete zz-1 --force", "dep add zz-3 zz-1", "dep remove zz-2 zz-1",
     "label add zz-1 a", "label remove zz-1 a", "label rename a b", "comments add zz-1 hello", "epic close-eligible", "gate report zz-1 --gate g --status pass", "query save q --status open", "audit record --kind note",
     "config set a b", "config delete a", "capacity exempt zz-1 --reason x", "sync --flush-only", "sync --import-only", "sync --merge", "sync --reconcile", "sync --reconcile --dry-run", "sync --status", "init", "doctor", "where", "info",
     "history list", "orphans --fix", "agents --check"]
PLACES = {"there": "--env BEADS_CACHE_DIR=HERE/cache --put cache/note=x", "there, from the database": "--db --env BEADS_CACHE_DIR=HERE/cache --put cache/note=x", "missing": "--env BEADS_CACHE_DIR=HERE/cache/deep",
          "relative": "--env BEADS_CACHE_DIR=cache --put cache/note=x", "a slash": "--db --env BEADS_CACHE_DIR=HERE/cache/ --put cache/note=x", "empty": "--db --env BEADS_CACHE_DIR=", "blank": "--env BEADS_CACHE_DIR=' '",
          "metadata names a path": "--env BEADS_CACHE_DIR=HERE/none/deep --put sub/note=x --put '.beads/metadata.json={\"database\":\"sub/x.db\"}'",
          "--db beside it": "--env BEADS_CACHE_DIR=HERE/none/deep --db"}
T = ["show", "update --title y", "close", "reopen", "show --json", "close --json", "update --title y --json", "update --title y --actor bob", "close --actor bob"]
lines = [f"{s} -- {w}" for s in PLACES.values() for w in W]
for s in PLACES.values():
    lines += [f"{s} -- update zz-1 --title x + {t}" for t in T] + [f"{s} -- update zz-1 --title x + delete zz-1 --force + show", f"{s} -- update zz-1 --title x + delete zz-3 --force + show"]
for text in ("zz-1", "zz-1\\nann", " zz-1 \\r\\n ann \\r\\n", "\\nzz-1", "zz-1\\n\\nann", "", "nope", "zz-1\\n" + "a" * 4090, "zz-1\\n" + "a" * 4092):
    for t in T:
        lines.append(f"--db --put '.beads/last-touched={text}' -- {t}")
print("\n".join(lines))
