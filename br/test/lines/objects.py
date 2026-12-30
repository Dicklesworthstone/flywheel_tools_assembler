"""objects.py COUNT SEED: lines for pairs.py: JSON objects of 1 to 400 keys, some of them doubled or nested, through update and create --agent-context"""
import random
import sys

r = random.Random(int(sys.argv[2]))


def obj(n, depth):
    names = [f"k{r.randrange(10 ** r.randint(1, 4))}" for _ in range(max(1, n - n // 5))]
    out = []
    for i in range(n):
        key = r.choice(names) if r.random() < 0.4 else names[i % len(names)]
        v = obj(r.randint(0, 40), depth - 1) if depth and r.random() < 0.05 else r.choice([str(r.randrange(1000)), f'"v{i}"', "null", "true", "[1,2]"])
        out.append(f'"{key}":{v}')
    return "{" + ",".join(out) + "}"


for i in range(int(sys.argv[1])):
    n = r.choice([1, 2, 7, 8, 9, 15, 16, 17, 31, 32, 33, 34, 63, 64, 65, 66, 127, 128, 129, 200, 400])
    o = obj(n, 2)
    print(f"--db -- update zz-1 --agent-context '{o}' + show zz-1 --json" if i % 2 else f"--db -- create Thing --parent zz-2 --agent-context '{o}' + list --json")
