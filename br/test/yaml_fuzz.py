"""yaml_fuzz.py BR PORT WORK COUNT SEED [ctx|config|policy]: random YAML texts, about half of them damaged, for two programs, and what each answers.

ctx: `create --dry-run --agent-context @c.yaml` (the whole value as JSON, or the parser's own words). config: `config list` beside such a config.yaml.
policy: `list` beside such a policy.yaml, four of five made after br's own types. WORK is a new folder. Env: SHOW=N, JOBS=N, COMMAND='another one ;; or one of several' for config and policy. Prints counts: same, refused by the port, different."""
import concurrent.futures
import os
import random
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import policy_texts

br, port, work, count, seed = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]), int(sys.argv[5])
mode = sys.argv[6] if len(sys.argv) > 6 else "ctx"
SHOW, JOBS = int(os.environ.get("SHOW", 5)), int(os.environ.get("JOBS", 8))

WORDS = ["a", "b", "key", "true", "false", "null", "~", "True", "NULL", "no", "0", "-0", "1", "+5", "-7", "007", "0x1F", "0o17", "0b101", "-0x10", "+0b1", "0x", "0xg",
         "1.5", "-1.50", ".5", "5.", "1e3", "1E-7", "+.5", "1.e2", "1e400", "-1e-400", "0.0", "-0.0", "123456789012345678", "18446744073709551615", "18446744073709551616",
         "-9223372036854775808", "-9223372036854775809", "340282366920938463463374607431768211455", "340282366920938463463374607431768211456",
         "-170141183460469231731687303715884105728", "-170141183460469231731687303715884105729", ".inf", "-.INF", "+.Inf", ".nan", "+.nan", ".NaN", "1_000", "1:30", "2001-12-14",
         "a b", "a  b c", "x:y", "x#y", "x #y", "-x", "?x", ":x", "- x", "a, b", "é", "日本", "😀", "it's", "say \"hi\"", "a\\b", "", "<<", "=", "&", "*", "!", "%d", "@x", "`x", "|", ">", "[", "]",
         "{", "}", "0.1e1", "9007199254740993", "4.9e-324", "1.7976931348623157e308", "123456789.123456789e-5", "1e15", "1e16", "1e-5", "1e-6"]
TAGS = ["!!str", "!!int", "!!float", "!!bool", "!!null", "!!seq", "!!map", "!x", "!", "!a!b", "!<tag:yaml.org,2002:int>", "!<x>", "!<!y>", "!x%21y", "!!", "!é", "!<tag:yaml.org,2002:str>", "!!!z"]
ESC = ["\\n", "\\t", "\\x41", "\\u00e9", "\\U0001F600", "\\\"", "\\\\", "\\/", "\\ ", "\\_", "\\N", "\\L", "\\P", "\\e", "\\0", "\\a", "\\b", "\\v", "\\f", "\\r", "\\q", "\\x4", "\\ud800", "\\\n  "]
BITS = ["[", "]", "{", "}", ",", ":", ": ", "- ", "-", "'", '"', "\t", "  ", " ", "|", ">", "&a", "*a", "&a ", "*b", "!x ", "%", "@", "`", "? ", "#", " #", "\n", "\n\n", "\r\n", "\r", "...", "---", "\n---\n", "\n...\n",
        "%YAML 1.1\n", "%YAML 1.2\n", "%YAML 2.0\n", "%TAG ! tag:x,2000:\n", "%TAG !e! tag:e,2000:\n", "%foo bar\n", "\u0085", "\u2028", "\ufeff", "\u00a0", "\x7f", "\x01", "\\", "|2", ">-", "|+1", "key: v", "a:b", "!!int ", "~"]


