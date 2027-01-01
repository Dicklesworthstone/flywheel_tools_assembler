#!/usr/bin/env python3
"""editors.py: `config edit` of the installed br and of this port, side by side.

    python3 -I editors.py PORT [JOBS]

No recorded case runs an editor. Here stand-ins with the names of editors write down their name, their words and what they can read, and add a line to
the last of their words. Compared: both streams, the status, every file of the home folder and of the tracker (names, modes, bytes). First the forms of
EDITOR and VISUAL, then states of the settings' file and of HOME, then states of the tracker, where `br` takes its locks or doesn't.
Needs br 0.7.6 in PATH. exit: 0 all the same or not ported, 1 something differs, 2 wrong use
"""
import concurrent.futures
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

STAND_IN = """#!/bin/sh
{ echo "$0" | sed "s,.*/,,"; echo "n $#"; for a in "$@"; do printf "[%s]" "$a"; done; echo; echo "in $(head -c 5)"; } >> "$SAID"
echo out-of-editor; echo err-of-editor >&2
for last; do :; done
echo "# seen" >> "$last"
exit ${CODE:-0}
"""
ISSUE = '{"id":"a-1","title":"A-1","created_at":"2026-01-02T03:04:05Z","updated_at":"2026-01-02T03:04:05Z"}\n'
FORMS = {
    "none": {}, "vim": {"EDITOR": "vim"}, "path": {"EDITOR": "/usr/bin/nano"}, "words": {"EDITOR": "code --wait -n"},
    "quotes": {"EDITOR": "code --a 'b c' \"d \\\" e\" f\\ g '' #h"}, "open '": {"EDITOR": "vim 'a"}, 'open "': {"EDITOR": 'vim "a'},
    "blank": {"EDITOR": "   "}, "empty": {"EDITOR": ""}, "empty VISUAL": {"VISUAL": ""}, "VISUAL": {"VISUAL": "nano -w"},
    "both": {"EDITOR": "vim", "VISUAL": "nano"}, "no text": {"EDITOR": b"\xff", "VISUAL": "nano"}, "no text twice": {"EDITOR": b"\xff", "VISUAL": b"\xff"},
    "not known": {"EDITOR": "rm -rf"}, "sh": {"EDITOR": "sh -c 'x'"}, "upper": {"EDITOR": "VIM"}, ".EXE": {"EDITOR": "vim.EXE"},
    "Windows": {"EDITOR": "'C:\\x\\vim.exe'"}, "slash": {"EDITOR": "vim/"}, "dot": {"EDITOR": "x/vim/."}, "dots": {"EDITOR": "vim/.."},
    "spaces": {"EDITOR": "' vim '"}, "not there": {"EDITOR": "emacs"}, "no program": {"EDITOR": "micro"}, "killed": {"EDITOR": "hx"},
    "ended": {"EDITOR": "zed a"}, "status 3": {"EDITOR": "vim", "CODE": "3"}, "comment": {"EDITOR": "#vim"}, "comment behind": {"EDITOR": "vim #x\n y"},
    "line goes on": {"EDITOR": "vim\\\n a"}, "ends with \\": {"EDITOR": "vim a\\"}, "only \\": {"EDITOR": "\\"}, "letters": {"EDITOR": "vim ä 'ö ü'"},
    "vïm": {"EDITOR": "vïm"}, "no PATH": {"PATH": "", "EDITOR": "vim"}, "in quotes": {"EDITOR": 'vim "$a \\$b \\x \\` \\\\ c"'},
    "tabs": {"EDITOR": "vim\ta\n\tb"}, "-vim": {"EDITOR": "-vim"}, "empty first": {"EDITOR": "'' vim"}}
HOMES = ("old", "file old", "link", "dir", "nohome", "blocked", "shut", "unset", "empty", "mask", "nohome mask")
TRACKERS = ("tracker", "tracker jsonl", "tracker jsonl db", "tracker badyaml", "tracker badjson", "tracker yamldir", "tracker redirect", "tracker jsonldir",
            "tracker readonly", "tracker dir", "tracker jsonl athome")
OPTIONS = ([], ["--json"], ["-q"], ["--no-db"], ["--no-auto-flush"], ["--db", "no/.beads/x.db"])


