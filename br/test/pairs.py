#!/usr/bin/env python3
"""pairs.py: the installed br and this port, side by side, on two copies of one small tracker.

    python3 -I pairs.py PORT [--jobs N] [--keep FOLDER] [--only TEXT] FILE..
    python3 -I pairs.py PORT [--keep FOLDER] [SETTING..] -- COMMAND .. [+ COMMAND ..]

The goldens show an answer and the files. They don't show what a write leaves in the database: 21 of 30 forms of `update` had wrong rows in
`events` or `labels` while each of its goldens passed. So this runs the same commands in both and compares each answer (both streams and the
status), the names in .beads, issues.jsonl, last-touched, and every row of every table. Dates of this run are masked.

A FILE (pairs.txt) has one such line each, as a shell would split it. Settings, all optional:
  --db                 br makes the database first; else each program finds only issues.jsonl
  --jsonl FILE         another issues.jsonl; --add LINE one more line; --swap 'OLD=>NEW' in its text
  --later 'OLD=>NEW'   the same in the file after br has made its database (--db), as somebody else's change; --later-add LINE
  --sql TEXT           SQL that another program runs on the database that br has made (--db), for rows that this br wouldn't write itself
  --env NAME=VALUE     HERE in a value is the tracker's folder; --env NAME: not set
  --put PATH=TEXT, --link PATH=TARGET, --mode PATH=755 (a folder): something else in the tracker's folder.
                       In TEXT \n, \r, \t and \\ stand for a newline, a return, a tab and a backslash
  --git 'DATE WORDS'   runs git with these words in the tracker's folder, as somebody at this date
  @NAME                the settings that a line `@NAME SETTING ..` further up in the file gives this name

Not compared, since it is known and stands in the beads: row numbers of metadata, config and export_hashes, the three rows jsonl_mtime,
jsonl_size and jsonl_fast_witness, what br's engine leaves beside the database, and the order of rows that varies in br itself
(blocked_issues_cache, dirty_issues). Needs br 0.7.6 in PATH. exit: 0 all the same, 1 something isn't, 2 wrong use
"""
import concurrent.futures
import json
import os
import pathlib
import re
import shlex
import shutil
import sqlite3
import subprocess
import sys
import tempfile

COMMON = {"source_repo": ".", "compaction_level": 0, "original_size": 0}
ISSUES = [
    {"id": "zz-1", "title": "First thing", "status": "open", "priority": 1, "issue_type": "task", "created_at": "2025-03-01T10:00:00Z",
     "created_by": "ann", "updated_at": "2025-03-02T10:00:00Z", "labels": ["core", "ui"], **COMMON},
    {"id": "zz-2", "title": "Second thing", "description": "Some text", "status": "in_progress", "priority": 2, "issue_type": "bug",
     "assignee": "bob", "created_at": "2025-03-01T11:00:00Z", "created_by": "ann", "updated_at": "2025-03-03T10:00:00Z", **COMMON,
     "dependencies": [{"issue_id": "zz-2", "depends_on_id": "zz-1", "type": "blocks", "created_at": "2025-03-01T11:00:00Z",
                       "created_by": "ann", "metadata": "{}", "thread_id": ""}],
     "comments": [{"id": 1, "issue_id": "zz-2", "author": "bob", "text": "hello", "created_at": "2025-03-04T10:00:00Z"}]},
    {"id": "zz-3", "title": "Closed", "status": "closed", "priority": 3, "issue_type": "task", "created_at": "2025-03-01T12:00:00Z",
     "created_by": "ann", "updated_at": "2025-03-05T10:00:00Z", "closed_at": "2025-03-05T10:00:00Z", "close_reason": "done", **COMMON}]
ENGINE = re.compile(r"\.br-db-openers-|beads\.db-|beads\.db\.fsqlite|\.br_recovery|\.sync\.lock|\.br-(db|jsonl)-write-")
NOW = re.compile(r"20(2[6-9]|[3-9]\d)-\d\d-\d\d[T ]\d\d:\d\d:\d\d(\.\d+)?(Z|\+00:00)?")
LOCK = re.compile(r"(\.br-(?:db-openers|db-write|jsonl-write)-)[0-9a-f]{8,}")          # named by the folder, and br's isn't the port's
STAMP = re.compile(r"(\d+[.-])?20\d{6}_\d{6}_\d{9}|(?<=\"age_s\":)\d+|(?<=\"age_secs\":)\d+|\d+(?=s old \()|(?<=\.jsonl\.)\d+(?=\.tmp)")     # a process and its time in the name of a file, a file's age
HASH = re.compile(r'("content_hash":")[0-9a-f]{64}')          # over this run's dates
ESCAPE, ESCAPES = re.compile(r"\\([nrt\\])"), {"n": "\n", "r": "\r", "t": "\t", "\\": "\\"}
WITH_VALUE = ("--jsonl", "--add", "--swap", "--later", "--later-add", "--sql", "--env", "--put", "--link", "--mode", "--git")


