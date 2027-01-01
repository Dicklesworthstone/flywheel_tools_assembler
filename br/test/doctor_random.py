"""doctor_random.py BR PORT FROM TO [EACH] [FORM,FORM..]: random trackers number FROM..TO-1. In each, EACH times (24), the root page of a random tree is damaged in place, and br and the
port say what `doctor` makes of it, one after the other in the same folder. No sqlite3 in PATH. Prints each difference, what isn't ported by tree, and the totals.
env: KINDS=ff,zero,7f,gone,whole (the page's first byte; a page of zeros; a table that isn't there; no damage) TREES=name,name.. JOBS SECS (nothing new begins after so many seconds) TOP (a folder for the trackers)
DIRTY=0 (no issue waits to be written) or 1, OUTSIDE=0 (issues.jsonl as br left it), ODDROWS=1 (rows that belong to nobody), PENDING=1 (an interrupted merge), SUSPECT=1 (odd reasons for closing), STRICT=1 (a policy), LOOSE=0 or 1 (the engine's two lock files with a mode that it refuses; else in every eighth tracker)
AWAY=1 (the database is copy.db in the tracker's parent folder, in every second tracker with an issues.jsonl beside it, and each form begins with --db copy.db)
LIVE=1 (compares what a repair leaves in the database, too), ROWIDS=1 (and the rows' numbers), KNOWN=1 (counts an answer that differs only in the files that a repair kept as the same), GAPS=1, MANY=lines of each difference"""
import collections, concurrent.futures, difflib, hashlib, json, os, pathlib, random, re, shutil, sqlite3, subprocess, sys, tempfile, time

BR, PORT = sys.argv[1:3]
FROM, TO = int(sys.argv[3]), int(sys.argv[4])
EACH = int(sys.argv[5]) if len(sys.argv) > 5 else 24
FORMS = sys.argv[6].split(",") if len(sys.argv) > 6 else ["doctor --json", "doctor", "doctor --quick --json", "doctor --no-db --json"]
KINDS = os.environ.get("KINDS", "ff,zero,ff,zero,01,7f,06").split(",")
TREES = [t for t in os.environ.get("TREES", "").split(",") if t]
TOP = pathlib.Path(os.environ.get("TOP") or tempfile.gettempdir())
SIDE = re.compile(r"fsqlite|-wal$|-shm$|-wal-cert|\.br_recovery|ns-gate|ns-use")
REASONS = ["done", "", None, "Forced close due to cycle", "temporarily closed", "merged into zz-1", "wip close", "fixed"]


END = time.time() + float(os.environ.get("SECS", "1e9"))  # nothing new begins after that many seconds
TIMES, WAS = {}, {}


def put(files, m):
    for p in m.rglob("*"):
        if p.is_file() and p.relative_to(m) not in files: p.unlink()
    for p in sorted((m / ".doctor").rglob("*"), reverse=True):  # the folders of the last run
        if p.is_dir() and not any(p.iterdir()): p.rmdir()
    for q, text in files.items():
        p = m / q
        p.parent.mkdir(parents=True, exist_ok=True)
        with open(p, "r+b" if p.exists() else "wb") as f:
            f.write(text)
            f.truncate()
        if p in TIMES: os.utime(p, ns=(TIMES[p], TIMES[p]))
        if p in WAS: p.chmod(WAS[p])


def norm(t):
    t = re.sub(r"20\d\d-\d\d-\d\d[T ][0-9:.]+(Z|\+00:00)?", "NOW", t)
    t = re.sub(r'"(age_secs|age_s|copied_bytes|duration_ms|elapsed_ms)": ?\d+', r'"\1": 0', t)
    if os.environ.get("LIVE") == "1":
        t = re.sub(r"\d{8}_\d{6}_\d{9}", "STAMP", re.sub(r"\(\d+ item\(s\)\)", "(N item(s))", t)).replace(": No persistent namespace sidecars; identity comparison is not applicable", "")
        if t.startswith("{"):
            def less(v):
                if isinstance(v, dict): return {k: less(w) for k, w in v.items()}
                return [less(w) for w in v if not (isinstance(w, dict) and w.get("name") == "db.namespace_identity")] if isinstance(v, list) else v
            try: t = json.dumps(less(json.loads(t)), indent=1)
            except ValueError: pass
    return re.sub(r"/\.tmp[0-9A-Za-z]{6}/", "/TMP/", re.sub(r"is \d+s old", "is Ns old", t))


