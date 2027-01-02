"""native.py: which of br's captured cases this port answers, and whether any answer is wrong.

    python3 -I native.py --port PORT_FOLDER --skill SKILL_SCRIPTS --br BR [--runner WORDS] [--jobs N] [--command WORD[,WORD..]]
                         [--only TEXT] [--part I/N] [--show N] [--names FILE]

PORT_FOLDER is beads_rattle (cases.tsv, goldens.json, legacy/oracle_port.py), SKILL_SCRIPTS holds porting-to-rattle's cases.py.
What isn't ported yet ends with 97. The wrapper that this makes for each worker notes that in a file of its own, so a case that `br`
refuses with 7 can't pass because the port didn't try.

native   the same status and standard output as br's
missing  not ported yet: a gap, and work left to do
touched  of the missing ones, those where the port gave up only after it had written, made or renamed something (locks aside). A bug, always.
         Counted where `find` is GNU's and ORACLE_WS is set, else null
WRONG    it answered, and otherwise than br, or a signal ended it, or it says that it kept a copy where there is none, whatever the golden says. A bug, always. Only where br panics the port has to
         end by the same signal, with the same words: that is compared as any other error
machine  the golden names the machine that it was recorded on (x86_64-unknown-linux-gnu), and the port, built for another one, names its own.
         But for that name, and the width of the blanks and lines around it, both are the same. Not compared with a br of that machine
no_db    beads_rattle's oracle ran br with --no-db where `ready` or `blocked` is the first word, and the case doesn't say so. The port is asked
         without it, as people ask. If that isn't the golden's answer, but the one with --no-db is, then the golden says nothing of the plain
         command: it isn't native, and has to be compared beside br (pairs.py). --names lists these
The goldens were recorded without a network, so the port has none here: its curl gets a proxy that isn't there.
These numbers say nothing about standard error: the oracle drops it, so the goldens have none. beads_rattle's legacy/errors_gate.py compares it.
A golden whose error begins with `oracle:` holds a word that the oracle itself refuses: no program ran, so the case is left out.
--command takes the first word, or two (`dep add`). The last line is JSON. exit: 0 nothing wrong, 1 something is, 2 wrong use
"""
import argparse
import base64
import collections
import contextlib
import gzip
import hashlib
import importlib.util
import io
import json
import multiprocessing
import os
import pathlib
import re
import select
import shlex
import signal
import stat
import struct
import subprocess
import sys
import tempfile
import termios
import time
import types
from concurrent.futures import ProcessPoolExecutor

_PANIC = re.compile(rb"\nthread 'main' \(\d+\) panicked at [/\w.-]+\.rs:\d+:\d+:\n.+\nnote: run with `RUST_BACKTRACE=1`[^\n]*\n\Z", re.S)


def command_of(arguments):
    words = [word for word in arguments if not word.startswith(("@", "-"))]
    return words[0] if words else "(none)"


RECORDED_ON = b"x86_64-unknown-linux-gnu"
MACHINE = re.compile(rb"(x86_64|aarch64)-(unknown-linux-gnu|apple-darwin)")


def without_machine(out):
    """An answer without the machine's name, and without the width that a panel has for it"""
    return re.sub(rb" +", b" ", re.sub(rb"(\xe2\x94\x80)+", b"-", MACHINE.sub(b"MACHINE", out)))


def is_asked(arguments, wanted):
    words = [word for word in arguments if not word.startswith(("@", "-"))]
    return command_of(arguments) in wanted or " ".join(words[:2]) in wanted


def is_asked_without_database(arguments):
    """oracle.py's own rule for br: --no-db where the first word behind the @WORDS is one of these two"""
    words = [word for word in arguments if not word.startswith("@")]
    return bool(words) and words[0] in ("ready", "blocked")


class _CaseTimeout(Exception):
    pass


class _BytesIOStream:
    def __init__(self, initial=b""):
        self.buffer = io.BytesIO(initial)

    def write(self, text):
        self.buffer.write(text.encode("utf-8", "surrogateescape"))

    def flush(self):
        pass


