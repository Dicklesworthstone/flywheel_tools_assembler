#!/usr/bin/env python3
"""pairs.py: the installed br and this port, side by side, on two copies of one small tracker.

    python3 -I pairs.py PORT [--jobs N] [--keep FOLDER] [--only TEXT] FILE..
    python3 -I pairs.py PORT [--keep FOLDER] [SETTING..] -- COMMAND .. [+ COMMAND ..]

The goldens show an answer and the files. They don't show what a write leaves in the database: 21 of 30 forms of `update` had wrong rows in
`events` or `labels` while each of its goldens passed. So this runs the same commands in both and compares each answer (both streams and the
status), the names in .beads, issues.jsonl, the small texts beside it, and every row of every table. Dates of this run are masked.

A FILE (pairs.txt) has one such line each, as a shell would split it. Settings, all optional:
  --db                 br makes the database first; else each program finds only issues.jsonl
  --jsonl FILE         another issues.jsonl; --add LINE one more line; --swap 'OLD=>NEW' in its text; --no-jsonl: there is none
  --later 'OLD=>NEW'   the same in the file after br has made its database (--db), as somebody else's change; --later-add LINE
  --sql TEXT           SQL that another program runs on the database that br has made (--db), for rows that this br wouldn't write itself
  --lost TEXT          SQL of a program that dies right behind it (--db): its frames are in -wal, and -shm is gone. "" leaves a -wal of 32 bytes
  --index KIND         and -shm isn't gone, but (--lost): `own` as that program had it, `none` nothing but zeros, `old` of another WAL, `more` names more frames than
                       there are, `507` names no page size, no frame and no salts, `empty` the same with a right sum
  --hurt TREE          the first page of this table or index begins with 0xff (--db): it is no page of a tree. TREE:N its page N, counted from 0 as the tree has them.
                       TREE:zero, a page of zeros; TREE:kind, one of an index for a table, or the other way round; TREE:cells, it says 65,535 rows; TREE:begin, they begin behind its end
                       e1/.beads/beads.db=TREE that database's, when all else is in place
  --br WORDS           br itself runs this before both, behind all of these (what it leaves is what they find), but in front of what --after puts
                       there if it stands in front of that
  --tty COLUMNS        both on a terminal with so many columns: answer and complaint come as one text, with its colors
  --env NAME=VALUE     HERE in a value is the tracker's folder; --env NAME: not set
  --put PATH=TEXT (HERE/ in it is the tracker's folder, too), --link PATH=TARGET, --hard PATH=NAME (a second name for the file PATH), --held PATH (somebody else has the lock on this
                       file all the time), --mode PATH=755 (a folder), --gone PATH (it isn't there any more), --cut PATH=BYTES (only so many are left): something else in the
                       tracker's folder.
  --copied             the tracker's folder is a copy (--db): what br's engine notes beside the database names another file
  --after              what stands behind it of these seven is put there last, when br has made the database, and in the place of what is there;
                       --mode then changes a file, too. An --env behind it is set only for the commands that are compared
                       In TEXT \n, \r, \t and \\ stand for a newline, a return, a tab and a backslash
  --git 'DATE WORDS'   runs git with these words in the tracker's folder, as somebody at this date
  @NAME                the settings that a line `@NAME SETTING ..` further up in the file gives this name

Not compared, since it is known and stands in the beads: row numbers of metadata, config and export_hashes, the three rows jsonl_mtime,
jsonl_size and jsonl_fast_witness, what br's engine leaves beside the database and what doctor says of it behind a repair, and the order of rows that varies in br itself
(blocked_issues_cache, dirty_issues, child_counters). An id that a program made up is random: it is shown as NEW, its number among the new
ones by title, and its length, and then the order of the lines in issues.jsonl isn't compared. Needs br 0.7.6 in PATH. exit: 0 all the same, 1 something isn't, 2 wrong use
"""
import concurrent.futures
import fcntl
import hashlib
import json
import os
import pathlib
import pty
import re
import shlex
import shutil
import sqlite3
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time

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
TEXTS = ("last-touched", "config.yaml", "metadata.json", "policy.yaml", ".gitignore")
ENGINE = re.compile(r"\.br-db-openers-|\.db-|\.db\.fsqlite|-(?:wal(?:-cert(?:-head)?)?|shm|journal|fsqlite-ns-(?:gate|use))$|\.fsqlite-migration-state$|\.br_recovery|\.sync\.lock|\.br-(db|jsonl)-write-")
NOW = re.compile(r"(?:\+\d{5}|-\d{4}|20(?:2[6-9]|[3-9]\d))-\d\d-\d\d[T ]\d\d:\d\d:\d\d(\.\d+)?(Z|\+00:00)?")
LOCK = re.compile(r"(\.br-(?:db-openers|db-write|jsonl-write)-)[0-9a-f]{8,}")          # named by the folder, and br's isn't the port's
STAMP = re.compile(r"(\d+[.-])?20\d{6}_\d{6}_\d{9}|20\d{6}T\d{6}\.\d+Z-\d+-\d+|(?<=\"age_s\":)\d+|(?<=\"age_secs\":)\d+|(?<=\"duration_ms\":)\d+|(?<=duration_ms: )\d+|(?<=\"elapsed_ms\": )\d+|(?<=\"elapsed_ms\":)\d+|\d+(?=s old \()|(?<=\.jsonl\.)\d+(?=\.tmp)|20\d{6}T\d{6}Z__[0-9a-f]{6}\b|(?<=__)\d{20}(?=\.json)|(?<=/\.tmp)[0-9A-Za-z]{6}(?=/)|(?<=\.versions/)\d{19}-\d+")     # a process and its time in the name of a file, a file's age, a run of doctor, and its private folder
HASH = re.compile(r'("(?:content_hash|plan_sha256|receipt_id|(?:expected_)?(?:export_hash|metadata|stable_metadata|blocked_cache)_payload_sha256)":"|"(?:stable_metadata|blocked_cache)":\{"rows":\d+,"payload_sha256":"|\b(?:plan_sha256|export_hash|metadata|stable_metadata|blocked_cache)=|--expect-plan-sha256 |plan changed: expected 0{64}, current |Plan token: |--plan-token |recomputed |"plan_token": "|"(?:contents_|rows_|ddl_)?sha256": ")[0-9a-f]{64}')     # over this run's dates, and over the inode of the file
ENTRY = re.compile(r"\bint-[0-9a-f]{16}\b")                                        # an audit entry's id is random
UNSTORED = re.compile(r"(?<![0-9A-Za-z_-])zz-[0-9a-z]+(?![0-9A-Za-z_-])")
AGE = re.compile(r"\bage: \d{5,}m|\bage_minutes=\d{5,}|(?<=age_minutes\":)\d{5,}")                                            # so old that the minute may pass between the two programs
WRITTEN = re.compile(r'("jsonl_content_hash":\s*")[0-9a-f]{64}')                # behind a command that has written its own time into the file; the file is compared
DB_HASH = re.compile(r'("path":"[^"]*\.db(?:-wal-cert(?:-head)?|-fsqlite-ns-use|\.fsqlite-migration-state)?","op":"[^"]*","before_hash":")[^"]*(","after_hash":")[^"]*')     # over the times in a database; its rows are compared
PLAN = re.compile(r'"plan_sha256":\s*"([0-9a-f]{64})')                         # PLAN in a later command: this one
MINUTES = re.compile(r'(?<="updated_age_minutes":)\d+')                          # one may pass between the two programs
STEP = re.compile(r'("(?:started_at|finished_at|started|finished|ts|duration)[a-z_]*":)(?:\d+|"[^"]*")')
BESIDE = re.compile(r"(OK db\.sidecars): SHM sidecar at [^\n]*"
                    r"|(Preserved recovery artifacts remain for this database family \()\d+")     # a database that br has made anew has the engine's files beside it