def lay(d, state, br):
    """the two folders and the stand-ins, as STATE says; the environment"""
    home, work, tools = (pathlib.Path(d) / n for n in ("home", "work", "tools"))
    for p in (home, work, tools): p.mkdir()
    for name in ("vi", "vim", "nano", "code"): (tools / name).write_text(STAND_IN)
    (tools / "micro").write_text("no program")
    (tools / "hx").write_text("#!/bin/sh\nkill -9 $$\n"); (tools / "zed").write_text("#!/bin/sh\nkill -15 $$\n")
    for name in ("vi", "vim", "nano", "code", "hx", "zed"): (tools / name).chmod(0o755)
    env, beads = {"PATH": f"{tools}:/usr/bin:/bin", "HOME": str(home), "SAID": str(pathlib.Path(d) / "said")}, work / ".beads"
    if "tracker" in state: beads.mkdir(); (beads / "config.yaml").write_text("a: [\n" if "badyaml" in state else "issue_prefix: zz\n")
    if "jsonl" in state: (beads / "issues.jsonl").write_text(ISSUE)
    if "db" in state: subprocess.run([br, "list"], cwd=work, env=env, capture_output=True)
    if "badjson" in state: (beads / "metadata.json").write_text("{")
    if "yamldir" in state: (beads / "config.yaml").unlink(); (beads / "config.yaml").mkdir()
    if "redirect" in state: (beads / "redirect").write_text("../nowhere/.beads\n")
    if "jsonldir" in state: (beads / "issues.jsonl").mkdir()
    if "readonly" in state: beads.chmod(0o500)
    if "athome" in state: home = work; env["HOME"] = str(work)
    new, old = home / ".config/beads", home / ".config/bd"
    if "file" in state: new.mkdir(parents=True); (new / "config.yaml").write_text("a: b\n")
    if "old" in state: old.mkdir(parents=True); (old / "config.yaml").write_text("old: b\n")
    if "link" in state: new.mkdir(parents=True); (new / "config.yaml").symlink_to("x")
    if "dir" in state: (new / "config.yaml").mkdir(parents=True)
    if "blocked" in state: (home / ".config").write_text("x")
    if "nohome" in state: env["HOME"] = str(pathlib.Path(d) / "home/deep/er")
    if "shut" in state: home.chmod(0o500)
    if "unset" in state: del env["HOME"]
    if "empty" in state: env["HOME"] = ""
    return env, work


def seen(d):
    """every name below D, its mode, and what is in it"""
    out = []
    for top, folders, files in os.walk(d):
        for name in folders + files:
            p = os.path.join(top, name); rel = os.path.relpath(p, d)
            if rel.split("/")[0] == "tools" or ".br_recovery" in rel or ".db" in rel and "write" not in rel: continue       # br's database, from before
            body = open(p, "rb").read() if os.path.isfile(p) and os.access(p, os.R_OK) else b""
            out.append((re.sub(r"(\.br-[a-z-]+-)[0-9a-f]{8,}", r"\1X", rel), oct(os.lstat(p).st_mode), body.replace(d.encode(), b"HERE")))
    return sorted(out)


def one(job):
    name, more, state, options, programs = job; out = []
    for program in programs:
        with tempfile.TemporaryDirectory() as d:
            d = os.path.realpath(d); env, work = lay(d, state.split(), programs[0]); env.update(more)
            r = subprocess.run([program, *options, "config", "edit"], cwd=work, env=env, capture_output=True, input=b"input", umask=0o002 if "mask" in state else 0o022)
            for p in (work / ".beads", pathlib.Path(d) / "home"): p.exists() and p.chmod(0o755)
            tell = lambda b: re.sub(rb"'main' \(\d+\)", b"'main' (N)", b.replace(d.encode(), b"HERE"))
            out.append((r.returncode, tell(r.stdout), tell(r.stderr), seen(d)))
    return name, out


def main():
    if len(sys.argv) not in (2, 3): print(__doc__.split("\n\n")[1].strip()); return 2
    br = shutil.which("br"); programs = (br, os.path.abspath(sys.argv[1])); vim = {"EDITOR": "vim"}
    if not br: print("no br in PATH"); return 2
    jobs = [(f"EDITOR {n}: {s} {' '.join(o)}", e, s, o, programs) for n, e in FORMS.items() for s, o in (("", []), ("file tracker", ["--json"]))]
    jobs += [(f"{s} {' '.join(o)}", vim, s, o, programs) for s in HOMES + TRACKERS for o in OPTIONS]; count = {"the same": 0, "not ported": 0, "OTHER": 0}
    with concurrent.futures.ThreadPoolExecutor(int(sys.argv[2]) if len(sys.argv) > 2 else 8) as pool:
        for name, (a, b) in pool.map(one, jobs):
            what = "the same" if a == b else "not ported" if b[0] == 97 and b[2].endswith(b"this port doesn't do that yet\n") else "OTHER"; count[what] += 1
            if what == "OTHER":
                print("OTHER", name)
                for title, x, y in zip(("status", "answer", "complaint", "files"), a, b):
                    if x != y: print(f"  {title}\n    br:   {x!r}\n    port: {y!r}")
            elif what == "not ported": print("not ported:", name)
    print(", ".join(f"{v} {k}" for k, v in count.items())); return 1 if count["OTHER"] else 0


if __name__ == "__main__": sys.exit(main())
