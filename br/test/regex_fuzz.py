"""regex_fuzz.py BR PORT WORK COUNT SEED: random patterns for close_policy.require_close_reason.regex and random reasons, the port beside a live br.
A min_length that no reason has makes every close fail, so nothing changes, and the answer tells whether the pattern matched.
WORK is a new folder. Env: SHOW=N, JOBS=N. Prints how many matched, didn't, were refused by br as a pattern, refused by the port, and differ."""
import json
import os
import pathlib
import random
import re
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

br, port, work = sys.argv[1], sys.argv[2], pathlib.Path(sys.argv[3])
count, seed = int(sys.argv[4]), int(sys.argv[5])
SHOW, JOBS = int(os.environ.get('SHOW', 6)), int(os.environ.get('JOBS', 8))
work.mkdir(parents=True)
NAMES = ['L', 'Lu', 'lowercase_letter', 'Nd', 'Greek', 'Latin', 'han', 'Alphabetic', 'White_Space', 'Emoji', 'any', 'ASCII', 'assigned', 'Cn', 'isL', 'is greek', 'isc', 'C',
         'sc', 'cf', 'lc', 'XIDS', 'Uppercase', 'P', 'punct', 'sc=Grek', 'script=Latin', 'scx=Greek', 'scx:Deva', 'gc=Lu', 'gc!=Lu', 'General_Category=Letter', 'age=3.0', 'Age=V6_0',
         'age=99', 'gcb=Extend', 'wb=MidNum', 'sb=Lower', 'Word_Break=Katakana', 'sc=Lu', 'foo', 'foo=bar', 'sc=foo', 'Block=Greek', 'White_Space=yes', '', '=', 'L=', '=L', 'gre\u00e9k', 'Any=Any', 'cwcf', 'Dash',
         'ext', 'extpict', 'In_Greek', 'Gr eek', 'GREEK', 'l_u', 'Lm', 'So', 'Zs', 'Sk', 'Sentence_Break=ATerm', 'Grapheme_Cluster_Break=RI', 'math', 'hex', 'ahex', 'Cased', 'ci']
LETTERS = list('abksKSxz019_ .:-') + ['\n', '\t', 'é', 'ſ', '\u212a', '—', '日', '٣', '\ufe0f', '\u00a0', 'ß', '✓']


def literal(r):
    if r.random() < .12:
        return '\\' + r.choice(list('.+*?()|[]{}^$#&-~/ !"%\',:;=@`_') + list('tnrfva'))
    if r.random() < .02:
        return '\\' + r.choice(list('ceghijklmoqyzEGHKQRZ019') + ['x41', 'u0041', 'p{L}'])
    c = r.choice(LETTERS)
    return '\\' + c if c in '.' and r.random() < .6 else c


def property_of(r):
    if r.random() < .3:
        return r.choice(['\\p', '\\P']) + r.choice('LNPSZCMlX')
    return r.choice(['\\p{', '\\p{', '\\P{', '\\p{^', '\\P{^'][:r.choice([3, 5])]) + r.choice(NAMES) + ('}' if r.random() < .98 else '')


def number_of(r):
    c = r.choice([0x41, 0x6b, 0x7f, 0x80, 0xe9, 0xff, 0x212a, 0xd7ff, 0xd800, 0xe000, 0xffff, 0x1f600, 0x10ffff, 0x110000])
    return '\\' + r.choice([f'x{c & 255:02x}', f'x{c & 255:02X}', f'u{c & 0xffff:04x}', f'U{c:08x}', f'x{{{c:x}}}', f'u{{{c:X}}}', f'U{{{c:x}}}', 'x{}', 'x4', 'x{4', 'xg1', 'u{ 41}'][:r.choice([7, 7, 12])])


def group_class(r, deep=0):
    out = '[' + ('^' if r.random() < .3 else '') + (r.choice(['-', '--', ']']) if r.random() < .15 else '')
    for _ in range(r.randint(1, 4)):
        what = r.random()
        if what < .3:
            a, b = sorted((r.choice('abksxz'), r.choice('abksxz')))
            out += f'{a}-{b}' if r.random() < .95 else f'{b}-{a}'
        elif what < .45:
            out += '0-9'
        elif what < .6:
            out += '\\' + r.choice('dwsDWS')
        elif what < .65:
            out += 'A-Z'
        elif what < .69:
            out += r.choice(['[:alpha:]', '[:^digit:]', '[:word:]', '[:foo:]', '[:alpha', '&&', '~~', '--', '[a]', '\\b', 'é-ü', '-', '&', '~', '#', ' '])
        elif what < .73:
            out += property_of(r)
        elif what < .76:
            out += number_of(r)
        elif what < .82 and deep < 4:
            out += r.choice(['', '', '&&', '--', '~~']) + group_class(r, deep + 1)
        else:
            out += literal(r)
    return out + ('-' if r.random() < .1 else '') + (']' if r.random() < .98 else '')