# a progress bar on a terminal: how often it is drawn before it is finished is a matter of time. The finished one stays on the screen
BAR_TIME = re.compile(r"(?<=\[)\d\d:\d\d:\d\d(?=\] \[)")
FRAME = re.compile(r"(?:\x1b\[32m)?[\u2800-\u28ff](?:\x1b\[0m)? (?:(?!\x1b\[2K).)*?(?:\x1b\[1A)*\r\x1b\[2K(?:\x1b\[1B\r\x1b\[2K)*(?:\x1b\[\dA)?", re.S)
VERBOSE, LOG = {"-v", "-vv", "-vvv", "--verbose"}, re.compile(r"^\s*NOW\s+(?:TRACE|DEBUG|INFO|WARN) .*\n", re.M)     # who asks br for its log gets it, and from the port none
UNORDERED = ("blocked_issues_cache", "dirty_issues", "child_counters")
ESCAPE, ESCAPES = re.compile(r"\\([nrt\\])"), {"n": "\n", "r": "\r", "t": "\t", "\\": "\\"}
WITH_VALUE = ("--tty", "--jsonl", "--add", "--swap", "--later", "--later-add", "--sql", "--lost", "--index", "--br", "--env", "--put", "--link", "--hard", "--held", "--mode", "--gone", "--cut", "--git", "--hurt")


