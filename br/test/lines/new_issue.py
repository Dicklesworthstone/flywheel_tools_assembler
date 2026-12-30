"""Lines for pairs.py: how long a new id gets by the settings, what `default_type` and `default_priority` do, and an issue that is wrong in more than one way."""
import shlex

def put(*settings):
    return shlex.join(["--put", ".beads/config.yaml=" + "\\n".join(["issue_prefix: zz", *settings])])

def row(**settings):
    return " ".join(shlex.join(["--sql", f"insert into config(key,value) values('{k}','{v}')"]) for k, v in settings.items())

PAGE = shlex.join(["--put", "in.md=## One\\n\\nfirst\\n\\n### Priority\\n1\\n\\n## Two\\n\\n### Type\\nBUG\\n"])
MADE = ["create New --json", "q New", "create New --slug 'my name' --json", "create New --dry-run --json", f"create --file in.md --json"]
LENGTHS = [(a, b) for a in ("0", "1", "2", "5", "+4", "007", "-1", "3.0", "' 6 '", "41", "105", "106", "''", "x", "99999999999999999999") for b in (None, "0", "4", "+5", "41")]
CHANCES = ["0", "0.0", "-0.0", "1", "1.0", "2", "1e3", "1e-3", "1e-7", "1E-12", "1e-13", "0.0000000000001", "3e-300", "-1", "'+.5'", "'5.'", ".inf", "-.inf", "'inf'", "'-inf'", "'Infinity'",
           "'infinit'", "'nan'", "'-NaN'", ".nan", "'0x10'", "1_000", "'1e'", "'e5'", "''", "'.'", "' 0.5 '", "0.25000000000000001", "'0.00000000000000000001'"]
for a, b in LENGTHS:
    set_ = [f"min_hash_length: {a}"] + ([f"max_hash_length: {b}"] if b else [])
    for n, words in enumerate(MADE):
        for db in ("--db ", ""):
            if n < 2 or db and n != 3 or (len(a) + n) % 3 == 0:
                print(f"{db}{put(*set_)}{' ' + PAGE if '--file' in words else ''} -- {words}")
for c in CHANCES:
    for more in ([], ["max_hash_length: 12"], ["min_hash_length: 1"]):
        print(f"--db {put(f'max_collision_prob: {c}', *more)} -- create New --json")
    print(f"--db {row(max_collision_prob=c.strip(chr(39)))} -- q New")
for key, value in (("min_hash_length", "6"), ("min-hash-length", "6"), ("MIN_HASH_LENGTH", "6"), (" min_hash_length ", "6"), ("min hash length", "6"), ("Min-Hash_length", "6"), ("max_hash_length", "1"),
                   ("max-hash-length", "1"), ("default-priority", "0"), ("default_priority", " P1 "), ("default_priority", "9"), ("Default_Priority", "x"), ("default_priority", ""), ("default-type", "Bug"),
                   ("default_type", " bug "), ("DEFAULT_TYPE", ""), ("default_type", "ÄRGER"), ("default_type", "y" * 51), ("default_type", "é" * 50)):
    r = shlex.join(["--sql", f"insert into config(key,value) values('{key}','{value}')"])
    for words in ("create New --json", "q New", "create New --type chore --priority 3 --json", "create --file in.md --json", "create New"):
        print(f"--db {r}{' ' + PAGE if '--file' in words else ''} -- {words}")
    if key.strip() == key and " " not in key:
        for words in ("create New --json", "create --file in.md --json"):
            print(f"--db {put(shlex.quote(key) + ': ' + (value if value == '6' or value == '1' else repr(value)))}{' ' + PAGE if '--file' in words else ''} -- {words}")
LONG = "n" * 501
WRONG = {"title": LONG, "assignee": "--assignee " + "a" * 201, "owner": "--owner " + "o" * 201, "minus": "--estimate=-1", "much": "--estimate 525961", "status": "--status " + "s" * 51, "type": "--type " + "t" * 51,
         "ref": "--external-ref 'a b'", "longref": "--external-ref " + "r" * 201, "label": "--labels 'b d'", "long label": "--labels " + "l" * 51, "many": "--labels " + ",".join(f"l{n}" for n in range(65)),
         "parent": "--parent zz-77", "deps": "--deps blocks:zz-88", "priority": "--priority 9", "due": "--due never"}
names = list(WRONG)
def both(a, b):
    title = next((WRONG[n] for n in (a, b) if n == "title"), "New")
    return " ".join([title, *(WRONG[n] for n in dict.fromkeys((a, b)) if n != "title")])
for i, a in enumerate(names):
    for b in names[i:]:
        print(f"--db -- create {both(a, b)}" + (" --json" if (i + names.index(b)) % 2 else ""))
        if not {a, b} & {"owner", "status", "ref", "longref", "deps", "due"}:
            print(f"--db -- q {both(a, b)}" + ("" if (i + names.index(b)) % 2 else " --json"))
    print(f"--db -- create {both(a, a)} --dry-run --json")
    print(f"--db -- create {both(a, a)} --dry-run --silent")
    print(f"-- create {both(a, a)} --no-db --json")
    if a not in ("title", "ref", "longref"):
        for more in ("", " --dry-run", " --json"):
            print(f"--db {PAGE} -- create --file in.md {WRONG[a]}{more}")
HEAD = {"Priority": "9", "Type": "t" * 51, "Assignee": "a" * 201, "Labels": "b d, fine, " + "l" * 51, "Parent": "zz-77", "Acceptance Criteria": "good", "Design": "so"}
for a in HEAD:
    for b in HEAD:
        if a <= b:
            page = f"## {'T' * 501 if a == b == 'Design' else 'One'}\\n\\n" + "".join(f"### {k}\\n{HEAD[k]}\\n\\n" for k in dict.fromkeys((a, b))) + "## Two\\n\\nfine\\n"
            for more in ("", " --json --estimate=-1" if a == b else " --json"):
                print(f"--db {shlex.join(['--put', 'in.md=' + page])} -- create --file in.md{more}")