def _snapshot(root):
    items = []
    for dp, dns, fns in os.walk(root):
        dns.sort()
        rel_d = os.path.relpath(dp, root)
        if rel_d != ".":
            try:
                st = os.lstat(dp)
                items.append((rel_d, "d", st.st_mode & 0o7777))
            except OSError:
                pass
        for fn in sorted(fns):
            if fn.endswith(".lock"):
                continue
            p = os.path.join(dp, fn)
            try:
                st = os.lstat(p)
            except OSError:
                continue
            rel = os.path.relpath(p, root)
            if stat.S_ISLNK(st.st_mode):
                try:
                    lnk = os.readlink(p)
                except OSError:
                    lnk = ""
                items.append((rel, "l", st.st_mode & 0o7777, st.st_size, st.st_mtime_ns, lnk))
            else:
                items.append((rel, "f" if stat.S_ISREG(st.st_mode) else "o", st.st_mode & 0o7777, st.st_size, st.st_mtime_ns))
    return items


def _case_root(cwd, place_of_cases):
    if not place_of_cases or not cwd:
        return cwd
    r = cwd
    while r and os.path.dirname(r) != place_of_cases:
        parent = os.path.dirname(r)
        if parent == r:
            return cwd
        r = parent
    return r or cwd


_KEPT = re.compile(rb"(?:retained|preserved|kept) (?:at|in) '?(/[^\s'\"\\]+)")
_ASIDE = re.compile(rb"/\.tmp[0-9A-Za-z]{6}/snapshot\.db")     # br's look at a database goes to a folder in /tmp, which br takes away itself. What its engine keeps there is gone behind br, too


def _not_kept(run):
    """the first path at which this run says it kept something, and where there is nothing; else None. The goldens' comparison masks such names"""
    for path in _KEPT.findall((run.stdout or b"") + b"\n" + (run.stderr or b"")):
        if not os.path.lexists(path.rstrip(b":.,;)")) and not _ASIDE.search(path):
            return path.decode(errors="replace")


_W = {}