RUN = re.compile(r"\d{8}T\d{6}Z__[0-9a-f]{6}")


def seen(p, m):
    """a file's name, and for what doctor keeps of its runs also what it says"""
    name = RUN.sub("RUN", str(p.relative_to(m)))
    if not name.startswith(".doctor/"): return name
    return name + " = " + re.sub(r"\d{5,}", "N", RUN.sub("RUN", norm(p.read_text(errors="replace"))))


LIVE = os.environ.get("LIVE") == "1"
AWAY = os.environ.get("AWAY") == "1"
DB = "copy.db" if AWAY else ".beads/beads.db"
ROWIDS = os.environ.get("ROWIDS") == "1"  # the rows' numbers, too, and the schema's


def rows(m, d, begun):
    """all rows of the database, with the times that came after `begun` masked, and what SQLite says of it"""
    for n in ("", "-wal", "-shm"):
        q = d / f"see.db{n}"
        q.unlink(missing_ok=True)
        if (m / f"{DB}{n}").exists(): shutil.copy(m / f"{DB}{n}", q)
    c = sqlite3.connect(d / "see.db")
    late = lambda s: re.sub(r"20\d\d-\d\d-\d\d[T ]\d\d:\d\d:\d\d(\.\d+)?(Z|\+00:00)?", lambda w: "LATE" if w[0].replace(" ", "T")[:19] >= begun else w[0], s)
    out = []
    try:
        for name, in c.execute("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name").fetchall():
            out += sorted(name + ": " + re.sub(r";\d{10}\.\d+;\d+;\d+", ";FILE", late(repr(r))) for r in c.execute(f'SELECT {"rowid, " * (ROWIDS and name != "blocked_issues_cache")}* FROM "{name}" NOT INDEXED'))
        out += ["schema: " + repr(r) for r in c.execute("SELECT type, name, sql FROM sqlite_master ORDER BY name")]
        if ROWIDS: out.append(f"schema_version {c.execute('PRAGMA schema_version').fetchone()[0]}")
        out += ["check: " + r[0] for r in c.execute("PRAGMA integrity_check")]
    except sqlite3.Error as e: out.append(f"? {e}")
    c.close()
    return out


KNOWN = bool(os.environ.get("KNOWN"))
LISTS = re.compile(r"(.*(?:artifacts|verified_backups))\[\d+\](.*)")


def leaves(v, at=""):
    if isinstance(v, dict):
        if "name" in v: at = at.rsplit("[", 1)[0] + "[" + str(v["name"]) + "]"
        return {k: w for a, b in v.items() for k, w in leaves(b, at + "." + a).items()}
    if isinstance(v, list): return {k: w for i, b in enumerate(v) for k, w in leaves(b, f"{at}[{i}]").items()} or {at: "[]"}
    return {at: json.dumps(v)}


def differ(a, b):
    try: x, y = leaves(json.loads(a)), leaves(json.loads(b))
    except ValueError: return [w for w in difflib.unified_diff(a.splitlines(), b.splitlines(), n=0, lineterm="") if not w.startswith(("---", "+++", "@@"))]
    if KNOWN:   # lists of the files that a repair keeps: the port's may be shorter (it makes no files of an engine), but nothing may stand there that br hasn't
        for lst in {m[1] for k in [*x, *y] if (m := LISTS.match(k))}:
            p, q = ({(LISTS.match(k)[2], re.sub(r"vacuum-\d+", "vacuum-PID", v)) for k, v in z.items() if (m := LISTS.match(k)) and m[1] == lst} for z in (x, y))
            x, y = ({k: v for k, v in z.items() if not ((m := LISTS.match(k)) and m[1] == lst)} for z in (x, y))
            if q - p: y[lst + " only port"] = str(sorted(q - p))
    return [f"{k}: {x.get(k)} | {y.get(k)}" for k in dict.fromkeys([*x, *y]) if x.get(k) != y.get(k)] or (["the order"] if a != b and not KNOWN else [])


