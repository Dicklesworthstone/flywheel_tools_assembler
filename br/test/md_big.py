"""md_big.py BR PORT FOLDER: `show ID` of both programs on a terminal of 100 columns, for long and hostile Markdown descriptions, with the seconds that each
took (each alone, one after the other). FOLDER must be new."""
import fcntl
import json
import os
import pathlib
import pty
import struct
import subprocess
import sys
import termios
import time

br, port, folder = sys.argv[1], sys.argv[2], pathlib.Path(sys.argv[3])
ENV = {"PATH": os.environ["PATH"], "HOME": str(folder / "home"), "USER": "ann", "TERM": "xterm-256color", "LANG": "C.UTF-8"}
TEXTS = [
    "[" * 20000, "*a_ " * 10000, "![" * 9000 + "x", "`" + "`` " * 9000, "<" * 20000, "> " * 300 + "x", "- " * 200 + "x", "*a **b " * 8000, "[a](" * 9000, "[a][" * 9000,
    "<!-- " * 9000, "| a " * 300 + "|\n" + "|---" * 300 + "|\n" + "|1\n" * 60, "&" * 20000, "a\\\n" * 8000, "[r]: /u\n" * 3000 + "[r]", "- a\n" * 6000, "* * " * 9000 + "x",
    "~~a~ " * 8000, "\n".join(f"[{i}]: /u{i}" for i in range(3000)) + "\n\n" + " ".join(f"[{i}]" for i in range(3000)), "word " * 12000, "<a " + "b='c' " * 7000,
    "***a" * 9000, "1. a\n   - b\n" * 3000, "[" * 9000 + "a" + "]" * 9000, "``` " + "\nx" * 15000, "\\`" * 9000, "_a" * 15000 + "_" * 15000, "[a]" * 9000, "a\r\n" * 5000, "<?" * 9000, "<![CDATA[" * 5000]


def on_terminal(program, name):
    main, side = pty.openpty()
    fcntl.ioctl(side, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 100, 0, 0))
    began = time.time()
    done = subprocess.Popen(["timeout", "-k", "2", "8", program, "show", name], cwd=folder, env=ENV, stdin=side, stdout=side, stderr=subprocess.DEVNULL, close_fds=True)
    os.close(side)
    out = []
    while True:
        try:
            more = os.read(main, 65536)
        except OSError:
            break
        if not more:
            break
        out.append(more)
    os.close(main)
    return done.wait(), b"".join(out), time.time() - began


(folder / "home").mkdir(parents=True)
subprocess.run([br, "init", "--prefix", "zz"], cwd=folder, env=ENV, check=True, capture_output=True)
(folder / ".beads/issues.jsonl").write_text("".join(json.dumps({"id": f"zz-{i}", "title": f"Text {i}", "description": t + "\n\n**x**", "status": "open", "priority": 2, "issue_type": "task",
                                                               "created_at": "2025-03-01T10:00:00Z", "updated_at": "2025-03-01T10:00:00Z"}) + "\n" for i, t in enumerate(TEXTS)))
subprocess.run([br, "sync", "--import-only", "--force"], cwd=folder, env=ENV, check=True, capture_output=True)
same = 0
for i, t in enumerate(TEXTS):
    a, b = on_terminal(br, f"zz-{i}"), on_terminal(port, f"zz-{i}")
    same += a[:2] == b[:2]
    print(f"{i:3} {json.dumps(t[:20]):32} {len(t):6} bytes  br {a[0]:3} {a[2]:.2f} s {len(a[1]):8}  port {b[0]:3} {b[2]:.2f} s {len(b[1]):8}  {'same' if a[:2] == b[:2] else 'DIFFERENT'}", flush=True)
print(same, "of", len(TEXTS), "same")