class Maker:
    def __init__(self, r):
        self.r = r
        self.anchors = []

    def props(self):
        r = self.r
        out = ""
        if r.random() < 0.08:
            out += r.choice(TAGS) + " "
        if r.random() < 0.08:
            name = r.choice("abc") + r.choice(["", "1", "-"])
            self.anchors.append(name)
            out = "&" + name + " " + out if r.random() < 0.5 else out + "&" + name + " "
        return out

    def scalar(self, inside, key=False):
        r = self.r
        w = r.choice(WORDS)
        way = r.random()
        if self.anchors and way < 0.06:
            return "*" + r.choice(self.anchors) + (" " if key else "")
        if way < 0.62:
            if not w and r.random() < 0.8:
                w = "w"
            if inside and any(c in w for c in "[]{},") and r.random() < 0.9:
                w = "w"
            if w[:1] in ("[", "{", "&", "*", "!", "%", "@", "`", "|", ">", "]", "}") and r.random() < 0.9:
                w = "k" + w
            return self.props() + w
        if way < 0.78:
            return self.props() + "'" + w.replace("'", "''") + r.choice(["", "", " ''", "\n   z", "\n\n  z "]) * (not key) + "'"
        body = w.replace("\\", "\\\\").replace('"', '\\"')
        for _ in range(r.randint(0, 2)):
            at = r.randint(0, len(body))
            body = body[:at] + r.choice(ESC) + body[at:]
        return self.props() + '"' + body + r.choice(["", "", "\n   z", " \n\n  z "]) * (not key) + '"'

    def flow(self, depth):
        r = self.r
        if depth <= 0 or r.random() < 0.55:
            return self.scalar(True)
        sep = r.choice([", ", ",", " , ", ",\n    ", ", # c\n   "]) if r.random() < 0.3 else ", "
        if r.random() < 0.5:
            items = [self.flow(depth - 1) if r.random() < 0.85 else self.scalar(True, True) + ": " + self.flow(depth - 1) for _ in range(r.randint(0, 3))]
            return self.props() + "[" + sep.join(items) + r.choice(["", "", "", ","]) + "]"
        items = []
        for _ in range(r.randint(0, 3)):
            k = self.scalar(True, True) if r.random() < 0.93 else self.flow(depth - 1)
            items.append(r.choice([k + ": " + self.flow(depth - 1)] * 8 + [k, "? " + k + " : " + self.flow(depth - 1), k + ":", "? " + k]))
        return self.props() + "{" + sep.join(items) + r.choice(["", "", "", ","]) + "}"

    def block(self, depth, indent):
        """What stands behind `key:` or `-`, with its first blank or break."""
        r = self.r
        pad = " " * indent
        way = r.random()
        if depth <= 0 or way < 0.4:
            return " " + self.scalar(False) + r.choice(["", "", "", " # note", " "]) + "\n"
        if way < 0.52:
            return " " + self.flow(3) + "\n"
        if way < 0.64:
            head = " " + self.props() + r.choice("|>") + r.choice(["", "", "-", "+", "2", "1-", "+2", "3", " # c"])
            more = r.choice([1, 2, 2, 2, 3])
            body = ""
            for _ in range(r.randint(0, 4)):
                body += r.choice([pad + " " * more + r.choice(WORDS), pad + " " * more + r.choice(WORDS), "", pad + " " * (more + 2) + "deep", pad + " " * more + "\ttab", " " * r.randint(0, 6), pad + " " * more + "# no"]) + "\n"
            return head + "\n" + body
        step = r.choice([1, 2, 2, 2, 4])
        head = " " + self.props() if r.random() < 0.15 else ""
        if way < 0.8:
            return head.rstrip(" ") + "\n" + self.seq(depth - 1, indent + r.choice([step, step, 0]))
        return head.rstrip(" ") + "\n" + self.map(depth - 1, indent + step)

    def seq(self, depth, indent):
        r = self.r
        out = ""
        for _ in range(r.randint(1, 3)):
            if r.random() < 0.2 and depth > 0:
                inner = self.map(depth - 1, indent + 2)
                out += " " * indent + "- " + inner[indent + 2:]
            else:
                out += " " * indent + "-" + self.block(depth, indent + 1)
            if r.random() < 0.06:
                out += r.choice(["\n", "# c\n", "   \n", " # d\n"])
        return out

    def map(self, depth, indent):
        r = self.r
        out = ""
        for _ in range(r.randint(1, 3)):
            k = self.scalar(False, True) if r.random() < 0.6 else r.choice("abcdefgh") + r.choice(["", "", "x"])
            if r.random() < 0.05:
                out += " " * indent + "? " + (k if r.random() < 0.7 else self.flow(2)) + "\n"
                if r.random() < 0.8:
                    out += " " * indent + ":" + self.block(depth, indent)
            else:
                out += " " * indent + k + ":" + self.block(depth, indent)
            if r.random() < 0.06:
                out += r.choice(["\n", "# c\n", "   \n", "\t\n"])
        return out

    def text(self):
        r = self.r
        way = r.random()
        if mode != "ctx" and way < 0.9:
            way = 0.5
        if way < 0.12:
            out = self.flow(4) + "\n"
        elif way < 0.2:
            out = self.scalar(False) + "\n"
        elif way < 0.3:
            out = self.seq(4, 0)
        else:
            out = self.map(4, 0)
        if r.random() < 0.08:
            out = r.choice(["---\n", "--- ", "%YAML 1.2\n---\n", "%TAG !a! tag:q,1:\n---\n", "# top\n", "\ufeff", "---\n---\n", "...\n"]) + out
        if r.random() < 0.05:
            out += r.choice(["...\n", "---\n", "---\nb: 2\n", "...\n%YAML 1.2\n---\nz\n", "# end"])
        if r.random() < 0.05:
            out = out.rstrip("\n")
        if r.random() < 0.03:
            out = out.replace("\n", "\r\n")
        if r.random() < 0.5:
            for _ in range(r.choice([1, 1, 1, 2, 3])):
                at = r.randint(0, len(out))
                way = r.random()
                if way < 0.6:
                    out = out[:at] + r.choice(BITS) + out[at:]
                elif way < 0.8:
                    out = out[:at] + out[at + r.randint(1, 4):]
                elif way < 0.9:
                    out = out[:at] + " " * r.randint(1, 3) + out[at:]
                else:
                    to = r.randint(0, len(out))
                    out = out[:at] + out[min(at, to):max(at, to)][:12] + out[at:]
        return out


