"""accept_fuzz.py BR PORT WORK COUNT SEED: random acceptance criteria and descriptions under close_policy.require_acceptance_criteria_satisfied, the port
beside a live br. The issue comes from issues.jsonl, so both read the same text. Each worker writes 40 issues at once and closes each with --json; min_length 99999
keeps them all open. WORK is a new folder. Env: SHOW=N, JOBS=N."""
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
SHOW, JOBS = int(os.environ.get('SHOW', 4)), int(os.environ.get('JOBS', 8))
work.mkdir(parents=True)
BLANKS = ['', ' ', ' ', '  ', '\t', '\u00a0', '\u3000', '\u2003', '\u000b', '\u0085', '\u200b', '\u2028']
ENDS = ['\n', '\n', '\n', '\n', '\r\n', '\r', '\n\n', '']
TEXTS = ['one', 'two \u00e9', '', ' x ', '[ ] in', '- [ ] twice', 'a`b`', '\u65e5\u672c', '"q"\\', 'one']


def line(r):
    b = lambda: r.choice(BLANKS)
    way = r.random()
    if way < .5:
        return b() + r.choice('---*+-\u20221') + b() + r.choice(['[', '[', '[', '[', '(', '']) + r.choice([' ', ' ', ' ', 'x', 'X', '', '\t', '\u00a0', '  ', '\u200b']) + r.choice([']', ']', ']', '']) + b() + r.choice(TEXTS) + b()
    if way < .75:
        return b() + '#' * r.choice([1, 2, 2, 3, 6, 7]) + b() + r.choice(['Acceptance Criteria', 'acceptance criteria (1)', 'ACCEPTANCE CRITERIA', 'Notes', 'acceptance  criteria', '', 'My Acceptance Criteria', '\u0130 acceptance criteria']) + b()
    if way < .88:
        return b() + r.choice(['```', '~~~', '````', '``', '~~', '``` x', '~~~~ y', '```~~~'])
    return r.choice(TEXTS)


def text(r):
    return ''.join(line(r) + r.choice(ENDS) for _ in range(r.choice([0, 1, 2, 3, 5, 8])))


env = {k: v for k, v in os.environ.items() if not k.startswith(('BEADS', 'BD_', 'BR_', 'TOON'))} | {'NO_COLOR': '1', 'HOME': str(work)}


def run(program, folder, words):
    p = subprocess.run([program, *words], cwd=folder, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=30)
    return p.returncode, p.stdout, p.stderr


def worker(which):
    r = random.Random(seed * 1000 + which)
    got, shown = dict(same=0, unchecked=0, refused=0, different=0), []
    for turn in range(max(1, count // JOBS // 40)):
        folder = work / f'{which}-{turn}'
        (folder / '.beads').mkdir(parents=True)
        said = []
        with open(folder / '.beads/issues.jsonl', 'w') as f:
            for n in range(40):
                row = {"id": f"zz-{n}", "title": "one", "status": "open", "priority": 2, "issue_type": "task", "created_at": "2026-01-02T03:04:05Z", "updated_at": "2026-01-02T03:04:05Z"}
                if r.random() < .7:
                    row["acceptance_criteria"] = text(r)
                if r.random() < .7:
                    row["description"] = text(r)
                said.append(row)
                f.write(json.dumps(row) + '\n')
        (folder / '.beads/policy.yaml').write_text('close_policy: {require_close_reason: {enabled: true, min_length: 99999}, require_acceptance_criteria_satisfied: {enabled: true}}\n')
        run(br, folder, ['sync', '--import-only'])
        for n in range(40):
            words = ['close', f'zz-{n}', '--json', '--reason=done']
            a, b = run(br, folder, words), run(port, folder, words)
            if b[0] == 97 or a != b:
                got['refused' if b[0] == 97 else 'different'] += 1
                shown.append(('refused' if b[0] == 97 else 'different', said[n].get('acceptance_criteria'), said[n].get('description'), a, b))
            else:
                got['same'] += 1
                got['unchecked'] += a[1].count(b'"gate"') > 1
    return got, shown


with ThreadPoolExecutor(JOBS) as pool:
    out = list(pool.map(worker, range(JOBS)))
for what, criteria, description, a, b in [x for _, s in out for x in s][:SHOW]:
    print(what, repr(criteria), repr(description), '\n  br  ', a[0], repr(a[1][-400:]), '\n  port', b[0], repr((b[1] + b[2])[-400:]))
print('asked', sum(g['same'] + g['refused'] + g['different'] for g, _ in out), {k: sum(g[k] for g, _ in out) for k in out[0][0]})
