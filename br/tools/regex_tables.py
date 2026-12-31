"""regex_tables.py TABLES_RT: prints br/include/regex_data.h, the names and sets of Unicode for regex.S. TABLES_RT is shell/src/regex/tables.rt of
beads_rattle, which slices/89-close-regex/tables.py there writes from the crate regex-syntax's own tables.

The names: for each kind of name (bare, then the values of each property, then the properties themselves) rows of a length, the number of a set as
two bytes, and the name as the crate looks it up. A set: for each range the gap to the one before as a number of 7 bits to a byte, doubled, and one
more if it has more than one character, which then says how many more."""
import re
import sys

lists, now = {}, None
for line in open(sys.argv[1], encoding="utf-8"):
    begins = re.match(r"pub\(super\) static (\w+): ", line)
    if begins:
        now = lists.setdefault(begins[1], [])
    elif now is not None and line.startswith('    "'):
        now.append(line.strip().rstrip(",")[1:-1])
names = dict(row.split(" ") for row in lists["NAMES"])
values = {}
for row in lists["VALUES"]:
    name, said, own = row.split(" ")
    values.setdefault(name, {})[said] = own
sets = {}
for row in lists["SETS"]:
    kind, name, *words = row.split(" ")
    ranges, last = [], 0
    for word in words:
        gap, _, more = word.partition("-")
        first = last + int(gap, 16)
        last = first + int(more or "0", 16)
        ranges.append((first, last))
    ranges.sort()
    out = []
    for first, last in ranges:
        if out and first <= out[-1][1] + 1:
            out[-1] = (out[-1][0], max(last, out[-1][1]))
        else:
            out.append((first, last))
    sets[kind, name] = out
sets["General_Category", "Any"] = [(0, 0x10FFFF)]
sets["General_Category", "ASCII"] = [(0, 0x7F)]
out, last = [], 0
for first, end in sets["General_Category", "Unassigned"]:      # there is no character from D800 to DFFF
    out.append((last, 0xD7FF if first == 0xE000 else first - 1))
    last = 0xE000 if end == 0xD7FF else end + 1
sets["General_Category", "Assigned"] = [r for r in out if r[0] <= r[1]] + ([(last, 0x10FFFF)] if last <= 0x10FFFF else [])
for said, own in (("any", "Any"), ("assigned", "Assigned"), ("ascii", "ASCII")):
    values["General_Category"][said] = own

NO_VALUE, NO_PROPERTY, AGE = 0xFFFE, 0xFFFF, 0x8000
KINDS = ["General_Category", "Age", "Script", "Script_Extensions", "Grapheme_Cluster_Break", "Sentence_Break", "Word_Break"]
assert set(values) <= set(KINDS), set(values) - set(KINDS)
stream, starts, seen = bytearray(), [], {}


def number(value):
    while value > 127:
        stream.append(value & 127 | 128)
        value >>= 7
    stream.append(value)


def set_number(kind, name):
    """The number of a set, each written once."""
    ranges = tuple(sets[kind, name])
    if ranges not in seen:
        seen[ranges] = len(starts)
        starts.append(len(stream))
        last = 0
        for first, end in ranges:
            number((first - last) * 2 + (end > first))
            if end > first:
                number(end - first)
            last = end
    return seen[ranges]


def version(name):
    major, _, minor = name.lstrip("V").partition("_")
    return int(major), int(minor or 0)


ages = sorted((name for kind, name in sets if kind == "Age"), key=version)
for i, name in enumerate(ages):      # these come first, in order: an age has all characters of those before it, too
    assert set_number("Age", name) == i
tables = [{} for _ in range(9)]
for i, kind in enumerate(KINDS):
    for said, own in values[kind].items():
        tables[i + 1][said] = (AGE | ages.index(own) if kind == "Age" else set_number(kind, own)) if (kind, own) in sets else NO_VALUE
bare = tables[0]
for said, own in values["Script"].items():
    bare[said] = tables[3][said]
bare.update(tables[1])
for said, own in names.items():
    tables[8][said] = KINDS.index(own) + 1 if own in KINDS else NO_VALUE   # no other property has values that the crate knows
    if said in ("cf", "sc", "lc"):   # these are categories first
        continue
    kind = "General_Category" if own == "Decimal_Number" else "Binary"
    bare[said] = set_number(kind, own) if (kind, own) in sets else NO_PROPERTY
special = {"DIGIT": set_number("General_Category", "Decimal_Number"), "SPACE": set_number("Binary", "White_Space"),
           "WORD": set_number("Perl", "Word"), "ALPHABETIC": set_number("Binary", "Alphabetic"),
           "NUMBER_D": set_number("General_Category", "Decimal_Number"), "NUMBER_L": set_number("General_Category", "Letter_Number"),
           "NUMBER_O": set_number("General_Category", "Other_Number"), "UNASSIGNED": set_number("General_Category", "Unassigned")}
starts.append(len(stream))
rows, begins = bytearray(), []
for table in tables:
    begins.append(len(rows))
    for said, what in sorted(table.items()):
        text = said.encode("ascii")
        assert 0 < len(text) < 256
        rows += bytes([len(text), what & 255, what >> 8]) + text
begins.append(len(rows))
all_sets, stream = stream, bytearray()
pairs = []
for line in lists["FOLDS"]:
    for entry in line.split(";"):
        one, others = entry.split(" ")
        pairs += [(int(one, 16), int(other, 16)) for other in others.split(",")]
assert pairs == sorted(pairs)
last = 0
for one, other in pairs:
    number(one - last)
    step = other - one
    number(step * 2 if step > 0 else -step * 2 - 1)
    last = one


def bytes_of(name, data):
    print(f".macro {name}")
    for i in range(0, len(data), 32):
        print("    .byte " + ",".join(str(b) for b in data[i:i + 32]))
    print(".endm")


def words_of(name, data):
    print(f".macro {name}")
    for i in range(0, len(data), 12):
        print("    .word " + ",".join(str(b) for b in data[i:i + 12]))
    print(".endm")


print("/* regex_data.h: made by tools/regex_tables.py from the tables of regex-syntax 0.8.11 (Unicode 16.0.0). Don't edit. */")
print(f"#define RU_SETS {len(starts) - 1}\n#define RU_MOST_RANGES {max(map(len, sets.values()))}\n#define RU_AGE {AGE}\n#define RU_NO_VALUE {NO_VALUE}")
print(f"#define RU_NO_PROPERTY {NO_PROPERTY}\n#define RU_PROPERTIES 8\n#define RU_FOLD_PAIRS {len(pairs)}")
for name, at in special.items():
    print(f"#define RU_{name} {at}")
words_of("RU_NAME_BEGINS", begins)
bytes_of("RU_NAMES", rows)
words_of("RU_SET_BEGINS", starts)
bytes_of("RU_SET_BYTES", all_sets)
bytes_of("RU_FOLD_BYTES", stream)
print(f"sets {len(starts) - 1}: {len(all_sets)} bytes, names {len(rows)}, folds {len(pairs)}: {len(stream)}", file=sys.stderr)