POLICY = ["close_policy", "workflow", "allow_bypass", "require_close_reason", "enabled", "min_length", "regex", "attribution", "tier", "fields", "strict", "statuses", "transitions", "gates", "require_all",
          "required_fields", "status_groups", "ready", "capacity", "counting", "hierarchy", "weights", "default", "soft", "hard", "groups", "class_transitions", "issue_type", "from", "to", "entry_routes", "label"]
CONFIG = ["issue_prefix", "actor", "display.color", "display", "color", "defaults", "priority", "lock-timeout", "no-db", "external_projects", "inherited_context", "enabled", "id", "min_hash_length"]


ISSUES = """{"id":"zz-1","title":"one","status":"open","priority":2,"issue_type":"task","created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z"}
{"id":"zz-2","title":"two","status":"in_progress","priority":1,"issue_type":"bug","assignee":"ann","created_at":"2026-01-02T00:00:00Z","updated_at":"2026-01-02T00:00:00Z","labels":["label","note"]}
{"id":"zz-3","title":"three","acceptance_criteria":"- [ ] a","status":"open","priority":0,"issue_type":"task","created_at":"2026-01-03T00:00:00Z","updated_at":"2026-01-03T00:00:00Z","dependencies":[{"issue_id":"zz-3","depends_on_id":"zz-1","type":"parent-child","created_at":"2026-01-03T00:00:00Z","created_by":"ann"}]}
{"id":"zz-4","title":"four","acceptance_criteria":"- [x] a","status":"review","priority":3,"issue_type":"task","created_at":"2026-01-04T00:00:00Z","updated_at":"2026-01-04T00:00:00Z","labels":["review"]}
"""


def one(place, program, env, command):
    if mode == "ctx":
        words = [program, "create", "t", "--dry-run", "--json", "--agent-context", "@c.yaml"]
    elif command:
        words = [program, *command.split()]
    elif mode == "config":
        words = [program, "config", "list", "--json"]
    else:
        words = [program, "list", "--json"]
    try:
        p = subprocess.run(words, cwd=place, env=env, capture_output=True, stdin=subprocess.DEVNULL, timeout=30)
    except subprocess.TimeoutExpired:
        return ("timeout", b"", b"")
    return p.returncode, p.stdout, p.stderr


MASK = rb'zz-[-0-9a-z]+|\d{4}-\d\d-\d\dT[0-9:.]+(?:Z|\+00:00)|\d+-\d{8}_\d{6}_\d+|"(?:age_s|bytes|duration_ms)":\d+|\d+(?= bytes)|"recovery_artifacts":\[.*?\]|openers-[0-9a-f]+|\d+(?=s old)|(?<="age_secs":)\d+' 