def _init_worker(port_dir, skill_dir, program_str, runner_str, place_of_cases):
    os.chdir(port_dir)
    text = (pathlib.Path(skill_dir) / "cases.py").read_text(encoding="utf-8")
    lib = types.ModuleType("cases")
    lib.__file__ = str(pathlib.Path(skill_dir) / "cases.py")
    exec(compile(text[:text.index("\ndef main():")], lib.__file__, "exec"), lib.__dict__)

    oracle_path = str(pathlib.Path(port_dir, "legacy/oracle.py").resolve())
    spec = importlib.util.spec_from_file_location("oracle", oracle_path)
    oracle = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(oracle)

    db_json_path = pathlib.Path(port_dir, "legacy/databases/databases.json")
    db_raw = None
    db_cache = {}

    def cached_stored(name):
        nonlocal db_raw
        if name in db_cache:
            return db_cache[name]
        if db_raw is None:
            db_raw = json.loads(db_json_path.read_text(encoding="utf-8")) if db_json_path.is_file() else {}
        stem, _, expected = name.partition("@")
        kind, _, file = stem.partition("/")
        data = gzip.decompress(base64.b64decode(db_raw[kind][file].removeprefix("gz:"), validate=True))
        if len(expected) < 8 or not hashlib.sha256(data).hexdigest().startswith(expected):
            sys.exit(f"oracle: the database file {stem} isn't the one of the case")
        db_cache[name] = data
        return data

    oracle.stored = cached_stored
    runner_parts = shlex.split(runner_str) if runner_str else []
    state = {"no_db": False, "runs": [], "missing": "", "died": None, "claims": None}

    def run_cmd(command, cwd, env, stdin_arg=None, is_tty=False):
        real_cmd = [*runner_parts, program_str, *(["--no-db"] if state["no_db"] else []), *command[1:]]
        env2 = dict(env)
        env2["https_proxy"] = "http://127.0.0.1:9"
        env2["http_proxy"] = "http://127.0.0.1:9"
        root = _case_root(cwd, place_of_cases) if place_of_cases else None
        snap_before = _snapshot(root) if root else None
        if is_tty:
            master, slave = os.openpty()
            fcntl_mod = oracle.fcntl
            fcntl_mod.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
            with tempfile.TemporaryFile() as errors:
                proc = subprocess.Popen(real_cmd, cwd=cwd, env=env2, stdin=subprocess.DEVNULL, stdout=slave, stderr=errors, start_new_session=True)
                os.close(slave)
                chunks, deadline = [], time.monotonic() + 60.0
                while True:
                    rem = deadline - time.monotonic()
                    if rem <= 0:
                        with contextlib.suppress(ProcessLookupError, PermissionError):
                            os.killpg(proc.pid, signal.SIGKILL)
                        os.close(master)
                        proc.wait()
                        raise _CaseTimeout()
                    rlist, _, _ = select.select([master], [], [], rem)
                    if not rlist:
                        continue
                    try:
                        data = os.read(master, 65536)
                    except OSError:
                        break
                    if not data:
                        break
                    chunks.append(data)
                os.close(master)
                try:
                    rc = proc.wait(timeout=max(1.0, deadline - time.monotonic()))
                except subprocess.TimeoutExpired:
                    with contextlib.suppress(ProcessLookupError, PermissionError):
                        os.killpg(proc.pid, signal.SIGKILL)
                    proc.wait()
                    raise _CaseTimeout()
                errors.seek(0)
                run = subprocess.CompletedProcess(command, rc, b"".join(chunks), errors.read())
        else:
            proc = subprocess.Popen(real_cmd, cwd=cwd, env=env2,
                                    stdin=subprocess.DEVNULL if stdin_arg is None else subprocess.PIPE,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True)
            try:
                out, err = proc.communicate(stdin_arg, timeout=60)
            except subprocess.TimeoutExpired:
                with contextlib.suppress(ProcessLookupError, PermissionError):
                    os.killpg(proc.pid, signal.SIGKILL)
                proc.communicate()
                raise _CaseTimeout()
            run = subprocess.CompletedProcess(command, proc.returncode, out, err)
        rc = run.returncode
        if rc == -signal.SIGABRT and _PANIC.match(run.stderr or b""):
            # An error like any other: br panics there, too, or the golden says otherwise. No crash of this program says these words
            run = subprocess.CompletedProcess(command, 7, run.stdout, run.stderr)
        elif rc < 0 or rc >= 126:
            state["died"] = rc if rc >= 0 else 128 - rc
        elif rc != 97 and (path := _not_kept(run)):
            state["claims"] = path
        elif rc == 97:
            snap_after = _snapshot(root) if root else None
            state["missing"] = "touched" if (root and snap_before != snap_after) else "x"
            run = subprocess.CompletedProcess(command, 7, run.stdout, run.stderr)
        state["runs"].append((command, run, cwd))
        return run

    class _Keep:
        def __getattr__(self, name):
            return getattr(subprocess, name)

        def run(self, command, **kw):
            return run_cmd(command, kw.get("cwd"), kw.get("env") or {}, kw.get("input"), False)

    oracle.subprocess = _Keep()
    oracle.terminal = lambda command, place, env: run_cmd(command, place, env, None, True)
    _W.update(lib=lib, oracle=oracle, oracle_path=oracle_path, program=program_str, state=state)


