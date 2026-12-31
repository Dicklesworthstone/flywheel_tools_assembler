"""regex_size.py BR PORT WORK COUNT SEED: where the crate refuses a pattern because its automaton is over 10 MiB, the port beside a live br.
For each piece the port's first refused number of repeats N is searched, and then br is asked at N-1 and N. WORK is a new folder. Env: JOBS=N."""
import json
import os
import pathlib
import random
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

br, port, work = sys.argv[1], sys.argv[2], pathlib.Path(sys.argv[3])
count, seed = int(sys.argv[4]), int(sys.argv[5])
JOBS = int(os.environ.get('JOBS', 6))
work.mkdir(parents=True)
PIECES = [r'\w', r'\W', r'\d', r'\D', r'\s', r'\S', '.', r'\pL', r'\p{Greek}', r'\p{Lu}', r'\P{Lu}', '[a-z]', '[^a-z]', '[é-ü]', '[a-zé]', 'a', 'ab', 'é', '日', r'[\w--a]', r'[\p{L}&&\p{Greek}]',
          'a?', 'a*', 'a+', '(a)', '(?:a|b)', '(?:ab|cd)', '(?:ab|ac|b|)', r'(?:\w|-)', r'\b', '$', '(?i:k)', '(?i:straße)', '(?:a{3}|b{2,5})', '(?:a{2,})', '(?:a*)*', '(a|bc)?', '(?:foo|foobar|fo|bar|baz|)',
          r'(?:\pL+ \pN)', '(?m:^a$)', r'(?-u:\w)', '(?s:.)', '(?R:.)', r'\p{Han}', r'\p{Any}', r'\p{age=6.0}', r'[^\pL\pN]', '(?:ab?|c)', '(?:éa|éb|日c)', '(?:[ab]c|[ab]d)', '(?:a|b|cd|c)']


def pattern(piece, n, how):
    return how.replace('X', piece).replace('N', str(n))


env = {k: v for k, v in os.environ.items() if not k.startswith(('BEADS', 'BD_', 'BR_', 'TOON'))} | {'NO_COLOR': '1', 'HOME': str(work)}
LINE = json.dumps({"id": "zz-1", "title": "one", "status": "open", "priority": 2, "issue_type": "task",
                   "created_at": "2026-01-02T03:04:05Z", "updated_at": "2026-01-02T03:04:05Z"})


def ask(program, folder, pat):
    (folder / '.beads/policy.yaml').write_text('close_policy: {require_close_reason: {enabled: true, min_length: 99999, regex: ' + json.dumps(pat) + '}}\n')
    p = subprocess.run([program, 'close', 'zz-1', '--json', '--reason=xyzab'], cwd=folder, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=60)
    return p.returncode, p.stdout, p.stderr


def worker(which):
    r = random.Random(seed * 1000 + which)
    folder = work / str(which)
    (folder / '.beads').mkdir(parents=True)
    (folder / '.beads/issues.jsonl').write_text(LINE + '\n')
    assert subprocess.run([br, 'sync', '--import-only'], cwd=folder, env=env, capture_output=True).returncode == 0
    good, bad = 0, []
    for i in range(count // JOBS):
        piece = PIECES[(which + i * JOBS) % len(PIECES)] if seed == 0 else ''.join(r.choice(PIECES) for _ in range(r.randint(1, 3)))
        how = r.choice(['(?:X){N}', '(?:X){N}', '^(?:X){N}', '(?:X){N}$', '(X){N}', '(?:X){N,}', '(?:X){0,N}', '(?:X){1,N}', '(?:(?:X){7}){N}', 'q(?:X){N}|z', '(?i)(?:X){N}'])
        low, high = 1, 400000           # low is taken, high is refused
        while high - low > 1:
            n = (low + high) // 2
            said = ask(port, folder, pattern(piece, n, how))
            if said[0] == 97:
                bad.append(('refused', piece, how, n))
                break
            if b'exceeds size limit' in said[1]:
                high = n
            else:
                low = n
        for n in (low, high):
            pat = pattern(piece, n, how)
            a, b = ask(br, folder, pat), ask(port, folder, pat)
            if a == b:
                good += 1
            else:
                bad.append(('different', piece, how, n, b'exceeds size limit' in a[1], b'exceeds size limit' in b[1]))
    return good, bad


with ThreadPoolExecutor(JOBS) as pool:
    said = list(pool.map(worker, range(JOBS)))
print('same', sum(g for g, _ in said), 'odd', sum(len(b) for _, b in said))
for x in [x for _, b in said for x in b][:20]:
    print(x)