def pattern(r, deep=0):
    out = ''
    for _ in range(r.choice([0, 1, 1, 2, 2, 3, 4])):
        what = r.random()
        if what < .45:
            out += ''.join(literal(r) for _ in range(r.randint(1, 3)))
        elif what < .55:
            out += '.'
        elif what < .65:
            out += '\\' + r.choice('dwsDWS')
        elif what < .73:
            out += group_class(r)
        elif what < .75:
            out += property_of(r)
        elif what < .76:
            out += number_of(r)
        elif what < .77:
            words = [''.join(r.choice('abkS') for _ in range(r.randint(0, 5))) for _ in range(r.randint(2, 40))]
            out += r.choice(['(', '(?:', '(?i:']) + '|'.join(words) + ')'
        elif what < .84:
            out += r.choice(['^', '$', '\\b', '\\B', '\\A', '\\z', '\\<', '\\>', '\\b{start}', '\\b{end}', '\\b{start-half}', '\\b{end-half}', '\\b{foo}', '\\b{', '\\b{2}'][:r.choice([4, 12, 15])])
        elif deep < 3:
            out += r.choice(['(', '(', '(?:', '(?:', '(?i:', '(?s:', '(?m:', '(?-i:', '(?P<n>', '(?<n>', '(?im-s:', '(?x:', '(?=', '(?U:', '(?-u:', '(?R:', '(?Rm:', '(?x: # c\n', '(?<a.b[0]>', '(?i)', '(?x)', '(?P<é>', '(?<', '(?<!', '(?ii:', '(?i-:', '(?--i:', '(?q:', '(?'][:r.choice([4, 14, 20, 29])]) + pattern(r, deep + 1) + (')' if r.random() < .98 else '')
        if r.random() < .3:
            out += r.choice(['*', '+', '?', '*?', '+?', '??', '{2}', '{0,2}', '{1,}', '{2,3}?', '{0}', '{,2}', '{3,1}', '**', '{', '{ 1 , 2 }', '{1', '{a}', '{,}', '{1,a}', '{99999999999}', '{30}', '{300}', '{1000}', '{2,900}', '{700,}'][:r.choice([4, 11, 15, 26])])
    if r.random() < .25 and deep < 4:
        out += '|' + pattern(r, deep + 1)
    return out


def whole(r):
    out = pattern(r)
    if r.random() < .25:
        out = r.choice(['(?x)', '(?x) ', '(?ix)', '(?Rm)', '(?sR)', '(?U)', '(?iu-x)', '(?i)', '(?i)', '(?m)', '(?s)', '(?is)', '(?u)', '(?i-m)', '(?R)', '(?-u)', '(?)']) + out
    if r.random() < .3:
        out = '^' + out
    if r.random() < .2:
        out += '$'
    return out


def reason(r, pat):
    plain = re.sub(r'\\[bBAz<>]|\(\?[^:)<]*[:)]|[\\^$()|*+?\[\]{}]', '', pat)
    out = ''
    for _ in range(r.randint(0, 3)):
        out += r.choice([plain, plain[:r.randint(0, 6)], plain[r.randint(0, 6):], plain.swapcase(), ''.join(r.choice(LETTERS) for _ in range(r.randint(0, 6)))])
    return out.replace('\0', '')


MASK = re.compile(rb'zz-[0-9a-z]+|\d{4}-\d\d-\d\dT[0-9:.]+(?:Z|\+00:00)')
env = {k: v for k, v in os.environ.items() if not k.startswith(('BEADS', 'BD_', 'BR_', 'TOON'))} | {'NO_COLOR': '1', 'HOME': str(work)}


def run(program, folder, words):
    p = subprocess.run([program, *words], cwd=folder, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=30)
    return p.returncode, MASK.sub(b'X', p.stdout), MASK.sub(b'X', p.stderr)


LINE = json.dumps({"id": "zz-1", "title": "one", "status": "open", "priority": 2, "issue_type": "task",
                   "created_at": "2026-01-02T03:04:05Z", "updated_at": "2026-01-02T03:04:05Z"})


def worker(which):
    r = random.Random(seed * 1000 + which)
    got = dict(match=0, no=0, invalid=0, refused=0, different=0, too_big=0)
    shown = []
    folders = []
    for name in ('br', 'port'):
        f = work / f'{which}{name}'
        (f / '.beads').mkdir(parents=True)
        (f / '.beads/issues.jsonl').write_text(LINE + '\n')
        assert run(br, f, ['sync', '--import-only'])[0] == 0
        folders.append(f)
    for _ in range(count // JOBS):
        pat = whole(r)
        say = reason(r, pat)
        for f in folders:
            (f / '.beads/policy.yaml').write_text('close_policy: {require_close_reason: {enabled: true, min_length: 99999, regex: ' + json.dumps(pat) + '}}\n')
        words = ['close', 'zz-1', '--json', '--reason=' + say]
        a, b = run(br, folders[0], words), run(port, folders[1], words)
        kind = b'close_reason_regex_invalid' in a[1] and 'invalid' or b'"close_reason_regex"' in a[1] and 'no' or 'match'
        if b[0] == 97:
            got['refused'] += 1
            if kind != 'invalid':
                shown.append(('refused ' + kind, pat, say, a, b))
            else:
                got['invalid'] += 1
        elif a == b:
            got[kind] += 1
            got['too_big'] += b'exceeds size limit' in a[1]
        else:
            got['different'] += 1
            shown.append(('different ' + kind, pat, say, a, b))
    return got, shown


with ThreadPoolExecutor(JOBS) as pool:
    said = list(pool.map(worker, range(JOBS)))
total = {k: sum(g[k] for g, _ in said) for k in said[0][0]}
rows = sorted((x for _, s in said for x in s), key=lambda x: x[0])
(work / 'odd.json').write_text(json.dumps([(w, p, s, a[1].decode('utf-8', 'replace'), (b[1] + b[2]).decode('utf-8', 'replace')) for w, p, s, a, b in rows], indent=1))
for kind in ('different', 'refused'):
    for what, pat, say, a, b in [x for x in rows if x[0].startswith(kind)][:SHOW]:
        print(what, repr(pat), 'on', repr(say), a[0], b[0], repr((b[1] + b[2])[-160:]) if kind == 'different' else '')
print('asked', count // JOBS * JOBS, total, '(refused holds the invalid ones, too)')