def _run_one_mode(arguments, stdin_bytes, golden_exit, golden_out, use_no_db):
    lib, oracle, state = _W["lib"], _W["oracle"], _W["state"]
    state["no_db"] = use_no_db
    state["runs"].clear()
    state["missing"] = ""
    state["died"] = state["claims"] = None
    old_argv, old_in, old_out, old_err = sys.argv, sys.stdin, sys.stdout, sys.stderr
    out_stream, err_stream = _BytesIOStream(), _BytesIOStream()
    sys.argv = [_W["oracle_path"], "--port", _W["program"], *arguments]
    sys.stdin = _BytesIOStream(stdin_bytes)
    sys.stdout = out_stream
    sys.stderr = err_stream
    status = 0
    try:
        oracle.main()
    except _CaseTimeout:
        return "WRONG", "over 60 s"
    except SystemExit as e:
        status = 0 if e.code is None else e.code
    finally:
        sys.argv, sys.stdin, sys.stdout, sys.stderr = old_argv, old_in, old_out, old_err
    if state["died"] is not None:
        return "WRONG", f"a signal ended it, or it didn't start: status {state['died']}"
    if state["claims"] is not None:
        return "WRONG", f"it says that it kept a copy, and there is none: {state['claims']}"
    if state["missing"]:
        return "missing", "touched" if state["missing"] == "touched" else ""
    data = out_stream.buffer.getvalue()
    err_data = err_stream.buffer.getvalue()
    if not isinstance(status, int):
        got = {"exit": 1, "out": data, "err": (str(status) + "\n").encode("utf-8", "replace")}
    else:
        mine = [r for r in state["runs"] if r[2]]
        final_out, final_status = data, status
        if mine:
            command, run, _ = mine[-1]
            shown = run.stdout if isinstance(run.stdout, bytes) else b""
            if data.startswith(shown) and status == run.returncode:
                after = data[len(shown):]
                cargs = list(command[3:])
                words = oracle.command_words(cargs)
                if status == 5 and words == ("dep", "cycles") and not oracle.reports_error(run):
                    final_out, final_status = shown, 5
                elif status == 3 and words[:1] == ("close",) and oracle.is_partly_closed(run):
                    final_out, final_status = shown + after, 3
                elif 0 < status < 100 and status != 2 and not oracle.is_settled(cargs) and not oracle.reports_error(run):
                    final_out, final_status = shown + after, status
                elif status:
                    final_out = after
                    final_status = 2 if status == 2 and not shown and not oracle.reports_error(run) else 7
                else:
                    final_out, final_status = shown + after, 0
        got = {"exit": final_status, "out": final_out, "err": err_data}
    out = lib.unpack(golden_out)
    text = lib.difference({"exit": golden_exit, "out": out, "err": got["err"]}, got)
    if text and RECORDED_ON in out and RECORDED_ON not in got["out"] and not lib.difference(
            {"exit": golden_exit, "out": without_machine(out), "err": got["err"]}, {**got, "out": without_machine(got["out"])}):
        return "machine", ""
    return ("WRONG", text) if text else ("native", "")


def _eval_case(item):
    arguments, stdin_bytes, golden_exit, golden_out = item
    kind, text = _run_one_mode(arguments, stdin_bytes, golden_exit, golden_out, False)
    is_bug = text.startswith(("touched", "a signal", "over 60 s"))
    if kind in ("missing", "WRONG") and not is_bug and is_asked_without_database(arguments):
        if _run_one_mode(arguments, stdin_bytes, golden_exit, golden_out, True)[0] == "native":
            return "no_db", text
    return kind, text


