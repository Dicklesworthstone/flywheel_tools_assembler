#!/usr/bin/env python3
"""modes.py BR PORT: which files an ordinary command leaves, of which kind and mode, br against the port, for the umasks 022, 002 and 077.
Left out: what the engine alone keeps (`-wal-cert`, what is in .br_recovery), see README. JOBS from the environment."""
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

br, port = map(os.path.abspath, sys.argv[1:3])
top = tempfile.TemporaryDirectory(prefix="modes.")
T = top.name
STAMP = re.compile(r"(\d+[.-])?20\d{6}_\d{6}_\d{9}|20\d{6}T\d{6}Z__[0-9a-f]{6}\b|\b\d{6,}\b|(?<=lock-|ners-|rite-)[0-9a-f]{24}")
HAVE = [["init", "--prefix", "zz"], "ISSUES", ["update", "zz-2", "--title", "Other"]]      # the second is one that br has written
SETS = {"empty": [], "init": [["init", "--prefix", "zz"]], "clone": HAVE + ["CLONE"], "used": HAVE, "tight": HAVE + ["TIGHT"], "nolog": HAVE + ["NOLOG"], "wide": HAVE + ["WIDE"]}
ROW = '{"id":"zz-%d","title":"Thing %d","status":"open","priority":2,"issue_type":"task","created_at":"2025-01-0%dT00:00:00Z","updated_at":"2025-01-0%dT00:00:00Z"}\n'
CMDS = [["init", "--prefix", "zz"], ["init", "--force"], ["list"], ["create", "New"], ["close", "zz-1"], ["sync", "--flush-only"], ["sync", "--import-only"], ["sync", "--merge"], ["sync", "--rebuild"],
        ["sync", "--flush-only", "--force"], ["config", "set", "a.b", "c"], ["config", "delete", "issue_prefix"], ["doctor"], ["doctor", "--repair"], ["doctor", "--repair-indexes"], ["audit", "record", "--kind", "llm_call"],
        ["audit", "label", "x", "--label", "good"], ["history", "list"], ["history", "restore", "issues.jsonl"], ["agents", "--add", "--force"], ["comments", "add", "zz-1", "hi"], ["delete", "zz-1"],
        ["update", "zz-1", "-s", "in_progress"], ["label", "add", "zz-1", "x"], ["dep", "add", "zz-1", "zz-2"], ["q", "Quick"], ["query", "save", "qq", "--status", "open"], ["orphans", "--fix"], ["defer", "zz-1", "--until", "+1d"], ["export"], ["stats"], ["ready"]]
def one(job):
    mask, name, cmd = job; seen = []
    for prog in (br, port):
        d = tempfile.mkdtemp(prefix="mod.", dir=T); os.chmod(d, 0o755)
        def run(p, a): return subprocess.run(["sh", "-c", 'umask "$1"; shift; exec "$@"', "sh", mask, p] + a, cwd=d, env=dict(os.environ, HOME=d, RUST_LOG="error"), capture_output=True, timeout=100)
        for a in SETS[name]:
            b = d + "/.beads"
            if a == "ISSUES":
                with open(b + "/issues.jsonl", "w") as f: f.write("".join(ROW % (k, k, k, k) for k in (1, 2, 3)))
                continue
            if a == "CLONE":
                os.rename(b, d + "/old"); os.mkdir(b, 0o755)
                for f in ("issues.jsonl", "metadata.json", "config.yaml", ".gitignore"): shutil.copyfile(d + "/old/" + f, b + "/" + f); os.chmod(b + "/" + f, 0o644)
                continue
            if a == "NOLOG":
                for f in os.listdir(b):
                    if f.startswith("beads.db-"): os.rename(b + "/" + f, d + "/" + f)
                os.chmod(b + "/beads.db", 0o600); continue
            if a in ("TIGHT", "WIDE"):
                for f in os.listdir(b):
                    if os.path.isfile(b + "/" + f) and not "ns-" in f and not f.endswith(".lock"): os.chmod(b + "/" + f, 0o600 if a == "TIGHT" else 0o666)
                continue
            got = run(br, a); assert got.returncode == 0, (a, got.stderr)
        r = run(prog, cmd); left = {}
        for top, ds, fs in os.walk(d):
            if "/old" in top or ".br_recovery/" in top + "/": continue
            for f in ds + fs:
                p = os.path.join(top, f); s = os.lstat(p)
                left[STAMP.sub("N", os.path.relpath(p, d))] = "%s %o %d" % (stat.filemode(s.st_mode)[0], s.st_mode & 0o7777, s.st_nlink if stat.S_ISREG(s.st_mode) else 0)
        seen.append((r.returncode, left))
    out = []
    if seen[0][0] != seen[1][0]: out.append("status %d %d %s" % (seen[0][0], seen[1][0], ""))
    for f in sorted(set(seen[0][1]) | set(seen[1][1])):
        a, b = seen[0][1].get(f), seen[1][1].get(f)
        if a != b and "cert" not in f: out.append("%s: %s | %s" % (f, a, b))
    return job, out
jobs = [(m, n, c) for m in ("022", "002", "077") for n in SETS for c in CMDS]
all_, same = {}, 0
with ThreadPoolExecutor(int(os.environ.get("JOBS", "12"))) as ex:
    for (m, n, c), out in ex.map(one, jobs):
        same += not out
        for o in out: all_.setdefault(o, []).append("%s %s %s" % (m, n, " ".join(c)))
print(len(jobs), "asked,", same, "same")
for o, w in sorted(all_.items(), key=lambda x: -len(x[1])): print(len(w), o, "::", "; ".join(w[:4]))