def an_index(kind, own):
    """the -shm of --index: its header stands there twice, 48 bytes each, and ends with a sum over the first 40"""
    head = bytearray(own[:48])
    if kind == "none":
        return bytes(len(own))
    if kind == "old":
        head[32:40] = bytes(255 - x for x in head[32:40])
    if kind == "more":
        head[16:20] = (int.from_bytes(head[16:20], sys.byteorder) + 7).to_bytes(4, sys.byteorder)
    if kind in ("507", "empty"):
        head[14:24], head[32:40] = bytes(10), bytes(8)
    a = b = 0
    for i in range(0, 40, 8):
        a = (a + int.from_bytes(head[i:i + 4], sys.byteorder) + b) % 2**32
        b = (b + int.from_bytes(head[i + 4:i + 8], sys.byteorder) + a) % 2**32
    if kind not in ("own", "507"):
        head[40:48] = a.to_bytes(4, sys.byteorder) + b.to_bytes(4, sys.byteorder)
    return bytes(head) * 2 + own[96:]


def wrong(text):
    print(f"pairs.py: {text}", file=sys.stderr)
    sys.exit(2)


def a_minute_later(a, b):
    """whether two answers are the same but for ages that differ by one minute at most"""
    ages = [[int(n) for n in MINUTES.findall(x[1])] for x in (a, b)]
    return (a[0], MINUTES.sub("N", a[1]), a[2]) == (b[0], MINUTES.sub("N", b[1]), b[2]) and all(abs(m - n) < 2 for m, n in zip(*ages, strict=True))


DAMAGE = {"zero": lambda index, size: bytes(size), "kind": lambda index, size: b"\r" if index else b"\n",
          "cells": lambda index, size: (b"\n" if index else b"\r") + b"\0\0\xff\xff\0\1\0", "begin": lambda index, size: (b"\n" if index else b"\r") + b"\0\0\0\1\xff\xf0\0"}


def spoil(file, tree):
    """the first byte of a page of this table or index: 0xff, what no page of a tree begins with; or another DAMAGE to its first page"""
    name, _, turn = tree.partition(":")
    how, turn = (turn, 0) if turn in DAMAGE else (None, turn)
    con = sqlite3.connect(f"{file.resolve().as_uri()}?mode=rw", uri=True)
    con.execute("pragma wal_checkpoint(truncate)")
    size, = con.execute("pragma page_size").fetchone()
    found = con.execute("select type, rootpage from sqlite_master where name=?", (name,)).fetchone()
    if not found:
        sys.exit(f"--hurt {tree}: there is no tree with that name")
    kind, page = found
    pages = [page]
    con.close()
    with open(file, "r+b") as out:
        content = out.read()
        for page in pages:                                                      # the list grows: what stands below a page of branches
            head = content[(page - 1) * size:page * size]
            if head[0] in (2, 5):
                pages += [int.from_bytes(head[at:at + 4], "big") for n in range(int.from_bytes(head[3:5], "big")) for at in [int.from_bytes(head[12 + 2 * n:14 + 2 * n], "big")]]
                pages.append(int.from_bytes(head[8:12], "big"))
        out.seek((pages[int(turn or 0)] - 1) * size)
        out.write(DAMAGE[how](kind == "index", size) if how else b"\xff")