def main():
    sys.stdout.reconfigure(errors="backslashreplace")   # some cases have words that are no UTF-8
    options = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    options.add_argument("--port", type=pathlib.Path, required=True)
    options.add_argument("--skill", type=pathlib.Path, required=True)
    options.add_argument("--br", type=pathlib.Path, required=True)
    options.add_argument("--runner", default="")
    options.add_argument("--jobs", type=int, default=16)
    options.add_argument("--command", default="")
    options.add_argument("--only", default="")
    options.add_argument("--part", default="0/1")
    options.add_argument("--cases", type=pathlib.Path, help="only the cases that this file names, such as the wrong ones of an earlier run")
    options.add_argument("--show", type=int, default=12)
    options.add_argument("--names", type=pathlib.Path, help="a file for one line per case: native, missing or WRONG, and its name")
    args = options.parse_args()
    # cases.py is a script: its definitions, without the call at its end.
    text = (args.skill / "cases.py").read_text(encoding="utf-8")
    lib = types.ModuleType("cases")
    lib.__file__ = str(args.skill / "cases.py")
    exec(compile(text[:text.index("\ndef main():")], lib.__file__, "exec"), lib.__dict__)
    if args.names and len(args.names.parts) == 1:
        options.error("--names writes a file: give its path with the folder, not a case's name (--only TEXT chooses cases)")
    program, names = args.br.resolve(), args.names and args.names.resolve()
    named = set(args.cases.read_text(encoding="utf-8", errors="surrogateescape").split()) if args.cases else None
    os.chdir(args.port)
    cases, goldens = lib.read_cases(pathlib.Path("cases.tsv")), lib.read_goldens(pathlib.Path("goldens.json"))["cases"]
    cases = [case for case in cases if not str(goldens.get(case.name, {}).get("err") or "").startswith("oracle:")]
    total = len(cases)
    wanted = set(args.command.split(",")) if args.command else None
    part, parts = map(int, args.part.split("/"))
    asked = [case for case in cases
             if case.name in goldens and args.only in case.name and (wanted is None or is_asked(case.arguments, wanted))
             and (named is None or case.name in named)]
    asked = asked[part::parts]
    if not asked:
        sys.exit("error: no case is left")

    # What is in the case's folder, before and behind the program: each worker compares snapshots if the program ends with 97.
    place_of_cases = os.environ.get("ORACLE_WS", "").rstrip("/")
    looks = bool(place_of_cases)
    port_dir, skill_dir = str(args.port.resolve()), str(args.skill.resolve())
    items = [(c.arguments, c.input, goldens[c.name]["exit"], goldens[c.name]["out"]) for c in asked]
    n_workers = max(1, min(args.jobs, len(items)))
    if n_workers == 1 or len(items) <= 16:
        _init_worker(port_dir, skill_dir, str(program), args.runner, place_of_cases)
        answers = [_eval_case(it) for it in items]
    else:
        chunk = max(1, min(64, len(items) // (n_workers * 4)))
        with ProcessPoolExecutor(max_workers=n_workers, initializer=_init_worker,
                                 initargs=(port_dir, skill_dir, str(program), args.runner, place_of_cases)) as pool:
            answers = list(pool.map(_eval_case, items, chunksize=chunk))
    if names:
        names.write_text("".join(f"{kind}\t{case.name}\n" for case, (kind, _) in zip(asked, answers)))
    table = collections.defaultdict(collections.Counter)
    counts, shown = collections.Counter(), 0
    for case, (kind, text) in zip(asked, answers):
        table[command_of(case.arguments)][kind] += 1
        counts[kind] += 1
        if kind == "missing" and text:
            counts["touched"] += 1
            if counts["touched"] <= args.show:
                print(f"TOUCHED {case.name} {json.dumps(case.arguments)[:200]}: ended with 97, and left something else than it found")
        if kind == "WRONG" and shown < args.show:
            shown += 1
            print(f"WRONG {case.name} {json.dumps(case.arguments)[:200]}: {text[:300]}")
    for name, row in sorted(table.items(), key=lambda item: (-item[1]["native"], item[0])):
        if row["native"] or row["WRONG"] or row["machine"]:
            print(f"{name:18} native {row['native']:6} missing {row['missing']:6} WRONG {row['WRONG']:5}" + (f" machine {row['machine']}" if row["machine"] else ""))
    print(json.dumps({"native": counts["native"], "missing": counts["missing"], "wrong": counts["WRONG"],
                      "machine": counts["machine"], "no_db": counts["no_db"], "touched": counts["touched"] if looks else None, "asked": len(asked),
                      "all_cases": total}))
    return 1 if counts["WRONG"] or counts["touched"] else 0


if __name__ == "__main__":
    sys.exit(main())
