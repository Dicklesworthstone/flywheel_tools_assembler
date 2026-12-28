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
WRONG    it answered, and otherwise than br, or a signal ended it, whatever the golden says. A bug, always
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
import collections
import json
import os
import pathlib
import queue
import re
import shlex
import subprocess
import sys
import tempfile
import types
from concurrent.futures import ThreadPoolExecutor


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

    # What is in the case's folder, before and behind the program: the wrapper compares the two if the program ends with 97.
    place_of_cases = os.environ.get("ORACLE_WS", "").rstrip("/")
    looks = bool(place_of_cases) and "GNU" in subprocess.run(["find", "--version"], capture_output=True, text=True).stdout
    listing = ("$(find \"$r\" ! -name '*.lock' \\( -type d -printf '%P d %m\\n' -o -printf '%P %y %m %s %T@ %l\\n' \\) 2>/dev/null | sort)"
               if looks else "none")
    root = f"r=$PWD\nwhile [ -n \"$r\" ] && [ \"${{r%/*}}\" != {shlex.quote(place_of_cases)} ]; do r=${{r%/*}}; done\n[ -n \"$r\" ] || r=$PWD\n" if looks else ""

    with tempfile.TemporaryDirectory() as folder:
        workers = queue.Queue()
        for number in range(args.jobs):
            place = pathlib.Path(folder, f"w{number}")
            place.mkdir()
            marker, wrapper = place / "missing", place / "br"
            for name, more in (("br", ""), ("br-no-db", "--no-db ")):
                (place / name).write_text(f"#!/bin/sh\nexport https_proxy=http://127.0.0.1:9 http_proxy=http://127.0.0.1:9\n{root}a={listing}\n{args.runner} {shlex.quote(str(program))} {more}\"$@\"\ns=$?\n"
                                                  f"[ $s -lt 126 ] || {{ echo died $s >> {shlex.quote(str(marker))}; exit $s; }}\n[ $s = 97 ] || exit $s\nb={listing}\n"
                                                  f"if [ \"$a\" = \"$b\" ]; then echo x; else echo touched; fi >> {shlex.quote(str(marker))}\nexit 7\n")
                (place / name).chmod(0o755)
            workers.put((marker, wrapper))

        def one(case):
            kind, text = run(case, "br")
            is_bug = text.startswith(("touched", "a signal", "over 60 s"))
            if kind in ("missing", "WRONG") and not is_bug and is_asked_without_database(case.arguments) and run(case, "br-no-db")[0] == "native":
                return "no_db", text
            return kind, text

        def run(case, name):
            marker, wrapper = workers.get()
            try:
                before = marker.stat().st_size if marker.exists() else 0
                got = lib.run([sys.executable, "-I", "legacy/oracle_port.py", str(wrapper.with_name(name))], case, 60)
                if marker.exists() and marker.stat().st_size > before and " " in marker.read_bytes()[before:].decode():
                    return "WRONG", f"a signal ended it, or it didn't start: status {marker.read_bytes()[before:].decode().split()[1]}"
                if marker.exists() and marker.stat().st_size > before:
                    return "missing", "touched" if marker.stat().st_size > before + len("x\n") else ""
            finally:
                workers.put((marker, wrapper))
            if got is None:
                return "WRONG", "over 60 s"
            golden = goldens[case.name]
            out = lib.unpack(golden["out"])
            text = lib.difference({"exit": golden["exit"], "out": out, "err": got["err"]}, got)
            if text and RECORDED_ON in out and RECORDED_ON not in got["out"] and not lib.difference(
                    {"exit": golden["exit"], "out": without_machine(out), "err": got["err"]}, {**got, "out": without_machine(got["out"])}):
                return "machine", ""
            return ("WRONG", text) if text else ("native", "")

        with ThreadPoolExecutor(args.jobs) as pool:
            answers = list(pool.map(one, asked))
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
