#!/usr/bin/env python3
"""beside.py: a command of this port while another SQLite connection has beads.db open. The recorded cases never have a second program.

    python3 -I beside.py PORT [--br BR] [--jobs N]            what each writes is there afterwards, and beads.db is still the same file
    python3 -I beside.py PORT [--br BR] [--jobs N] --kill     and killed at each system call that changes something (Linux, with strace)
    python3 -I beside.py PORT [--br BR] --power               and the power goes: what wasn't synced got to the disk only in part (Linux, with strace)

With --br the tracker is made by br, and br has to read and to write what the port leaves."""
import argparse
import collections
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

HOWS = ("nobody", "opened", "has read", "reads", "has written much")
WORDS = (["create", "new"], ["close", "@T1", "--reason", "done"], ["update", "@T1", "--title", "other"], ["label", "add", "@T1", "x"],
         ["comments", "add", "@T1", "text"], ["dep", "add", "@T1", "@T2"], ["delete", "@T1", "--force"], ["sync", "--flush-only"])
CALLS = "pwrite64,write,fsync,fdatasync,rename,renameat,renameat2,unlink,unlinkat,ftruncate,chmod,fchmod,mkdir,mkdirat"
STATE = ("select id, title, status, (select group_concat(label) from labels where issue_id = issues.id), "
         "(select count(*) from comments where issue_id = issues.id), (select count(*) from dependencies where issue_id = issues.id) from issues order by id")

say = argparse.ArgumentParser()
say.add_argument("port")
say.add_argument("--br")
say.add_argument("--jobs", type=int, default=4)
say.add_argument("--kill", action="store_true")
say.add_argument("--power", action="store_true")
arg = say.parse_args()
port = os.path.abspath(arg.port)
br = arg.br and os.path.abspath(os.path.expanduser(arg.br))
env = {k: v for k, v in os.environ.items() if not k.startswith(("BEADS", "BD_", "BR_"))}


def run(program, folder, *words):
    return subprocess.run([program, *words], cwd=folder, env=env, capture_output=True, text=True, timeout=90)


def one(job):
    """(how, words, which call is to be its last or None): what was wrong, and the calls it made"""
    how, words, stop = job
    folder = tempfile.mkdtemp(dir=top)
    shutil.copytree(base, folder, dirs_exist_ok=True)
    file, wrong, trace, other = folder + "/.beads/beads.db", [], folder + "/trace", None
    if words[0] == "sync":                      # with something to export
        run(port, folder, "create", "waits", "--no-auto-flush")
    inode = os.stat(file).st_ino
    try:
        if how != "nobody":
            other = sqlite3.connect(file, isolation_level=None, timeout=10)
            if how != "opened":
                other.execute(STATE).fetchall()
            if how == "has written much":       # more than SQLite lets a -wal get
                other.execute("pragma wal_autocheckpoint = 0")
                other.execute("update issues set description = hex(randomblob(600000))")
            if how == "reads":
                other.execute("begin")
                before = other.execute(STATE).fetchall()
        start = [port]
        if arg.kill:
            start = ["strace", "-qq", "-o", trace, "-e", "trace=" + CALLS] + (["-e", f"inject={stop[0]}:signal=KILL:when={stop[1]}"] if stop else []) + start
        got = subprocess.run(start + words, cwd=folder, env=env, capture_output=True, text=True, timeout=90)
        if not stop and got.returncode:
            wrong.append(f"exit {got.returncode}: {(got.stdout + got.stderr)[:120]!r}")
        if other:
            if how == "reads":
                if other.execute(STATE).fetchall() != before:
                    wrong.append("what the other one reads changed under it")
                other.execute("commit")
            other.execute("update issues set assignee = 'the other' where title = 'T3'")
            other.close()
        after = sqlite3.connect(file)
        state = after.execute(STATE).fetchall()
        if other and not after.execute("select count(*) from issues where assignee = 'the other'").fetchone()[0]:
            wrong.append("what the other one wrote is gone")
        after.close()
        if os.stat(file).st_ino != inode:
            wrong.append("another file is in its place")
        if not stop and state == first and words[0] != "sync":
            wrong.append("what the port wrote is gone")
        if stop and state != first and state != ends[how, *words] and words[0] not in ("create", "sync"):
            wrong.append("half of it is there")
        for program in filter(None, (br, port)):
            if run(program, folder, "list", "--all").returncode or run(program, folder, "create", "next").returncode:
                wrong.append(f"{os.path.basename(program)} can't go on")
        after = sqlite3.connect(file)
        whole = after.execute("pragma integrity_check").fetchone()[0]
        if whole != "ok":
            wrong.append("integrity_check: " + whole[:100])
        if not {i[0] for i in state} <= {i[0] for i in after.execute(STATE)}:
            wrong.append("an issue is gone")
        after.close()
    except (sqlite3.Error, subprocess.TimeoutExpired) as e:
        wrong.append(f"{type(e).__name__}: {e}")
    calls = collections.Counter(re.findall(r"^([a-z0-9]+)\(", open(trace).read(), re.M)) if arg.kill else {}
    shutil.rmtree(folder)
    return job, wrong, calls, None if wrong else state


