#!/usr/bin/env python3
"""born.py BR PORT [JOBS]: the first database of a tracker, killed at each system call that changes something: `init` in an empty folder, `list` and `create` in a
fresh clone. Then br and the port have to go on with what is there. Linux, with strace. It ends with 1 if something is bad."""
import collections
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

br, port = map(os.path.abspath, sys.argv[1:3])
jobs = int(sys.argv[3]) if len(sys.argv) > 3 else 8
top = tempfile.TemporaryDirectory(prefix="born.")
T = top.name
CALLS = "pwrite64,write,fsync,fdatasync,rename,renameat,renameat2,unlink,unlinkat,ftruncate,chmod,fchmod,mkdir,mkdirat,openat,flock,link,linkat"
env = dict(os.environ, RUST_LOG="error")
def run(a, d, **k): return subprocess.run(a, cwd=d, env=dict(env, HOME=d), capture_output=True, text=True, timeout=90, **k)
base = tempfile.mkdtemp(prefix="bk.", dir=T)
run([br, "init", "--prefix", "zz"], base)
for i in "One", "Two", "Three": run([br, "create", i], base)
keep = [f for f in ("issues.jsonl", "metadata.json", "config.yaml", ".gitignore") if os.path.exists(base + "/.beads/" + f)]
def tree(kind):
    d = tempfile.mkdtemp(prefix="bk.", dir=T)
    if kind == "clone":
        os.mkdir(d + "/.beads")
        for f in keep: shutil.copy2(base + "/.beads/" + f, d + "/.beads/" + f)
    return d
def one(job):
    kind, words, call, n, then = job
    d = tree(kind)
    how = ["strace", "-f", "-o", "/dev/null", "-e", "trace=" + call, "-e", "inject=%s:signal=KILL:when=%d" % (call, n), port] + words
    run(how, d)
    bad = []; prog = {"br": br, "port": port}[then]
    if kind == "empty":
        r = run([prog, "init", "--prefix", "zz"], d)                          # it is there already, or it is made now
        if r.returncode and "already" not in (r.stdout + r.stderr).lower(): bad.append("init: %d %s" % (r.returncode, (r.stdout + r.stderr)[:200]))
    r = run([prog, "list", "--json", "--limit", "0"], d)
    try: got = json.loads(r.stdout); got = got.get("issues", got) if isinstance(got, dict) else got; titles = sorted(i["title"] for i in got)
    except Exception: titles = "%d %s" % (r.returncode, (r.stdout + r.stderr)[:200])
    want = ["One", "Three", "Two"] if kind == "clone" else []
    if titles not in (want, sorted(want + ["New"])): bad.append("list: %s" % (titles,))
    r = run([prog, "create", "After"], d)
    if r.returncode: bad.append("create: %d %s" % (r.returncode, (r.stdout + r.stderr)[:200]))
    other = port if then == "br" else br
    r = run([other, "list", "--json", "--limit", "0"], d)
    if '"After"' not in r.stdout: bad.append("the other's list: %d %s" % (r.returncode, (r.stdout + r.stderr)[:200]))
    r = run([br, "doctor", "--json"], d)
    try:
        for c in json.loads(r.stdout)["checks"]:
            if c["status"] == "error" or c["name"] == "db.namespace_identity" and c["status"] != "ok": bad.append("doctor: %s %s" % (c["name"], c.get("message")))
    except Exception: bad.append("doctor: %d %s" % (r.returncode, (r.stdout + r.stderr)[:200]))
    if not bad: shutil.rmtree(d)
    return job, bad
todo = []
for kind, words in (("clone", ["list"]), ("clone", ["create", "New"]), ("empty", ["init", "--prefix", "zz"])):
    d = tree(kind); t = d + ".trace"
    run(["strace", "-f", "-o", t, "-e", "trace=" + CALLS, port] + words, d)
    for call, n in collections.Counter(re.findall(r"^\d+ +([a-z0-9]+)\(", open(t).read(), re.M)).items():
        todo += [(kind, words, call, i, who) for i in range(1, n + 1) for who in ("br", "port")]
good = 0
with ThreadPoolExecutor(jobs) as ex:
    for job, bad in ex.map(one, todo):
        good += not bad
        for b in bad: print(job, b, flush=True)
print(len(todo), "times killed,", good, "good")
sys.exit(good < len(todo))
