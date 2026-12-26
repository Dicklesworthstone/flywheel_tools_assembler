"""width_table.py WidthTable.antt: prints br/include/width.h, how many columns a character takes, for the characters whose width
doesn't depend on their neighbours. Words of (first code point << 4 | width), sorted. Width 15: we don't say (then NOT_MINE).
br/test/kernels.c compares it with the port's str_width, for every code point and for random texts."""
import re
import sys

WINDOWS = [(0x80, 0x2FF), (0x370, 0x482), (0x48A, 0x52F), (0x1E00, 0x1EFF), (0x2010, 0x2027), (0x2030, 0x205E), (0x20A0, 0x20C0),
           (0x2100, 0x2BFF), (0x3000, 0x303E), (0x3041, 0x9FFF), (0xAC00, 0xD7A3), (0xFF01, 0xFFE6), (0x1F300, 0x1F3FA), (0x1F400, 0x1FAFF)]
UNKNOWN = 15
WIDTHS = {0: UNKNOWN, 2: 2, 3: 1, 4: 2, 9: UNKNOWN}

code = {}
for first, last, kind in re.findall(r'from = (\d+); to = (\d+); code = (\d+)', open(sys.argv[1]).read()):
    for point in range(int(first), int(last) + 1):
        code[point] = WIDTHS[int(kind)]
words, before = [], None
for point in range(0x80, 0x1FB01):
    width = code.get(point, 1) if any(a <= point <= b for a, b in WINDOWS) else UNKNOWN
    if width != before:
        words.append(point << 4 | width)
        before = width
print('/* width.h: made by tools/width_table.py from the port\'s WidthTable.antt. Don\'t edit. */')
print(f'#define WIDTH_COUNT {len(words)}\n.macro WIDTH_WORDS')
for at in range(0, len(words), 12):
    print('    .long ' + ', '.join(hex(w) for w in words[at:at + 12]))
print('.endm')