def worker(which):
    import re
    r = random.Random(f"{seed}/{which}/{mode}")
    places = []
    for name, program in (("br", br), ("port", port)):
        place = f"{work}/{which}-{name}/w"
        os.makedirs(place)
        os.makedirs(f"{work}/{which}-{name}/home")
        env = {"PATH": os.environ["PATH"], "HOME": f"{work}/{which}-{name}/home", "USER": "ann", "TZ": "UTC"}
        subprocess.run([br, "init", "--prefix", "zz"], cwd=place, env=env, capture_output=True, check=True)
        with open(place + "/.beads/issues.jsonl", "w") as f:
            f.write(ISSUES)
        subprocess.run([br, "sync", "--import-only"], cwd=place, env=env, capture_output=True, check=True)
        places.append((place, program, env))
    file = {"ctx": "c.yaml", "config": ".beads/config.yaml", "policy": ".beads/policy.yaml"}[mode]
    got = {"same": 0, "same_errors": 0, "refused": 0, "different": 0}
    shown = []
    kinds = got["kinds"] = {}
    keys = {"config": CONFIG, "policy": POLICY}.get(mode)
    for _ in range(count // JOBS):
        exact = mode == "policy" and r.random() < 0.8
        text = policy_texts.text(Maker(r), BITS, TAGS) if exact else Maker(r).text()
        if keys and not exact:
            for c in "abcdefgh":
                if r.random() < 0.7:
                    text = text.replace(f"\n{c}:", "\n" + r.choice(keys) + ":").replace(f" {c}:", " " + r.choice(keys) + ":")
        answers = []
        command = r.choice(os.environ.get("COMMAND", "").split(" ;; "))
        for place, program, env in places:
            with open(f"{place}/{file}", "wb") as f:
                f.write(text.encode())
            status, out, err = one(place, program, env, command)
            base = place.rsplit("/", 1)[0].encode()
            answers.append((status, out.replace(base, b"PLACE"), err.replace(base, b"PLACE")))
        a, b = answers
        if mode != "config" or "COMMAND" in os.environ:    # an id that is made up, and the time
            a, b = [(s, re.sub(MASK, b"X", o), re.sub(MASK, b"X", e)) for s, o, e in (a, b)]
        kinds["asked: " + command] = kinds.get("asked: " + command, 0) + 1
        words = re.search(rb'"message": "(.*?)",?\n', a[1])
        said = re.sub(r"[`'\"].*?[`'\"]|\d+|\S*: (?=[a-z])", "_", (words.group(1) if words else a[1] + a[2]).decode(errors="replace").split(" failed for ")[-1])[-90:] if a[0] else "an answer"
        kinds[said] = kinds.get(said, 0) + 1
        if a == b:
            got["same"] += 1
            got["same_errors"] += a[0] != 0
        elif b[0] == 97:
            got["refused"] += 1
            shown.append(("refused", command + "\n" + text, a, b))
        else:
            got["different"] += 1
            shown.append(("different", command + "\n" + text, a, b))
    return got, shown


total = {}
shown = []
kinds = {}
with concurrent.futures.ThreadPoolExecutor(JOBS) as pool:
    for got, more in pool.map(worker, range(JOBS)):
        for k, v in got.pop("kinds").items():
            kinds[k] = kinds.get(k, 0) + v
        for k, v in got.items():
            total[k] = total.get(k, 0) + v
        shown += more
shown.sort(key=lambda x: (x[0], len(x[1])))
for kind in ("different", "refused"):
    for what, text, a, b in [x for x in shown if x[0] == kind][:SHOW]:
        print(kind, repr(text))
        x, y = a[1] + b"\0" + a[2], b[1] + b"\0" + b[2]
        at = 0
        while kind == "different" and at < min(len(x), len(y)) and x[at] == y[at]:
            at += 1
        at = max(0, at - 60) if kind == "different" else max(0, len(x) - 330)
        print("   br  ", a[0], repr(x[at:at + 330].decode(errors="replace")))
        print("   port", b[0], repr(y[at:at + 330].decode(errors="replace")) if kind == "different" else "")
if os.environ.get("KINDS"):
    for k, v in sorted(kinds.items(), key=lambda x: -x[1])[:int(os.environ["KINDS"])]:
        print(f"{v:6} {k!r}")
print("asked", count // JOBS * JOBS, total)