CRASHED = """import os, sqlite3
c = sqlite3.connect(".beads/beads.db", isolation_level=None)
c.execute("update issues set title = title || ' one'")
c.execute("update issues set title = title || ' two', status = 'in_progress'")
os.abort()"""
FILES = ("beads.db", "beads.db-wal")
BLOCK = 4096


def files(folder):
    """by another process: closing a file here would give back the locks of this one's SQLite"""
    return {n: bytearray(subprocess.run(["cat", f"{folder}/.beads/{n}"], capture_output=True).stdout) for n in FILES}


def state(content):
    folder = tempfile.mkdtemp(dir=top)
    for n in FILES:
        open(f"{folder}/{n}", "wb").write(content[n])
    c = sqlite3.connect(folder + "/beads.db")
    try:
        return c.execute("pragma integrity_check").fetchone()[0], c.execute(STATE).fetchall()
    except sqlite3.Error as e:
        return repr(e), None
    finally:
        c.close()
        shutil.rmtree(folder)


def put(content, call):
    """a write, or with None a new length"""
    name, at, data = call
    f = content[name]
    end = at + len(data or b"")
    f.extend(bytes(max(0, end - len(f))))
    if data is None:
        del f[at:]
    else:
        f[at:end] = data


def in_part(disk, wait):
    """what may be on the disk while `wait` isn't synced: of one file the first blocks are missing, or the last ones, or a single one. The other has all or
    nothing. A new length is there as a whole, or not"""
    full = {n: bytearray(disk[n]) for n in FILES}
    for call in wait:
        put(full, call)
    for n in FILES:
        size, tail = len(full[n]), disk[n][len(full[n]):]
        old = (disk[n] + bytes(size))[:size]
        changed = [k for k in range(0, size, BLOCK) if full[n][k:k + BLOCK] != old[k:k + BLOCK]]
        some = sorted({len(changed) * i // 40 for i in range(40)}) if len(changed) > 40 else range(len(changed))
        for gone in [changed[:i + 1] for i in some] + [changed[i:] for i in some if i] + [[changed[i]] for i in some]:
            for others in (full, disk):
                for more in (b"", tail) if tail else (b"",):
                    now = {m: bytearray((full if m == n else others)[m]) for m in FILES}
                    for k in gone:
                        now[n][k:k + BLOCK] = old[k:k + BLOCK]
                    now[n] += more
                    yield now, f"without {len(gone)} of {len(changed)} blocks of {n}"
        if tail:
            yield {m: full[m] + (tail if m == n else b"") for m in FILES}, f"{n} still as long as before"


def power(before):
    """(what was wrong, how many states, how many syncs) if the power goes at a sync of the port's `create`, or behind it"""
    folder, other = tempfile.mkdtemp(dir=top), None
    shutil.copytree(base, folder, dirs_exist_ok=True)
    if before == "frames of a program that crashed":
        subprocess.run([sys.executable, "-c", CRASHED], cwd=folder, stderr=subprocess.DEVNULL)
    elif before != "nothing":
        other = sqlite3.connect(folder + "/.beads/beads.db", isolation_level=None)
        other.execute("update issues set title = title || ' one'")
        other.execute("update issues set title = title || ' two', status = 'in_progress'")
        if before == "a long -wal":
            other.execute("pragma wal_autocheckpoint = 0")
            other.execute("update issues set description = hex(randomblob(600000))")
        if before == "a -wal that begins anew":
            other.execute("pragma wal_checkpoint(restart)")
            other.execute("pragma cache_size = 3")
            other.execute("begin immediate")
            other.execute("update issues set description = hex(randomblob(50000))")
            other.execute("rollback")
            index = subprocess.run(["cat", folder + "/.beads/beads.db-shm"], capture_output=True).stdout
            if any(index[16:20]):
                return [f"{before}: it has frames that count, so this tests nothing"], 1, 0
    disk, trace = files(folder), folder + "/trace"
    if before != "nothing" and len(disk[FILES[1]]) <= 32:
        return [f"{before}: there are none, so this tests nothing"], 1, 0
    first = state(disk)
    got = subprocess.run(["strace", "-xx", "-s", "9000000", "-e", "trace=openat,pwrite64,ftruncate,fsync,fdatasync", "-o", trace, port, "create", "new"],
                         cwd=folder, env=env, capture_output=True, text=True)
    last = state(files(folder))
    if other:
        sees = other.execute(STATE).fetchall()
        other.execute("update issues set title = title || ' three'")
        whole = other.execute("pragma integrity_check").fetchone()[0]
        other.close()
        if sees != last[1] or whole != "ok" or any(not i[1].endswith("three") for i in state(files(folder))[1]):
            return [f"{before}: the other one doesn't see it, or can't go on: {whole[:80]}"], 1, 0
    if got.returncode or first[0] != "ok" or last[0] != "ok" or first == last:
        return [f"{before}: exit {got.returncode}, {got.stderr[:100]!r} {first[0]} {last[0]}"], 1, 0
    fd, wait, wrong, tried, syncs = {}, [], [], 0, 0
    for line in list(open(trace)) + ["the end"]:
        if m := re.match(r'openat\(.*"([^"]*)".* = (\d+)$', line):
            fd[m[2]] = bytes.fromhex(m[1].replace("\\x", "")).decode().split("/")[-1]
        elif (m := re.match(r'pwrite64\((\d+), "([^"]*)", \d+, (\d+)\)', line)) and fd.get(m[1]) in FILES:
            wait.append((fd[m[1]], int(m[3]), bytes.fromhex(m[2].replace("\\x", ""))))
        elif (m := re.match(r"ftruncate\((\d+), (\d+)\)", line)) and fd.get(m[1]) in FILES:
            wait.append((fd[m[1]], int(m[2]), None))
        elif line == "the end" or (m := re.match(r"f(?:data)?sync\((\d+)\)", line)) and fd.get(m[1]) in FILES:
            for now, how in in_part(disk, wait):
                s = state(now)
                tried += 1
                if s[0] != "ok" or s[1] not in (first[1], last[1]):
                    wrong.append(f"{before}, sync {syncs}, {how}: {s[0][:80]}")
            if line != "the end":
                syncs += 1
                for call in [w for w in wait if w[0] == fd[m[1]]]:
                    put(disk, call)
                wait = [w for w in wait if w[0] != fd[m[1]]]
    return wrong, tried, syncs


with tempfile.TemporaryDirectory() as top, ThreadPoolExecutor(arg.jobs) as pool:
    base = top + "/base"
    os.mkdir(base)
    run(br or port, base, "init", "--prefix", "zz")
    for i in range(4):
        run(br or port, base, "create", f"T{i}")
    c = sqlite3.connect(base + "/.beads/beads.db")
    first = c.execute(STATE).fetchall()
    c.close()
    ids = {i[1]: i[0] for i in first}
    words = [[ids[w[1:]] if w[0] == "@" else w for w in line] for line in WORDS]
    good = bad = 0
    ends, stops = {}, []
    if arg.power:
        words = []
        for before in ("nothing", "frames of a program that crashed", "a -wal that begins anew", "frames of a program that is there", "a long -wal"):
            wrong, tried, syncs = power(before)
            good, bad = good + tried - len(wrong), bad + len(wrong)
            print(f"{before}: {tried} states at {syncs} syncs, {len(wrong)} bad", *wrong[:4], sep="\n    ", flush=True)
    for (how, line, _), wrong, calls, state in pool.map(one, [(h, w, None) for w in words for h in HOWS]):
        good, bad = good + (not wrong), bad + bool(wrong)
        ends[how, *line] = state
        stops += [(how, line, (c, n)) for c in calls for n in range(1, calls[c] + 1)]
        if wrong:
            print(how, line, wrong, flush=True)
    print(f"{good} {'states' if arg.power else 'commands'} good, {bad} bad", flush=True)
    if arg.kill:
        good = 0
        for (how, line, stop), wrong, _, _ in pool.map(one, stops):
            good, bad = good + (not wrong), bad + bool(wrong)
            if wrong:
                print(how, line, "stopped at", *stop, wrong, flush=True)
        print(f"{good} of {len(stops)} places to stop good")
raise SystemExit(bad > 0)
