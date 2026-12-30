#!/usr/bin/env python3
"""process.py BR PORT [--jobs N] [KIND..]: what surrounds a run, which neither the captured cases nor pairs.py can show. Each command runs with BR
and with PORT in a tracker of its own, and status (or signal), both outputs and the counted rows have to be the same. The kinds:

  full      standard output is /dev/full (Linux only)
  pipe      nobody reads the pipe that is standard output
  readonly  standard output is only open for reading
  closed    standard input, output and error are closed, one after the other
  gone      the working folder was deleted, below a tracker
  name      the program is called by other names, which its usage lines repeat
  busy      another process has the lock of issues.jsonl, all the time or for 0.7 seconds, and the database has lost its table metadata

A command that changes something and can't print its text has exported issues.jsonl already in the port, and in br it hasn't: the rows of
dirty_issues aren't compared for these. Prints what differs and the sums. The exit status is 1 if anything differs; 97 is a gap and no difference."""
import argparse
import concurrent.futures
import fcntl
import glob
import os
import re
import sqlite3
import subprocess
import sys
import tempfile
import threading

NOW = "2026-01-02T03:04:05Z"
READS = "list|list --json|list --format toon|list --format csv|show zz-1 --json|show zz-none --json|show zz-none|stats|stats --json|config list|config schema|" \
        "sync --status --json|sync --merge --flush-only|sync --rebuild|version|--version|completions bash|doctor --quick --json|agents|nonsense|where|count|lint"
WRITES = "create Two|create Two --json|update zz-1 -p 0 --json|comments add zz-1 hi|q Two|close zz-1 --json|sync --flush-only"
USAGE = "|--help|-h|list --help|help list|help help|dep help help|dep|dep add|nonsense|list --nix|create --priority 9 x|robot-docs|audit log|query save|--db"
NAMES = ["bd", "br", "br-old", "two words", "b\u00e9", "-x", "usage", "bad\udcff"]
JOBS = [(kind, command, "") for kind in ("full", "pipe", "readonly", "gone") for command in (READS + "|" + WRITES).split("|")]
JOBS += [("closed", command, which) for which in ("0<&-", "1>&-", "2>&-", "0<&- 1>&- 2>&-") for command in ("list", "create Two", "comments add zz-1 -f -", "show zz-none", "sync --flush-only")]
JOBS += [("busy", "--lock-timeout 300 " + command, "") for command in ("doctor --repair", "doctor --repair --json", "doctor --repair --dry-run", "sync --flush-only --force")]
JOBS += [("busy", command, "0.7") for command in ("doctor --repair --dry-run", "doctor --repair --quiet", "--lock-timeout 5000 doctor --repair --quiet")]
JOBS += [("name", command, name) for name in NAMES for command in USAGE.split("|")]


def masked(data, folder):
    text = (data or b"").decode("latin1").replace(folder, "FOLDER")
    text = re.sub(r"\d{4}-\d\d-\d\dT[\d:.]+(Z|\+00:00)?", "<time>", text)
    text = re.sub(r"\bis \d+s old\b", "is <age> old", text)
    text = re.sub(r"\d{8}T\d{6}Z__[0-9a-f]{6}", "<run>", text)
    text = re.sub(r"\(\d+\) panicked", "(<pid>) panicked", re.sub("sha256=[0-9a-f]{64}", "sha256=#", text))
    return re.sub(r"\bzz-(?!none\b)[a-z0-9]{3,}\b", "<new id>", text)


def rows(tracker, is_cut):
    try:
        with sqlite3.connect(tracker + "/beads.db") as db:
            tables = ("issues", "events", "comments") + (() if is_cut else ("dirty_issues",))
            return [db.execute(f"select count(*) from {t}").fetchone()[0] for t in tables]
    except sqlite3.Error as error:
        return str(error)