def build(r, m, run):
    run("init", "--prefix", "zz")
    ids = []
    for i in range(r.choice([0, 1, 2, 5, 9, 14])):
        words = ["create", f"Issue {i}", "--json", "--priority", str(r.randrange(5)), "--type", r.choice(["task", "bug", "epic"])]
        for _ in range(r.randrange(3)): words += ["--labels", r.choice(["red", "blue", "x:y", "audit-historical-cycle-close-2026-01-02"])]
        ids.append(json.loads(run(*words).stdout)["id"])
    for i in ids:
        k = r.randrange(9)
        if k == 0: run("comments", "add", i, "hello")
        elif k == 1 and len(ids) > 1: run("dep", "add", i, r.choice([x for x in ids if x != i]))
        elif k in (2, 3):
            why = r.choice(REASONS[3:5] if os.environ.get("SUSPECT") else REASONS)
            run("close", i, *([] if why is None else ["--reason", why]), "--force")
        elif k == 4: run("delete", i, "--force")
        elif k == 5: run("update", i, "--status", r.choice(["in_progress", "deferred", "blocked"]))
        elif k == 6: run("label", "add", i, r.choice(["green", "red"]))
    if r.randrange(3) == 0: run("config", "set", "x.y=1")
    if r.randrange(6) == 0 or os.environ.get("STRICT"): (m / ".beads/policy.yaml").write_text("workflow:\n  strict: true\n  statuses: [open, closed]\n")
    if os.environ.get("DIRTY") != "0" and ids and (os.environ.get("DIRTY") or r.randrange(4) == 0): run("update", r.choice(ids), "--title", "later", "--no-auto-flush")

    if os.environ.get("ODDROWS") or os.environ.get("PENDING"):
        c = sqlite3.connect(m / ".beads/beads.db", isolation_level=None)
        c.execute("PRAGMA foreign_keys=0")
        tries = ["INSERT INTO labels(issue_id, label) VALUES ('zz-gone', 'red')", "INSERT INTO comments(issue_id, author, text, created_at) VALUES ('zz-gone', 'ann', 'x', '2026-01-01T00:00:00Z')",
            "INSERT INTO dependencies(issue_id, depends_on_id, type, created_at, created_by) VALUES ('zz-gone', 'zz-gone2', 'blocks', '2026-01-01T00:00:00Z', 'ann')",
            "INSERT INTO dirty_issues(issue_id, marked_at) VALUES ('zz-gone', '2026-01-01T00:00:00Z')", "INSERT OR REPLACE INTO metadata(key, value) VALUES ('blocked_cache_state', 'stale')",
            "DELETE FROM blocked_issues_cache", "INSERT INTO blocked_issues_cache(issue_id, blocked_by, blocked_at) VALUES ('zz-gone', '[]', '2026-01-01T00:00:00Z')",
            "UPDATE metadata SET value = 'abc' WHERE key = 'jsonl_content_hash'", "DELETE FROM metadata WHERE key = 'last_export_time'", "INSERT INTO metadata(key, value) VALUES ('needs_flush', 'true')"]
        if os.environ.get("PENDING"): tries = ["INSERT INTO metadata(key, value) VALUES ('sync_merge_pending_v2', '{}')", "INSERT INTO metadata(key, value) VALUES ('sync_merge_pending_v1', '{}')"]
        for sql in r.sample(tries, r.randrange(1, min(4, len(tries) + 1))):
            try: c.execute(sql)
            except sqlite3.Error as e: print("?", sql[:50], e)
        c.close()

    j = m / ".beads/issues.jsonl"
    k = r.randrange(8) if os.environ.get("OUTSIDE") != "0" else 9
    if k == 0 and ids: j.write_text(j.read_text() + j.read_text().splitlines()[0].replace(ids[0], "zz-new1").replace("Issue", "Outside") + "\n")
    elif k == 1: j.write_text("")
    elif k == 2: j.unlink(missing_ok=True)
    elif k == 3: run("sync", "--flush-only", "--force")


