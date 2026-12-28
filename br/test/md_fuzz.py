"""md_fuzz.py BR PORT FOLDER [COUNT [SEED [KIND]]]: one tracker with COUNT issues whose descriptions are Markdown, and `show ID` of both programs on a
terminal (a pty of 100 columns, or COLUMNS). KIND: plain (what people write), odd (anything), wild (a soup of signs, within containers), files (pieces of README.md files of the crates
on this machine). COLUMNS=N: the terminal's width. Prints the sums, and the shortest descriptions that differ. FOLDER must be new."""
import concurrent.futures as futures
import fcntl
import json
import os
import pathlib
import pty
import random
import struct
import subprocess
import sys
import termios

br, port, folder = sys.argv[1], sys.argv[2], pathlib.Path(sys.argv[3])
count = int(sys.argv[4]) if len(sys.argv) > 4 else 200
seed = int(sys.argv[5]) if len(sys.argv) > 5 else 1
kind = sys.argv[6] if len(sys.argv) > 6 else "plain"
R = random.Random(seed)
WORDS = ("the parser reads a line and then writes the row into issues.jsonl when --no-db is given so that nothing is lost while two "
         "processes wait for .write.lock in src/storage/sqlite.rs or file_name_with_parts foo_bar *star 3*4 a_b_c x<y A&B it's \"quoted\" -- ... 10% #12 é 漢字").split()
ENV = {"PATH": os.environ["PATH"], "HOME": str(folder / "home"), "USER": "ann", "TERM": "xterm-256color", "LANG": "C.UTF-8"}


def words(n):
    return " ".join(R.choice(WORDS) for _ in range(n))


def inline(depth=0):
    pick = R.random()
    text = words(R.randint(1, 4))
    if pick < 0.40 or depth > 2:
        return text
    if pick < 0.52:
        return "`" + R.choice([text, "a `` b", "br sync --flush-only", " x "]) + "`"
    if pick < 0.64:
        return "**" + inline(depth + 1) + "**"
    if pick < 0.72:
        return R.choice("*_") + inline(depth + 1).strip("*_") + R.choice("*_") if kind == "odd" else "*" + words(2) + "*"
    if pick < 0.80:
        return f"[{words(2)}]({R.choice(['https://example.com/a_b', 'docs/x.md', 'https://example.com/a (b)', '<a b>'] if kind == 'odd' else ['https://example.com/a_b', 'docs/x.md'])})"
    if pick < 0.84:
        return "~~" + words(2) + "~~"
    if kind != "odd":
        return text
    return R.choice(["<https://example.com>", "<b>bold</b>", "&amp; &lt; &copy;", "\\*not\\*", "***both***", "**a*b**c*", "__x__y__", "![pic](a.png)", "[ref][1]", "[^1]",
                     "a  \nb", "a\\\nb", "``x`y``", "*a **b* c**", "https://example.com/x", "[a](b \"title\")", "<!-- c -->", "$x^2$", "_a_b_", "**", "* *", "`open", "[x]", "~a~", "H~2~O"])


def para():
    lines = [" ".join(inline() for _ in range(R.randint(1, 5))) for _ in range(R.randint(1, 3))]
    return "\n".join(lines)


def item(level):
    pad = "  " * level
    mark = R.choice(["- ", "- ", "* ", "+ ", "1. ", "2) "] if kind == "odd" else ["- ", "- ", "1. ", "* "])
    out = pad + mark + R.choice(["", "", "", "[ ] ", "[x] "]) + inline()
    if level < 2 and R.random() < 0.3:
        out += "\n" + "\n".join(item(level + 1) for _ in range(R.randint(1, 2)))
    if R.random() < 0.12:
        out += "\n\n" + pad + "  " + inline()
    return out


def block():
    pick = R.random()
    if pick < 0.38:
        return para()
    if pick < 0.52:
        return "#" * R.randint(1, 4) + " " + inline()
    if pick < 0.76:
        return R.choice(["\n", "\n", "\n\n"]).join(item(0) for _ in range(R.randint(1, 5)))
    if pick < 0.86:
        return "```" + R.choice(["", "", "rust", "bash", "json"]) + "\n" + "\n".join(R.choice(["let x = 1;", "br list --json", "  indented", "", words(5)]) for _ in range(R.randint(1, 4))) + "\n```"
    if pick < 0.92:
        return "> " + para().replace("\n", "\n> ")
    if kind != "odd":
        return "---" if pick < 0.96 else "| a | b |\n|---|---|\n| 1 | " + words(2) + " |"
    return R.choice(["Title\n=====", "Title\n---", "    code by indent", "***", "- - -", "| a | b |\n|---|:-:|\n| 1 | 2 |", "<div>\nx\n</div>", "[1]: https://example.com", "> - a\n>   b\n> 1. c",
                     "- a\n\n      code", "10. ten\n11. eleven", "- \n- x", "~~~\nx\n~~~", "```\nopen", "#no heading", "# closed #", "\ttab", "> a\nlazy", "[^1]: note", "1. a\n   - b\n\n     c"])