def run(br, program, job):
    kind, command, more = job
    with tempfile.TemporaryDirectory() as folder:
        folder = os.path.realpath(folder)
        os.mkdir(folder + "/.beads")
        surroundings = {"HOME": "/nonexistent", "PATH": "/usr/bin:/bin", "BD_ACTOR": "ann"}
        with open(folder + "/.beads/issues.jsonl", "w", encoding="utf-8") as file:
            for i in range(1, 400 if kind == "pipe" else 4):
                file.write(f'{{"id":"zz-{i}","title":"Number {i}","status":"open","priority":{i % 5},"issue_type":"task","created_at":"{NOW}","updated_at":"{NOW}"}}\n')
        with open(folder + "/.beads/config.yaml", "w", encoding="utf-8") as file:
            file.write("issue_prefix: zz\n")
        subprocess.run([br, "list"], cwd=folder, env=surroundings, capture_output=True, check=True)
        words, out, given = [program, *command.split()], subprocess.PIPE, None
        held = []
        if kind == "busy":
            subprocess.run([br, "sync", "--flush-only", "--force"], cwd=folder, env=surroundings, capture_output=True, check=True)
            subprocess.run([sys.executable, "-I", "-c", "import sqlite3, sys; db = sqlite3.connect(sys.argv[1]); db.execute('drop table metadata'); db.commit()",
                            folder + "/.beads/beads.db"], check=True)
            held = [open(name, "r+", encoding="utf-8") for name in glob.glob(folder + "/.beads/.br-jsonl-write-*.lock")]
            assert held, "br names this lock in another way now"
            for file in held:
                fcntl.flock(file, fcntl.LOCK_EX)
            if more:
                threading.Timer(float(more), lambda: [file.close() for file in held]).start()
        if kind == "full":
            out = given = os.open("/dev/full", os.O_WRONLY)
        elif kind == "readonly":
            out = given = os.open(os.devnull, os.O_RDONLY)
        elif kind == "pipe":
            reader, given = os.pipe()
            os.close(reader)
            out = given
        elif kind == "gone":
            words = ["bash", "-c", 'mkdir gone && cd gone && rmdir ../gone && exec "$@"', "bash", *words]
        elif kind == "closed":
            words = ["bash", "-c", 'exec "$@" ' + more, "bash", *words]
        elif kind == "name":
            words[0] = more
        try:
            done = subprocess.run(words, executable=program if kind == "name" else None, cwd=folder, env=surroundings, stdin=None if kind == "closed" else subprocess.DEVNULL,
                                  stdout=out, stderr=subprocess.PIPE, timeout=120)
        finally:
            if given is not None:
                os.close(given)
            if not more:
                for file in held:
                    file.close()
        return done.returncode, masked(done.stdout, folder), masked(done.stderr, folder), rows(folder + "/.beads", kind in ("full", "pipe", "readonly") or "1>&-" in more)


def main():
    options = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    options.add_argument("br")
    options.add_argument("port")
    options.add_argument("kinds", nargs="*")
    options.add_argument("--jobs", type=int, default=4)
    given = options.parse_args()
    br, port = os.path.abspath(given.br), os.path.abspath(given.port)
    jobs = [job for job in JOBS if (not given.kinds or job[0] in given.kinds) and (job[0] != "full" or os.path.exists("/dev/full"))]
    same = gaps = 0
    with concurrent.futures.ThreadPoolExecutor(given.jobs) as pool:
        for job, (theirs, ours) in zip(jobs, pool.map(lambda job: (run(br, br, job), run(br, port, job)), jobs)):
            same += theirs == ours
            gaps += theirs != ours and ours[0] == 97
            if theirs != ours:
                print("GAP  " if ours[0] == 97 else "OTHER", ascii(job), "" if ours[0] == 97 else f"\n  br   {ascii(theirs)[:600]}\n  port {ascii(ours)[:600]}")
    print(len(jobs), "runs:", same, "the same,", gaps, "gaps,", len(jobs) - same - gaps, "different")
    return len(jobs) != same + gaps


if __name__ == "__main__":
    sys.exit(main())