def wrong(text):
    print(f"pairs.py: {text}", file=sys.stderr)
    sys.exit(2)


def tables_of(file, mask):
    """every table's rows, and what SQLite says of the file"""
    if not file.exists():
        return None
    con = sqlite3.connect(file)
    sound = [r[0] for r in con.execute("pragma integrity_check").fetchall()[:3]]
    out = {"(integrity)": sound, "(schema)": sorted(map(str, con.execute("select type, name, tbl_name, sql from sqlite_master")))}
    for (name,) in con.execute("select name from sqlite_master where type='table' order by name").fetchall():
        if name != "sqlite_stat1":
            out[name] = [tuple(mask(v) for v in row) for row in con.execute(f'select rowid, * from "{name}"')]
    for name in ("metadata", "config", "export_hashes"):
        out[name] = sorted(r[1:] for r in out.get(name, []) if r[1] not in ("jsonl_mtime", "jsonl_size", "jsonl_fast_witness"))
    for name in ("blocked_issues_cache", "dirty_issues"):
        out[name] = sorted(r[1:] for r in out.get(name, []))
    out["metadata"] = [r if r[0] not in ("jsonl_content_hash", "jsonl_row_hashes") else (r[0], "HASH") for r in out["metadata"]]
    con.close()
    return out


def apart(a, b):
    """the two as they print, and of long ones the part where they differ"""
    a, b = repr(a), repr(b)
    at = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
    at = 0 if at < 500 or b.startswith("(97,") else at - 100
    return [f"  br:   {a[at:at + 600]}", f"  port: {b[at:at + 600]}"]


def compare(port, words, base):
    """one line in the empty folder `base`: what differs, as text lines"""
    if "--" not in words:
        wrong(f"no -- in: {shlex.join(words)}")
    cut = words.index("--")
    head, rest = words[:cut], words[cut + 1:]
    text = "".join(json.dumps(i, separators=(",", ":")) + "\n" for i in ISSUES)
    env = {k: v for k, v in os.environ.items() if not k.startswith(("BR_", "BD_", "BEADS_", "RUST_LOG"))}
    env |= {"BD_ACTOR": "ann", "HOME": "HERE/../home"}
    place_it, later, sql, has_db, at = [], None, [], False, 0
    while at < len(head):
        word = head[at]
        value = head[at + 1] if word in WITH_VALUE and at + 1 < len(head) else ""
        at += 2 if word in WITH_VALUE else 1
        if word == "--db":
            has_db = True
        elif word == "--jsonl":
            text = pathlib.Path(value).read_text()
        elif word == "--add":
            text += value + "\n"
        elif word == "--swap":
            old, _, new = value.partition("=>")
            if old not in text:
                wrong(f"--swap: {old!r} isn't in the text")
            text = text.replace(old, new)
        elif word == "--later-add":
            later = (later or text) + value + "\n"
        elif word == "--later":
            old, _, new = value.partition("=>")
            if old not in (later or text):
                wrong(f"--later: {old!r} isn't in the text")
            later = (later or text).replace(old, new)
        elif word == "--sql":
            sql.append(value)
        elif word == "--env" and "=" not in value:
            env.pop(value, None)
        elif word == "--env":
            env[value.partition("=")[0]] = value.partition("=")[2]
        elif word == "--git":
            place_it.append((word, *value.partition(" ")[::2]))
        elif word in WITH_VALUE:
            place_it.append((word, *value.partition("=")[::2]))
        else:
            wrong(f"unknown setting {word}")
    runs = [[]]
    for word in rest:
        if word == "+":
            runs.append([])
        else:
            runs[-1].append(word)
    said, left = {}, {}

    def mask(value):
        out = LOCK.sub(r"\1HASH", HASH.sub(r"\1HASH", STAMP.sub("STAMP", NOW.sub("NOW", str(value)))))
        return out.replace(str(base / "br"), "PLACE").replace(str(base / "port"), "PLACE")

    for side, program in (("br", shutil.which("br")), ("port", port)):
        place = base / side / "w"
        (place / ".beads").mkdir(parents=True)
        (base / side / "home").mkdir()
        (place / ".beads/issues.jsonl").write_text(text)
        for kind, path, what in place_it:
            if kind == "--git":
                me = {"GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null"}
                me |= {f"GIT_{who}_{key}": v for who in ("AUTHOR", "COMMITTER") for key, v in (("DATE", path), ("NAME", "ann"), ("EMAIL", "ann@a.example"))}
                subprocess.run(["git", *shlex.split(what)], cwd=place, env=os.environ | me, capture_output=True, check=True)
                continue
            to = place / path
            to.parent.mkdir(parents=True, exist_ok=True)
            if kind == "--put":
                to.write_bytes(ESCAPE.sub(lambda m: ESCAPES[m[1]], what).encode(errors="surrogateescape"))
            elif kind == "--link":
                to.symlink_to(what)
            else:
                to.mkdir(exist_ok=True)
                to.chmod(int(what, 8))
        here = {k: v.replace("HERE", str(place)) for k, v in env.items()}
        if has_db:
            subprocess.run([shutil.which("br"), "list", "--json"], cwd=place, env=here, capture_output=True, check=True)
        if sql:
            con = sqlite3.connect(f"file:{place}/.beads/beads.db?mode=rw", uri=True)
            con.executescript(";".join(sql))
            con.execute("pragma wal_checkpoint(truncate)")
            con.close()
        if later is not None:
            (place / ".beads/issues.jsonl").write_text(later)
        said[side] = []
        for run in runs:
            done = subprocess.run([program, *run], cwd=place, env=here, capture_output=True, text=True, errors="replace", timeout=60)
            said[side].append((done.returncode, mask(done.stdout), mask(done.stderr)))
        beads = place / ".beads"
        read = lambda f: mask((beads / f).read_text(errors="replace")) if (beads / f).exists() else None
        left[side] = {"files": sorted(STAMP.sub("PID", p.name) for p in beads.iterdir() if not ENGINE.search(p.name)), "issues.jsonl": read("issues.jsonl"),
                      "last-touched": read("last-touched"), "db": tables_of(beads / "beads.db", mask)}
    out = []
    for run, a, b in zip(runs, said["br"], said["port"]):
        if a != b:
            out += [f"answer of {shlex.join(run)}", *apart(a, b)]
    for what in ("files", "issues.jsonl", "last-touched"):
        a, b = left["br"][what], left["port"][what]
        if a != b:
            out += [what, *apart(a, b)]
    a, b = left["br"]["db"], left["port"]["db"]
    if (a is None) != (b is None):
        out.append(f"only {'the port' if a is None else 'br'} has a database")
    elif a is not None:
        for name in sorted(set(a) | set(b)):
            one, two = a.get(name), b.get(name)
            if one != two:
                out.append(f"table {name}: {len(one or [])} and {len(two or [])} rows")
                out += [f"  br:   {str(r):.500}" for r in one or [] if r not in (two or [])][:4]
                out += [f"  port: {str(r):.500}" for r in two or [] if r not in (one or [])][:4]
    return out


