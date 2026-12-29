"""typed.py SEED COUNT: records for metadata.json, routes.jsonl and `dep import`, mostly right with one thing wrong, as lines for pairs.py: typed.lines"""
import random
import sys

rnd = random.Random(int(sys.argv[1]))
count = int(sys.argv[2])
ODD = ["null", "true", "3", "-3", "1.5", "[]", "{}", '"x"', '""', "[1]", '{"a":1}', "1e999", "01", "nul", '"\\u0041"', '"\\ud800"', "18446744073709551616", "-0", '" zz-3 "', '"a\\tb"', '"ä"']


def value(right):
    return rnd.choice(right) if rnd.random() < 0.8 else rnd.choice(ODD)


def obj(fields, extra=True):
    rows = []
    for name, right, how_often in fields:
        if rnd.random() < how_often:
            rows.append((name, value(right)))
    if extra and rnd.random() < 0.2:
        rows.append((rnd.choice(["more", "x", "Type", "PATH", ""]), rnd.choice(ODD)))
    if rows and rnd.random() < 0.12:
        rows.append(rnd.choice(rows))
    if rnd.random() < 0.3:
        rnd.shuffle(rows)
    s = rnd.choice(["", "", " "])
    return "{" + ("," + s).join(f'"{k}":{s}{v}' for k, v in rows) + "}"


def seq(fields):
    n = len(fields) if rnd.random() < 0.5 else rnd.randrange(len(fields) + 2)
    return "[" + ",".join(value(fields[i][1]) if i < len(fields) else rnd.choice(ODD) for i in range(n)) + "]"


def record(fields):
    text = obj(fields) if rnd.random() < 0.75 else seq(fields)
    r = rnd.random()
    if r < 0.06 and len(text) > 1:
        text = text[:rnd.randrange(1, len(text))]
    elif r < 0.1:
        i = rnd.randrange(len(text))
        text = text[:i] + rnd.choice(",:]}[{\"x 0") + text[i:]
    elif r < 0.12:
        text += rnd.choice([" x", "{}", ",", " ", "\\t"])
    elif r < 0.14:
        text = rnd.choice(ODD)
    return text


META = [("database", ['"beads.db"', '"x.db"', '""'], 0.8), ("jsonl_export", ['"issues.jsonl"', '"beads.jsonl"', '" "'], 0.7), ("backend", ['"sqlite"', "null"], 0.3),
        ("deletions_retention_days", ["3", "null", "0"], 0.3)]
ROUTE = [("prefix", ['"ea-"', '"zz-"', '"eb-"'], 0.95), ("path", ['"."', '"e1"', '""'], 0.95)]
NEST = [("issue_id", ['"zz-1"', "null", '"zz-3"'], 0.4), ("depends_on_id", ['"zz-3"', '"zz-1"', '"zz-2"'], 0.95), ("type", ['"blocks"', '"related"', "null", '"parent-child"'], 0.5), ("dep_type", ['"related"'], 0.08)]


def nested():
    return "[" + ",".join(record(NEST) for _ in range(rnd.randrange(0, 3))) + "]"


def quote(text):
    return "'" + text.replace("\\u", "\\\\u").replace("'", "’") + "'"


out = []
for _ in range(count):
    kind = rnd.randrange(3)
    if kind == 0:
        text = record(META)
        out.append(f"--put {quote('.beads/metadata.json=' + text)} -- {rnd.choice(['list --json', 'show zz-1', 'list', 'update zz-1 --title x', 'where --json', 'ready --json'])}")
    elif kind == 1:
        lines = [record(ROUTE) if rnd.random() < 0.7 else '{"prefix":"eb-","path":"."}' for _ in range(rnd.randrange(1, 4))]
        out.append(f"--db --put {quote('.beads/routes.jsonl=' + chr(92) + 'n'.join(lines).replace(chr(10), ''))} -- {rnd.choice(['show zz-1', 'show zz-1 --json', 'update zz-1 --title x', 'close zz-1', 'show zz-1 --no-db'])}")
    else:
        LINE = [("id", ['"zz-1"', '"zz-3"', "null"], 0.5), ("issue_id", ['"zz-1"', '"zz-2"', '"zz-3"'], 0.6), ("depends_on_id", ['"zz-3"', '"zz-1"'], 0.6), ("type", ['"blocks"', '"related"', '"x"', "null"], 0.5),
                ("dep_type", ['"related"'], 0.06), ("dependencies", [nested(), nested(), "[]"], 0.4)]
        lines = [record(LINE) for _ in range(rnd.randrange(1, 3))]
        body = "\\n".join(lines)
        out.append(f"--db --put {quote('d.jsonl=' + body)} -- dep import d.jsonl{rnd.choice(['', ' --json'])}")
lines = [line for line in dict.fromkeys(out) if "\n" not in line]
print("\n".join(lines))
