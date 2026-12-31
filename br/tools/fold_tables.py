"""fold_tables.py TABLES_RT: prints br/include/fold_data.h, the letters that are two or three others without case, for markdown.S. TABLES_RT is
shell/src/markdown/tables.rt of beads_rattle, which slices/88-markdown/tables.py there writes from the crate unicase's own tables. The order is the
crate's: of three it gives out the last one first, which isn't Unicode's order, and two labels of links are the same only by it."""
import re
import sys

text = open(sys.argv[1], encoding="utf-8").read()
begins = text.index("= [", text.index("FOLDS_TO_MORE"))
rows = {int(a, 0): "".join(chr(int(x, 0)) for x in b.replace(" ", "").split(",") if x).encode()
        for a, b in re.findall(r"\((\w+), &\[([^\]]*)\]", text[begins:text.index("\n];", begins)])}
print("/* fold_data.h: made by tools/fold_tables.py from the tables of unicase. Don't edit. Rows of 12 bytes: the letter, how many bytes, and these */")
print(f"#define FOLDS_TO_MORE {len(rows)}\n.macro FOLD_ROWS")
for code in sorted(rows):
    assert code < 65536 and len(rows[code]) < 8
    print(f"    .word {code}\n    .byte {len(rows[code])},{','.join(str(b) for b in rows[code].ljust(7, bytes(1)))}")
print(".endm")