def a_database(file):
    """by its name, or by what it begins with: with --db it may have any name, and a copy of it as well"""
    if file.name.endswith(".db"):
        return True
    with file.open("rb") as f:
        return f.read(16) == b"SQLite format 3\0"


def tables_of(file, mask):
    """every table's rows, and what SQLite says of the file"""
    if not file.is_file():                                                          # or a folder stands there
        return None
    if file.is_dir():
        return {"(a folder)": sorted(p.name for p in file.iterdir())}
    if file.is_file() and os.access(file, os.R_OK) and (head := file.read_bytes()[:16]) and head != b"SQLite format 3\0":
        return {"(no database)": [f"{file.stat().st_size} bytes, {hashlib.sha256(file.read_bytes()).hexdigest()}"]}
    if head and file.stat().st_size < 4096 * int.from_bytes(file.read_bytes()[28:32], "big"):       # cut off: SQLite can't read its tables
        return {"(cut off)": [f"{file.stat().st_size} bytes"]}
    con, alone = sqlite3.connect(file), {}
    try:
        sound = [r[0] for r in con.execute("pragma integrity_check").fetchall()[:3]]
        con.execute("select count(*) from sqlite_master").fetchall()
    except sqlite3.OperationalError as error:                                   # a dead link beside it, say: read the file alone, and tell of it
        wal = file.with_name(file.name + "-wal")
        if "unable to open" not in str(error) or not os.access(file, os.R_OK):
            raise
        con.close()
        if wal.is_file() and wal.stat().st_size > 32:                           # its rows are in the WAL: read a copy of the two
            with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR")) as aside:
                for one in (file, wal):
                    shutil.copyfile(one, pathlib.Path(aside) / one.name)
                return tables_of(pathlib.Path(aside) / file.name, mask) | {"(opened)": ["alone"]}
        con, alone = sqlite3.connect(f"{file.resolve().as_uri()}?immutable=1", uri=True), {"(opened)": ["alone"]}
        sound = [r[0] for r in con.execute("pragma integrity_check").fetchall()[:3]]
    except sqlite3.DatabaseError as error:                                      # its schema is damaged, so that SQLite can't read its tables either
        con.close()
        return {"(refused)": [str(error), f"{file.stat().st_size} bytes"]}
    out = {**alone, "(integrity)": sound, "(schema)": sorted(map(str, con.execute("select type, name, tbl_name, sql from sqlite_master")))}
    for (name,) in con.execute("select name from sqlite_master where type='table' order by name").fetchall():
        if name != "sqlite_stat1":
            try:
                out[name] = [tuple(mask(v) for v in row) for row in con.execute(f'select rowid, * from "{name}"')]
            except sqlite3.DatabaseError as error:                              # --hurt
                out[name] = [(0, "unreadable", str(error))]
    for name in ("metadata", "config", "export_hashes"):
        out[name] = sorted(r[1:] for r in out.get(name, []) if r[1] not in ("jsonl_mtime", "jsonl_size", "jsonl_fast_witness"))
    for name in UNORDERED:
        out[name] = sorted(r[1:] for r in out.get(name, []))
    out["metadata"] = [r if r[0] not in ("jsonl_content_hash", "jsonl_row_hashes") else (r[0], "HASH") for r in out["metadata"]]
    con.close()
    return out


