"""md_table.py SRC: the tables of markdown.S, from the source of the crate that br uses (pulldown-cmark 0.13.4, its folder src): include/md_data.h with the
punctuation of Unicode and the names of HTML's blocks, and text/entities.txt with HTML's names of characters, for pack.py. NewLine and Tab are written
as \\n and \\t there, since a line is a name, a tab and what it stands for."""
import pathlib
import re
import sys

BR = pathlib.Path(__file__).resolve().parent.parent
src = pathlib.Path(sys.argv[1])


def array(text, name):
    body = re.search(rf"const {name}: [^=]*= \[(.*?)\];", text, re.S).group(1)
    return [int(n, 0) for n in re.findall(r"^\s*(0x[0-9a-f]+|\d+),", body, re.M)]


def halves(numbers):
    return "\n".join("    .hword " + ", ".join(map(str, numbers[i:i + 20])) for i in range(0, len(numbers), 20))


punct = (src / "puncttable.rs").read_text()
places, masks = array(punct, "PUNCT_TAB"), array(punct, "PUNCT_MASKS")
assert len(places) == len(masks) == 727 and places == sorted(places)
tags = re.search(r"const HTML_TAGS: [^=]*= \[(.*?)\];", (src / "scanners.rs").read_text(), re.S).group(1)
tags = re.findall(r'"(\w+)"', tags)
assert len(tags) == 62
(BR / "include/md_data.h").write_text(f"""// Made by tools/md_table.py from pulldown-cmark 0.13.4: don't change it by hand.
#define MD_NPUNCT {len(places)}
.p2align 1
md_punct_at:                            // sixteen characters each: their number without its last four bits
{halves(places)}
md_punct_of:                            // which of the sixteen are punctuation
{halves(masks)}
md_tags:                                // a length and a name each, and a 0
""" + "\n".join(f"    .byte {len(t)}\n    .ascii \"{t}\"" for t in tags) + "\n    .byte 0\n")
names = re.findall(r'\(b"(\w+)", "([^"]*)"\)', (src / "entities.rs").read_text())
assert len(names) == 2125, len(names)


def plain(text):
    text = re.sub(r"\\u\{([0-9A-Fa-f]+)\}", lambda m: chr(int(m.group(1), 16)), text)
    assert text and ("\\" not in text or text == "\\"), text
    return text.replace("\n", "\\n").replace("\t", "\\t")


(BR / "text/entities.txt").write_text("#### all\n" + "".join(f"{name}\t{plain(value)}\n" for name, value in names), encoding="utf-8")
print(len(places), "places,", len(tags), "tags,", len(names), "names")
