"""routes.py: odd lines of routes.jsonl, odd folders and odd redirects behind a route, as lines for pairs.py: routes.lines"""
import json

T = "2026-01-02T03:04:05Z"


def issue(i):
    return json.dumps({"id": i, "title": f"T {i}", "status": "open", "priority": 2, "issue_type": "task", "created_at": T, "updated_at": T}, separators=(",", ":"))


E1 = "--put 'e1/.beads/issues.jsonl=" + issue("ea-1") + "\\n'"
GOOD = "--put '.beads/routes.jsonl={\"prefix\":\"ea-\",\"path\":\"e1\"}\\n'"
OTHER = ['--mode e1/.beads=000', "--put 'e1/.beads/metadata.json={\"database\":\"sub/x.db\"}'", "--put 'e1/.beads/metadata.json={\"database\":\"/nowhere/x.db\"}'",
         "--put e1/.beads/redirect=/nowhere", "--put e1/.beads/redirect=../nowhere", "--put e1/.beads/redirect=issues.jsonl", "--put e1/.beads/redirect=", "--put e1/.beads/redirect=.",
         "--put e1/.beads/redirect=../../e4/.beads --put e4/.beads/redirect=../../e1/.beads", "--link e1/.beads/redirect=nowhere", "--mode e1/.beads/redirect=755",
         "--put e1/.beads/redirect=x --mode e1/.beads/redirect=000", "--put 'e1/.beads/redirect=../../e4/.beads\\nmore'"]
ROUTES = ['[]', '3', 'null', '"x"', 'true', '1.5', '-3', '18446744073709551616', '1e999', '{}', '{"prefix":3,"path":"e1"}', '{"prefix":"ea-","path":null}', '{"path":"e1"}', '{"prefix":"ea-"}',
          '{"prefix":"ea-","prefix":"b","path":"e1"}', '{"prefix":"ea-","path":"e1","path":"e2"}', '["ea-","e1"]', '["ea-"]', '["ea-","e1",3]', '["ea-",3]', '[3,"e1"]', '{"prefix":"ea-","path":"e1"} x',
          '{"prefix":"ea-","path":["e1"]}', '{"prefix":true,"path":"e1"}', '{"prefix":{"a":1},"path":"e1"}', '{"prefix":1.5,"path":"e1"}', '{"prefix":-3,"path":"e1"}', '{"prefix":null,"path":"e1"}',
          '{"prefix":"ea-","path":"e1",}', '{"prefix":"ea-" "path":"e1"}', '{"prefix":"ea-","path":"e1"', '{"prefix":"ea-","path":"e1', '{"prefix":"ea-","path"', '{"prefix"', '{', '[', '["ea-"', '["ea-",',
          'x', '{"pre\\u0066ix":"ea-","path":"e1"}', '{"prefix":"ea\\u002d","path":"e\\u0031"}', '{"prefix":"ea-","path":"\\ud800"}', '{"prefix":"ea-","path":"e1","more":\\ud800}', '{"more":[1,{"a":[]}],"prefix":"ea-","path":"e1"}',
          '{"more":1e999,"prefix":"ea-","path":"e1"}', '{"more":01,"prefix":"ea-","path":"e1"}', ' {"prefix" : "ea-" , "path" : "e1" } ', '{"prefix":" ea- ","path":" e1 "}', '{"prefix":"ea-","path":"e1"}{}',
          '{3:1}', '{"prefix":"","path":"e1"}', '{"prefix":"-","path":"e1"}', '# comment', '// comment', '{"prefix":"ea-","path":"e1"}\\r', '\\t', '[[]]', '[null,"e1"]', '[true]', '[{}]', '"ea-']
out = []
for f in ("", "--json", "--no-db"):
    for local in ("--db", ""):
        for one in OTHER:
            out.append(f"{local} {GOOD} {E1} {one} -- show ea-1 {f}")
        if f == "--no-db" and local:
            continue
        for r in ROUTES:
            r = r.replace("\\u", "\\\\u").replace("\\ud", "\\ud")
            out.append(f"{local} --put '.beads/routes.jsonl={r}\\n' {E1} -- show ea-1 {f}")
for r in ROUTES:
    r = r.replace("\\u", "\\\\u")
    out.append(f"--db --put '.beads/routes.jsonl={{\"prefix\":\"eb-\",\"path\":\"e1\"}}\\n\\n{r}\\n' {E1} -- show zz-1 + update zz-1 --title x + close zz-1 + comments add zz-1 hi")
lines = list(dict.fromkeys(" ".join(line.split(" ")).replace("  ", " ").strip() for line in out))
print("\n".join(lines))