def text_of(file, mask):
    """the masked text, None without a file, and in words what can't be read as one"""
    if not file.exists():
        return "a dead link" if file.is_symlink() else None
    if not file.is_file():
        return "not a file"
    try:
        return mask(file.read_text(errors="replace"))
    except OSError as error:
        return f"unreadable: {error.strerror}"


def new_ids(left, given):
    """id -> the name that it is shown by, for the issues with an id that nobody gave"""
    titles = {}
    others = [v for name, v in left["more"].items() if name.endswith("issues.jsonl")]
    for line in "\n".join([left["issues.jsonl"] or "", *others]).splitlines():
        try:
            issue = json.loads(line)
            titles[issue["id"]] = str(issue.get("title"))
        except (ValueError, TypeError, KeyError, AttributeError):
            pass
    for db in (left["db"] or {}, *(v for v in left["more"].values() if isinstance(v, dict))):
        titles |= {row[1]: row[3] for row in db.get("issues", [])}
    made = sorted((title, id) for id, title in titles.items() if re.search(r"-[0-9a-z]{%d,}$" % (1 if re.search("hash.length", given, re.I) else 3), str(id)) and id not in given)
    return {id: f"NEW{n}of{len(id)}" for n, (_, id) in enumerate(made, 1)}


def renamed(value, names):
    if isinstance(value, str):
        for id, name in names.items():
            value = value.replace(id, name)
        return value
    if isinstance(value, dict):
        return {k: renamed(v, names) for k, v in value.items()}
    return type(value)(renamed(v, names) for v in value) if isinstance(value, (list, tuple)) else value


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
    place_it, place_after, later, sql, has_db, has_file, at, first_before = [], [], None, [], False, True, 0, []
    lost, first, copied, kind, hurt, columns, env_after = None, [], False, None, [], 0, {}
    where = place_it
    while at < len(head):
        word = head[at]
        value = head[at + 1] if word in WITH_VALUE and at + 1 < len(head) else ""
        at += 2 if word in WITH_VALUE else 1
        if word == "--db":
            has_db = True
        elif word == "--tty":
            columns = int(value)
        elif word == "--copied":
            copied = True
        elif word == "--after":
            where = place_after
        elif word == "--no-jsonl":
            has_file = False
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
        elif word == "--lost":
            lost = value
        elif word == "--index":
            kind = value
        elif word == "--hurt":
            hurt.append(value)
        elif word == "--br":
            (first if where is place_after or "--after" not in head else first_before).append(shlex.split(value))
        elif word == "--env" and "=" not in value:
            env.pop(value, None)
        elif word == "--env":
            (env if where is place_it else env_after)[value.partition("=")[0]] = value.partition("=")[2]
        elif word == "--git":
            where.append((word, *value.partition(" ")[::2]))
        elif word in WITH_VALUE:
            where.append((word, *value.partition("=")[::2]))
        else:
            wrong(f"unknown setting {word}")
    runs = [[]]
    for word in rest:
        if word == "+":
            runs.append([])
        else:
            runs[-1].append(word)
    said, left, unmade, own = {}, {}, {}, set()

    def mask(value):
        out = str(value)
        for digest in own:
            out = out.replace(digest, "IDENTITY")
        out = LOCK.sub(r"\1HASH", HASH.sub(r"\1HASH", STAMP.sub("STAMP", NOW.sub("NOW", out))))
        return AGE.sub("age: Nm", ENTRY.sub("int-ID", out)).replace(str(base / "at"), "PLACE")

    def identities():
        # br's identity of a file is the digest of its path, device and number: each side has to say that of its own files
        for path in (base / "at").rglob("*"):
            try:
                if path.suffix in (".db", ".jsonl") or path.is_dir():
                    at = path.stat()
                    own.add(hashlib.sha256(json.dumps([os.path.realpath(path), [at.st_dev, at.st_ino]], separators=(",", ":"), ensure_ascii=False).encode()).hexdigest())
            except OSError:
                pass            # nobody may look there, or a link leads nowhere

    for side, program in (("br", shutil.which("br")), ("port", port)):
        place = base / "at" / "w"      # the same path for both, one behind the other: br's words can hold a digest of it
        (place / ".beads").mkdir(parents=True)
        (base / "at" / "home").mkdir()
        held = []
        if has_file:
            (place / ".beads/issues.jsonl").write_text(text)

        def put(kind, path, what):
            if kind == "--git":
                me = {"GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null"}
                me |= {f"GIT_{who}_{key}": v for who in ("AUTHOR", "COMMITTER") for key, v in (("DATE", path), ("NAME", "ann"), ("EMAIL", "ann@a.example"))}
                subprocess.run(["git", *shlex.split(what)], cwd=place, env=os.environ | me, capture_output=True, check=True)
                return
            to = place / path
            to.parent.mkdir(parents=True, exist_ok=True)
            if kind == "--gone":
                os.replace(to, base / f"gone-{len(list(base.iterdir()))}")
            elif kind == "--put":
                to.write_bytes(ESCAPE.sub(lambda m: ESCAPES[m[1]], what.replace("HERE/", f"{place}/")).encode(errors="surrogateescape"))
            elif kind == "--link":
                link = to.with_name("link.new")
                link.symlink_to(what)
                os.replace(link, to)
            elif kind == "--cut":
                os.truncate(to, int(what))
            elif kind == "--hard":
                (place / what).hardlink_to(to)
            elif kind == "--held":
                held.append(to.open("a"))
                fcntl.flock(held[-1], fcntl.LOCK_EX | fcntl.LOCK_NB)
            else:
                if not to.exists():
                    to.mkdir()
                to.chmod(int(what, 8))

        for one in place_it:
            put(*one)
        here = {k: v.replace("HERE", str(place)) for k, v in env.items()}
        if has_db:
            subprocess.run([shutil.which("br"), "list", "--json"], cwd=place, env=here, capture_output=True, check=True)
        if sql:
            con = sqlite3.connect(f"file:{place}/.beads/beads.db?mode=rw", uri=True)
            con.executescript(";".join(sql))
            con.execute("pragma wal_checkpoint(truncate)")
            con.close()
        for tree in hurt:
            if "=" not in tree:
                spoil(place / ".beads/beads.db", tree)
        if later is not None:
            (place / ".beads/issues.jsonl").write_text(later)
        if lost is not None:
            file, wal, index = (place / ".beads" / f"beads.db{end}" for end in ("", "-wal", "-shm"))
            con = sqlite3.connect(file)
            con.executescript(f"pragma journal_mode=wal; pragma wal_autocheckpoint=0; begin immediate; {lost or 'pragma user_version=19'}; commit")
            as_it_was = file.read_bytes(), wal.read_bytes(), index.read_bytes()
            con.close()
            file.write_bytes(as_it_was[0])
            wal.write_bytes(as_it_was[1] if lost else as_it_was[1][:32])
            index.unlink(missing_ok=True)
            if kind:
                index.write_bytes(an_index(kind, as_it_was[2]))
        if copied:
            shutil.copy2(place / ".beads/beads.db", place / ".beads/copy")
            os.replace(place / ".beads/copy", place / ".beads/beads.db")
        for words_first in first_before:
            subprocess.run([shutil.which("br"), *words_first], cwd=place, env=here, capture_output=True, timeout=60)
        for one in place_after:
            put(*one)
        for words_first in first:
            subprocess.run([shutil.which("br"), *words_first], cwd=place, env=here, capture_output=True, timeout=60)
        for one, _, tree in (tree.partition("=") for tree in hurt if "=" in tree):
            spoil(place / one, tree)
        here |= {k: v.replace("HERE", str(place)) for k, v in env_after.items()}
        said[side], plan, loud = [], "PLAN", []
        lonely = [] if (place / ".beads/beads.db").exists() else [p.name for p in (place / ".beads").glob("beads.db*")]
        own.clear()
        for run in runs:
            identities()
            done = bounded([program, *(plan if word == "PLAN" else word for word in run)], place, here, columns)
            identities()
            plan = found[1] if (found := PLAN.search(done.stdout)) else plan
            loud += [done.stdout, done.stderr]
            shown = WRITTEN.sub(r"\1HASH", mask(done.stdout)) if said[side] else mask(done.stdout)
            if {"--repair", "--fix"} & set(run):                                # and the port's has none, and doctor says so
                shown = BESIDE.sub(lambda m: m[1] or m[2], shown)
            if columns:
                shown = BAR_TIME.sub("TIME", FRAME.sub("", shown))
            said[side].append((done.returncode, shown, LOG.sub("", mask(done.stderr)) if VERBOSE & set(run) else mask(done.stderr)))
        for lock in held:
            lock.close()
        named = {path.rstrip(":.,;)") for path in re.findall(re.escape(str(place)) + r"/[^\s'\"`\\,;)]+", "\n".join(loud))}
        unmade[side] = {STAMP.sub("STAMP", path.removeprefix(str(place))) for path in named if not os.path.lexists(path)}      # asked before the masks, which hide such a name
        beads = place / ".beads"
        read = lambda f: text_of(beads / f, mask)
        aside = sorted(n for p in beads.glob(".br_recovery/*") if (n := STAMP.sub("PID", p.name)).split(".PID")[0] in lonely)     # what a database that is gone left behind
        shut = {}
        for top, folders, plain in os.walk(place):                              # what nobody may read or write: its mode is told, and then it is read
            for p in (pathlib.Path(top, name) for name in (*folders, *plain)):
                if not p.is_symlink() and (rights := p.stat().st_mode & 0o7777) & 0o600 != 0o600:
                    shut[STAMP.sub("STAMP", str(p.relative_to(place)))] = f"{rights:o}"
                    p.chmod(rights | (0o700 if p.is_dir() else 0o600))
        left[side] = {"rights": shut, "files": sorted(STAMP.sub("PID", p.name) for p in (beads.iterdir() if beads.is_dir() else ()) if not ENGINE.search(p.name)), "issues.jsonl": read("issues.jsonl"), "aside": aside,
                      **{f: read(f) for f in TEXTS}, "db": tables_of(beads / "beads.db", mask), "more": {}}
        others = {}
        for p in sorted(place.rglob("*")):                                      # other databases, and the trackers in other folders
            name = str(p.relative_to(place))
            if ".git/" in name or name == ".beads/beads.db" or ENGINE.search(name) or not p.is_file() or p.parent == beads and not a_database(p):
                continue
            content = tables_of(p, mask) if a_database(p) else mask(p.read_bytes().decode(errors="replace"))
            if p.name == "actions.jsonl":                                       # when each step of a repair began and ended
                content = DB_HASH.sub(r"\1HASH\2HASH", STEP.sub(r"\1N", re.sub(r'.*"path":"[^"]*\.db-(?:wal|shm|wal-cert|wal-cert-head)".*\n', "", content)))     # the port has no certificate of an engine
            others.setdefault(STAMP.sub("PID", name), []).append(content)
        for name, all_so in others.items():                                     # two runs of doctor have one name then, and br's order of them is chance
            left[side]["more"] |= {name + "'" * i: content for i, content in enumerate(sorted(all_so, key=repr))}
        (base / "at").rename(base / side)
        given = repr((text, later, words))
        names = new_ids(left[side], given)
        if "--dry-run" in rest:                                                 # it says ids that no tracker has
            loose = set(UNSTORED.findall(repr((said[side], left[side]["last-touched"])))) - set(names)
            names |= {id: f"DRYof{len(id)}" for id in sorted(loose, key=len, reverse=True) if id not in given}
        if names:
            said[side], left[side] = renamed(said[side], names), renamed(left[side], names)
            left[side]["issues.jsonl"] = "\n".join(sorted((left[side]["issues.jsonl"] or "").splitlines()))
            for db in (left[side]["db"] or {}, *(v for v in left[side]["more"].values() if isinstance(v, dict))):
                db |= {name: sorted(db[name]) for name in (*UNORDERED, "export_hashes") if name in db}
            left[side]["more"] = {name: "\n".join(sorted(v.splitlines())) if name.endswith("issues.jsonl") else v for name, v in left[side]["more"].items()}
    out = [f"only the port names {path}, and there is no such file" for path in sorted(unmade["port"] - unmade["br"])]
    for run, a, b in zip(runs, said["br"], said["port"]):
        if a != b and not a_minute_later(a, b):
            out += [f"answer of {shlex.join(run)}", *apart(a, b)]
    for what in ("rights", "files", "aside", "issues.jsonl", *TEXTS):
        a, b = left["br"][what], left["port"][what]
        if a != b:
            out += [what, *apart(a, b)]
    a, b = left["br"]["more"], left["port"]["more"]
    for name in sorted(set(a) | set(b)):
        if name not in a or name not in b:
            out.append(f"only {'br' if name in a else 'the port'} has {name}")
        elif isinstance(a[name], dict) and isinstance(b[name], dict):
            for t in sorted(set(a[name]) | set(b[name])):
                one, two = ((sorted if t in UNORDERED else list)(side[name].get(t) or []) for side in (a, b))
                if one != two:
                    out.append(f"{name}, table {t}: {len(one)} and {len(two)} rows")
                    out += [f"  br:   {str(r):.500}" for r in one if r not in two][:4] + [f"  port: {str(r):.500}" for r in two if r not in one][:4]
        elif a[name] != b[name]:
            out += [name, *apart(a[name], b[name])]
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
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired, sqlite3.Error, OSError) as error:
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