def tried(port, words, base):
    """a tracker that can't be made is this line's fault, and doesn't stop the others. It counts as different"""
    try:
        return compare(port, words, base)
    except (subprocess.CalledProcessError, sqlite3.Error) as error:
        return [f"no tracker: {error}", *str(getattr(error, "stderr", None) or b"").splitlines()[:3]]


def lines_of(file, only):
    names = {}
    for line in pathlib.Path(file).read_text().splitlines():
        if line.startswith("@") and "--" not in (words := shlex.split(line)):
            names[words[0]] = words[1:]
        elif line.strip() and not line.startswith("#") and only in line:
            words = shlex.split(line)
            cut = words.index("--") if "--" in words else 0
            yield [w for word in words[:cut] for w in (names.get(word, [word]) if word.startswith("@") else [word])] + words[cut:]


def main():
    words = sys.argv[1:]
    if not words or words[0].startswith("-"):
        wrong("the port's path comes first. See the text at the top of this file")
    if not shutil.which("br"):
        wrong("no br in PATH")
    port, words = os.path.abspath(words[0]), words[1:]
    jobs, keep, only = 4, None, ""
    while words and words[0] in ("--jobs", "--keep", "--only"):
        name, value, words = words[0], words[1], words[2:]
        if name == "--jobs":
            jobs = int(value)
        elif name == "--keep":
            keep = pathlib.Path(value).resolve()
        else:
            only = value
    if "--" in words:
        lines = [words]
    else:
        lines = [line for file in words for line in lines_of(file, only)]           # they are counted from 1, without comments and names
    if not lines:
        wrong("nothing to run")

    def one(item):
        number, line = item
        if keep:
            base = keep / f"{number:04d}"
            base.mkdir(parents=True)
            return tried(port, line, base)
        with tempfile.TemporaryDirectory(prefix="pairs") as folder:
            return tried(port, line, pathlib.Path(folder).resolve())

    same = refused = 0
    with concurrent.futures.ThreadPoolExecutor(jobs) as pool:
        for number, (line, found) in enumerate(zip(lines, pool.map(one, enumerate(lines))), 1):
            same += not found
            if found:
                gap = any(text.startswith("  port: (97,") for text in found)
                refused += gap
                print("GAP  " if gap else "OTHER", f"#{number}", shlex.join(line))
                print("\n".join("      " + text for text in found[:24]))
    print(json.dumps({"lines": len(lines), "same": same, "not ported": refused, "different": len(lines) - same - refused}))
    sys.exit(0 if same == len(lines) else 1)


main()
