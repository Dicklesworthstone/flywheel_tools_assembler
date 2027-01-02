"""gate_places.py: lines for test/pairs.py: `gate list` and `agents` beside a database that br's engine can't open, or of another schema"""
import importlib.util, io, contextlib, pathlib, shlex, sys
s = importlib.util.spec_from_file_location("m", pathlib.Path(__file__).with_name("old_index_name.py")); m = importlib.util.module_from_spec(s); sys.argv = ["x"]
with contextlib.redirect_stdout(io.StringIO()): s.loader.exec_module(m)
G = ["gate list zz-1", "gate list zz-1 --json", "-q gate list zz-1", "gate list nix", "agents --update", "agents --add --force", "agents", "agents --add --json", "agents --remove --force", "agents --add --dry-run"]
P = ["", "--allow-stale ", "--no-auto-import ", "--no-auto-flush ", "--no-auto-import --no-auto-flush ", "--no-db ", "--no-auto-import --allow-stale ", "--lock-timeout 50 "]
for n, v in (("text", 4), ("slot", 4), ("gone", 9), (None, 20), (None, 9), (None, 18), (None, 0)):
    for p in P:
        for c in G: print(f"--db --sql {shlex.quote(('PRAGMA writable_schema=ON; ' + m.S[n] if n else '') + f' PRAGMA user_version={v}')} -- {p}{c}")