TOKENS = ("* ** *** _ __ ~ ~~ ` `` ``` [ ] ( ) ![ ]( ][ < > <a> </a> <br/> <!-- --> <!- <? ?> <![CDATA[ ]]> <!X | \\ \\\\ & &amp; &#35; &#x41; &nbsp; &bogus; : ! # ## = - + . 1. 2) "
          "a b foo bar x_y a*b é 漢 — “ ” $ https://e.com http: a@b.co \" ' \"t\" 't' [x] [ ] [^n] [^n]: [r] [r]: [R] /u <u> \n \n \n \n \n\n \n\n \\\n").split(" ")
LINES = ["- ", "* ", "+ ", "1. ", "7) ", "> ", ">", "   ", "    ", "  ", "\t", "# ", "###### ", "```", "~~~", "``` rust", "---", "***", "===", "- - -", "<div>", "</div>", "<pre>", "</pre>", "<!-- c", "-->", "<b>", "| a | b |",
         "|---|:-:|", "| --: | :-- |", "a | b", "[r]: /u", "[r]: <u v> 'title'", "[r]:", "/u", "\"open", "title\"", "[^n]: note", "- [ ] ", "- [x] ", "\\", "text", "more text", "**x**", "", "", "", "", "1234567890. ",
         "[r]", "[^n]", "![r]", "[t][r]", "a\\|b | c", "`a\\|b` | c"]


def wild():
    if R.random() < 0.5:                # signs within a line
        soup = "".join(R.choice(TOKENS).replace("\\n", "\n") + R.choice(["", "", " "]) for _ in range(R.randint(3, 40)))
        return soup + R.choice(["", "\n\n[r]: /u\n", "\n\n[^n]: note\n", "\n\n[r]: /u 'x'\n[^n]: y\n"]) + R.choice(["", "\n\n**x**"])
    out = []
    for _ in range(R.randint(2, 14)):   # blocks
        line = "".join(R.choice(LINES) for _ in range(R.randint(1, 3)))
        out.append(" " * R.choice([0, 0, 0, 1, 2, 3, 4, 5]) + line)
    return R.choice(["", "**x**\n\n"]) + "\n".join(out)


FILES = sorted(pathlib.Path(os.environ["HOME"]).glob(".cargo/registry/src/*/*/README.md")) if kind == "files" else []


def piece():
    while True:
        lines = R.choice(FILES).read_text(errors="replace").split("\n")
        at = R.randrange(len(lines))
        some = "\n".join(lines[at:at + R.randint(1, 40)])
        if some.strip():
            return some


def text():
    if kind == "wild":
        return wild()
    if kind == "files":
        return piece()
    return R.choice(["\n\n", "\n\n", "\n"]).join(block() for _ in range(R.randint(1, 5 if kind == "plain" else 3)))


def on_terminal(program, name):
    main, side = pty.openpty()
    fcntl.ioctl(side, termios.TIOCSWINSZ, struct.pack("HHHH", 40, int(os.environ.get("COLUMNS", 100)), 0, 0))
    done = subprocess.Popen(["timeout", "-k", "2", "20", program, "show", name], cwd=folder, env=ENV, stdin=side, stdout=side, stderr=subprocess.PIPE, close_fds=True)
    os.close(side)
    out = b""
    while True:
        try:
            more = os.read(main, 65536)
        except OSError:
            break
        if not more:
            break
        out += more
    complaint = done.stderr.read()
    os.close(main)
    return done.wait(), out, complaint


def both(i):
    name = f"zz-{i}"
    return i, on_terminal(br, name), on_terminal(port, name)


(folder / "home").mkdir(parents=True)
texts = [text() for _ in range(count)]
subprocess.run([br, "init", "--prefix", "zz"], cwd=folder, env=ENV, check=True, capture_output=True)
(folder / ".beads/issues.jsonl").write_text("".join(json.dumps({"id": f"zz-{i}", "title": f"Text {i}", "description": t, "status": "open", "priority": 2, "issue_type": "task",
                                                               "created_at": "2025-03-01T10:00:00Z", "updated_at": "2025-03-01T10:00:00Z"}) + "\n" for i, t in enumerate(texts)))
subprocess.run([br, "sync", "--import-only", "--force"], cwd=folder, env=ENV, check=True, capture_output=True)
sums, bad = {"asked": count, "same": 0, "refused": 0, "different": 0}, []
with futures.ThreadPoolExecutor(12) as pool:
    for i, a, b in pool.map(both, range(count)):
        if b[0] == 97:
            sums["refused"] += 1
        elif a[:2] == b[:2]:
            sums["same"] += 1
        else:
            sums["different"] += 1
            bad.append((len(texts[i]), i, a, b))
print(json.dumps({"kind": kind, "seed": seed, **sums}))
for _, i, a, b in sorted(bad)[:int(os.environ.get("SHOW", 12))]:
    x, y = a[1].split(b"\n"), b[1].split(b"\n")
    at = next((n for n, (p, q) in enumerate(zip(x, y)) if p != q), min(len(x), len(y)))
    print("----", i, json.dumps(texts[i], ensure_ascii=False)[:300], a[0], b[0])
    print("  br:  ", b" // ".join(x[at:at + 2])[:220])
    print("  port:", b" // ".join(y[at:at + 2])[:220])