def sums(text, m, at):
    """the sum and the size that a --json answer gives for each kept file must be that file's; then they are masked, since both programs keep files of their own"""
    try: v = json.loads(text)
    except ValueError: return text
    bad = []
    def go(w):
        if isinstance(w, list): return [go(x) for x in w]
        if not isinstance(w, dict): return w
        if "sha256" in w:
            path = next((w[k] for k in w if "path" in k and isinstance(w[k], str) and "backup" in k), None) or next((w[k] for k in w if "backup" in k and isinstance(w[k], str)), None)
            f = m / path if path else None
            if not f or not f.exists(): f = next((q for q in (m / ".beads/.br_recovery").rglob(pathlib.Path(path or "-").name)), None)
            b = f.read_bytes() if f else None
            if b is None or hashlib.sha256(b).hexdigest() != w["sha256"] or w.get("size_bytes", len(b)) != len(b): bad.append(f"{path}: {w}")
            return {**{k: go(x) for k, x in w.items()}, "sha256": "SUM", "size_bytes": 0}
        return {k: go(x) for k, x in w.items()}
    v = go(v)
    if bad: at.append("WRONG SUMS " + " ".join(bad)[:400])
    return json.dumps(v)


def one(seed):
    if time.time() > END: return [], collections.Counter({"no time": EACH})
    r = random.Random(seed)
    out, count = [], collections.Counter()
    with tempfile.TemporaryDirectory(dir=TOP) as d:
        d = pathlib.Path(d)
        (d / "bin").mkdir()
        for tool in ("git", "env"): (d / "bin" / tool).symlink_to(f"/usr/bin/{tool}")
        m = d / "m"
        m.mkdir()
        env = {"HOME": str(m), "PATH": str(d / "bin"), "USER": "ann", "NO_COLOR": "1"}
        build(r, m, lambda *w: subprocess.run([BR, *w], cwd=m, env=env, capture_output=True, text=True))
        saved = {p.relative_to(m): p.read_bytes() for p in m.rglob("*") if p.is_file()}
        TIMES.update({p: p.stat().st_mtime_ns for p in m.rglob("*") if p.is_file()})
        loose = r.randrange(8) == 0 if os.environ.get("LOOSE") is None else os.environ["LOOSE"] == "1"     # the engine's two lock files, open to others
        WAS.update({p: r.choice([0o644, 0o664, 0o660]) if loose and "-ns-" in p.name else p.stat().st_mode & 0o777 for p in m.rglob("*") if p.is_file()})
        shutil.copy(m / ".beads/beads.db", d / "look.db")
        c = sqlite3.connect(d / "look.db")
        roots = dict(c.execute("SELECT name, rootpage FROM sqlite_master WHERE rootpage > 0"))
        c.close()
        names = TREES or sorted(roots)
        time.sleep(1.1)
        begun = time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime())
        for _ in range(EACH):
            if time.time() > END:
                count["no time"] += 1
                continue
            name, kind = r.choice(names), r.choice(KINDS)
            b = bytearray(saved[pathlib.Path(".beads/beads.db")])
            at = (roots[name] - 1) * 4096
            if kind == "gone":  # no damage: a table that br wants isn't there, and so the ordinary rebuild comes
                (d / "gone.db").write_bytes(bytes(b))
                for s in ("-wal", "-shm"):
                    if pathlib.Path(f".beads/beads.db{s}") in saved: (d / f"gone.db{s}").write_bytes(saved[pathlib.Path(f".beads/beads.db{s}")])
                c = sqlite3.connect(d / "gone.db")
                c.execute("DROP TABLE gate_results"); c.commit(); c.execute("PRAGMA wal_checkpoint(TRUNCATE)"); c.execute("PRAGMA journal_mode=delete"); c.execute("PRAGMA journal_mode=wal"); c.close()
                b = bytearray((d / "gone.db").read_bytes())
                for s in ("-wal", "-shm"): (d / f"gone.db{s}").unlink(missing_ok=True)
            elif kind == "zero": b[at:at + 4096] = bytes(4096)
            elif kind == "whole": pass
            else: b[at] = int(kind, 16)
            files = {**saved, pathlib.Path(DB): bytes(b)}
            if AWAY and seed % 2 and pathlib.Path(".beads/issues.jsonl") in saved: files[pathlib.Path("issues.jsonl")] = saved[pathlib.Path(".beads/issues.jsonl")]
            for form in FORMS:
                got = []
                for prog in (BR, PORT):
                    put(files, m)
                    x = subprocess.run([prog, *(["--db", DB] if AWAY else []), *form.split()], cwd=m, env=env, capture_output=True, text=True, timeout=60)
                    left = sorted(seen(p, m) for p in m.rglob("*") if p.is_file() and not SIDE.search(str(p)))
                    hurt = (m / DB).read_bytes() == bytes(b)
                    if LIVE and x.returncode != 97:
                        kept = any(p.is_file() and p.read_bytes() == bytes(b) for p in (m / ".beads/.br_recovery").rglob("*"))
                        left = [w for w in left if not w.startswith(".doctor/")] + ["damaged file kept " + str(kept)] + rows(m, d, begun)
                        hurt = None
                        if x.stdout.startswith("{"): x.stdout = sums(x.stdout, m, left)
                        x.stderr = "".join(l for l in x.stderr.splitlines(True) if not l.startswith("fsqlite: applied migration repairs"))
                    got.append((x.returncode, norm(x.stdout), norm(x.stderr), left, hurt))
                if got[1][0] == 97:
                    count["gap"] += 1
                    count[f"  {name} {kind} {form}"] += 1
                    if os.environ.get("GAPS"): out.append(f"GAP {seed} {name} {kind} {form} | br {got[0][0]} {got[0][2][:60]!r} " + " ".join(re.findall(r"^(?:WARN|ERROR) ([\w.]+)", got[0][1].split("Repairing:")[0], re.M)))
                    if [w.split(" = ")[0] for w in got[1][3]] != sorted(str(q) for q in files if not SIDE.search(str(q))) or not got[1][4]: out.append(f"TOUCHED {seed} {name} {kind} {form}")
                elif got[0] == got[1]: count["same"] += 1
                else:
                    count["OTHER"] += 1
                    lines = [f"OTHER seed {seed} {name} {kind}: {form}: exits {got[0][0]} {got[1][0]}"]
                    head = len(lines)
                    for k in (1, 2):
                        lines += ["   " + w[:600] for w in differ(got[0][k], got[1][k])]
                    if got[0][3:] != got[1][3:]: lines.append(f"   only br: {sorted(set(got[0][3]) - set(got[1][3]))} only port: {sorted(set(got[1][3]) - set(got[0][3]))} {got[0][4]} {got[1][4]}"[:1500])
                    if KNOWN and len(lines) == head and got[0][0] == got[1][0]:
                        count["OTHER"] -= 1; count["same but for shorter lists"] += 1
                        continue
                    out.append("\n".join(lines[:int(os.environ.get("MANY", "14"))]))
    return out, count


total = collections.Counter()
with concurrent.futures.ThreadPoolExecutor(int(os.environ.get("JOBS", "12"))) as ex:
    for out, count in ex.map(one, range(FROM, TO)):
        for t in out: print(t, flush=True)
        total += count
gaps = collections.Counter()
for k, v in total.items():
    if k.startswith("  "): gaps[" ".join(k.split()[:1])] += v
print("not ported, by tree:", dict(gaps.most_common(40)))
print({k: v for k, v in total.items() if not k.startswith("  ")})
