"""word_table.py REGEX_SYNTAX: prints br/include/word_data.h from the crate regex-syntax's own tables: which characters \\w and \\d take.
Each table is a sorted list of code points where membership changes, first from out to in."""
import pathlib
import re
import sys

place = pathlib.Path(sys.argv[1]) / 'src/unicode_tables'
print("/* word_data.h: made by tools/word_table.py from regex-syntax 0.8.11 (Unicode 16.0.0). Don't edit. */")
for name, file, const in (('WORD', 'perl_word.rs', 'PERL_WORD'), ('DIGIT', 'perl_decimal.rs', 'DECIMAL_NUMBER')):
    text = (place / file).read_text()
    text = text[text.index(f'pub const {const}:'):]
    points = []
    for pair in re.findall(r"\('((?:\\u\{[0-9a-f]+\}|[^']))', '((?:\\u\{[0-9a-f]+\}|[^']))'\)", text):
        low, high = (int(p[3:-1], 16) if p.startswith('\\u') else ord(p) for p in pair)
        assert not points or low > points[-1], (pair, points[-1])
        points += [low, high + 1]
    print(f'#define {name}_COUNT {len(points)}\n.macro {name}_POINTS')
    for at in range(0, len(points), 12):
        print('    .long ' + ', '.join(hex(p) for p in points[at:at + 12]))
    print('.endm')
