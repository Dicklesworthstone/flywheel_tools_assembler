"""native.py: which of br's captured cases this port answers, and whether any answer is wrong.

    python3 -I native.py --port PORT_FOLDER --skill SKILL_SCRIPTS --br BR [--runner WORDS] [--jobs N] [--command WORD[,WORD..]]
                         [--only TEXT] [--part I/N] [--show N] [--names FILE]

PORT_FOLDER is beads_rattle (cases.tsv, goldens.json, legacy/oracle_port.py), SKILL_SCRIPTS holds porting-to-rattle's cases.py.
What isn't ported yet ends with 97. The wrapper that this makes for each worker notes that in a file of its own, so a case that `br`
refuses with 7 can't pass because the port didn't try.

native   the same status and standard output as br's
missing  not ported yet: a gap, and work left to do
WRONG    it answered, and otherwise than br. A bug, always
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
import shlex
import sys
import tempfile
import types
from concurrent.futures import ThreadPoolExecutor


def command_of(arguments):
    words = [word for word in arguments if not word.startswith(("@", "-"))]
    return words[0] if words else "(none)"


def is_asked(arguments, wanted):
    words = [word for word in arguments if not word.startswith(("@", "-"))]
    return command_of(arguments) in wanted or " ".join(words[:2]) in wanted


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
    options.add_argument("--show", type=int, default=12)
    options.add_argument("--names", type=pathlib.Path, help="a file for one line per case: native, missing or WRONG, and its name")
    args = options.parse_args()
    # cases.py is a script: its definitions, without the call at its end.
    text = (args.skill / "cases.py").read_text(encoding="utf-8")
    lib = types.ModuleType("cases")
    lib.__file__ = str(args.skill / "cases.py")
    exec(compile(text[:text.index("\ndef main():")], lib.__file__, "exec"), lib.__dict__)
    program, names = args.br.resolve(), args.names and args.names.resolve()
    os.chdir(args.port)
    cases, goldens = lib.read_cases(pathlib.Path("cases.tsv")), lib.read_goldens(pathlib.Path("goldens.json"))["cases"]
    cases = [case for case in cases if not str(goldens.get(case.name, {}).get("err") or "").startswith("oracle:")]
    total = len(cases)
    wanted = set(args.command.split(",")) if args.command else None
    part, parts = map(int, args.part.split("/"))
    asked = [case for case in cases
             if case.name in goldens and args.only in case.name and (wanted is None or is_asked(case.arguments, wanted))]
    asked = asked[part::parts]
    if not asked:
        sys.exit("error: no case is left")

    with tempfile.TemporaryDirectory() as folder:
        workers = queue.Queue()
        for number in range(args.jobs):
            place = pathlib.Path(folder, f"w{number}")
            place.mkdir()
            marker, wrapper = place / "missing", place / "br"
            wrapper.write_text(f"#!/bin/sh\n{args.runner} {shlex.quote(str(program))} \"$@\"\ns=$?\n"
                               f"[ $s = 97 ] || exit $s\necho x >> {shlex.quote(str(marker))}\nexit 7\n")
            wrapper.chmod(0o755)
            workers.put((marker, wrapper))

        def one(case):
            marker, wrapper = workers.get()
            try:
                before = marker.stat().st_size if marker.exists() else 0
                got = lib.run([sys.executable, "-I", "legacy/oracle_port.py", str(wrapper)], case, 60)
                if marker.exists() and marker.stat().st_size > before:
                    return "missing", ""
            finally:
                workers.put((marker, wrapper))
            if got is None:
                return "WRONG", "over 60 s"
            golden = goldens[case.name]
            text = lib.difference({"exit": golden["exit"], "out": lib.unpack(golden["out"]), "err": got["err"]}, got)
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
        if kind == "WRONG" and shown < args.show:
            shown += 1
            print(f"WRONG {case.name} {json.dumps(case.arguments)[:200]}: {text[:300]}")
    for name, row in sorted(table.items(), key=lambda item: (-item[1]["native"], item[0])):
        if row["native"] or row["WRONG"]:
            print(f"{name:18} native {row['native']:6} missing {row['missing']:6} WRONG {row['WRONG']:5}")
    print(json.dumps({"native": counts["native"], "missing": counts["missing"], "wrong": counts["WRONG"], "asked": len(asked),
                      "all_cases": total}))
    return 1 if counts["WRONG"] else 0


if __name__ == "__main__":
    sys.exit(main())