def number_in(path, field, unit):
    """a number of /proc in MB, or 0 where there is no such file"""
    try:
        with open(path) as f:
            return int(f.read().split()[field]) * unit / 1e6 if field >= 0 else next(int(line.split()[1]) * 1024 / 1e6 for line in f if line.startswith("MemAvailable"))
    except (OSError, StopIteration, IndexError, ValueError):
        return 0


def bounded(args, place, env, columns=0):
    """like subprocess.run, but a program that goes round in a loop is stopped after 60 s, or when it holds more than 256 MB (100 MB when the machine has less
    than 10 GB left), and its answer says so"""
    if columns:
        near, far = pty.openpty()
        fcntl.ioctl(far, termios.TIOCSWINSZ, struct.pack("HHHH", 50, columns, 0, 0))
        child = subprocess.Popen(args, cwd=place, env={k: v for k, v in env.items() if k not in ("NO_COLOR", "COLUMNS")} | {"TERM": "xterm-256color"}, stdin=far, stdout=far, stderr=far)
        os.close(far)
        parts = []

        def read_all():
            try:
                while part := os.read(near, 65536):
                    parts.append(part)
            except OSError:
                pass            # the terminal has nobody left at its other end
        reader = threading.Thread(target=read_all)
        reader.start()

        def answer(timeout=None):
            child.wait(timeout)
            reader.join()
            return b"".join(parts).decode(errors="replace"), ""
    else:
        child = subprocess.Popen(args, cwd=place, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, stdin=subprocess.DEVNULL, text=True, errors="replace")
        answer = child.communicate
    end, why = time.monotonic() + 60, None
    while True:
        try:
            said, complained = answer(timeout=0.5)
            break
        except subprocess.TimeoutExpired:
            holds, left = number_in(f"/proc/{child.pid}/statm", 1, 4096), number_in("/proc/meminfo", -1, 0)
            if holds > 256 or holds > 100 and left < 10_000:
                why = f"STOPPED: it held {holds:.0f} MB"
            elif time.monotonic() > end:
                why = "STOPPED: 60 seconds"
            if why:
                child.kill()
                said, complained = answer()
                break
    if columns:
        os.close(near)
    return subprocess.CompletedProcess(args, child.returncode, said, complained + why if why else complained)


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


if __name__ == "__main__":
    main()
