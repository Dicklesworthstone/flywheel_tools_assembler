"""across_more.py: odd files behind a route, as lines for pairs.py: across3.lines"""
import pathlib
import runpy
M = runpy.run_path(str(pathlib.Path(__file__).with_name("across.py")))
issue, put, ROUTES, E1, E2 = (M[k] for k in ("issue", "put", "ROUTES", "E1", "E2"))
ALL, out = f"{ROUTES} {E1} {E2}", []
R = lambda *rows: put(".beads/routes.jsonl", *rows)
for f in ("", "--json", "--no-db"):
    for cmd in ("show ea-1", "show zz-1 ea-1", "show ea-1 zz-1", "comments list ea-1"):
        for local in ("--db", ""):
            for odd in ("--link e1/.beads/beads.db=nowhere", "--put e1/x.db=nothing --link e1/.beads/beads.db=../x.db", "--put 'e1/.beads/beads.db=not a database'", "--mode e1/.beads/beads.db=755",
                        "--put e1/.beads/.write.lock/x=1", "--mode e1/.beads/.write.lock=755", "--link e1/.beads/.write.lock=nowhere", "--put e1/.beads/.write.lock= --mode e1/.beads/.write.lock=444",
                        "--put e1/.beads/beads.db-wal=xx", "--put e1/.beads/beads.db-journal=xx", "--put e1/.beads/metadata.json='{\"database\":\"sub/x.db\"}'", "--put e1/.beads/redirect=/nowhere",
                        "--put e1/.beads/redirect=../../e2/.beads", "--put e1/.beads/redirect=../../.beads", "--put e1/.beads/.sync-merge-pending=1", "--put e1/.beads/issues.base.jsonl=x",
                        "--put e1/.beads/last-touched=ea-2", "--mode e1/.beads=000", "--mode e1=000", "--mode e1/.beads=333"):
                out.append(f"{local} {ALL} {odd} -- {cmd} {f}")
        routes = [R('{"prefix":"ea-","path":"HERE/e1"}'), R('{"prefix":"ea-","path":"e1/.beads"}'), R('{"prefix":"ea-","path":"e1/"}'), R('{"prefix":"ea-","path":"./e1"}'), R('{"prefix":"ea-","path":"../w/e1"}'),
                  R('{"prefix":"ea-","path":"."}'), R('{"prefix":"ea","path":"e1"}'), R('{"prefix":"e","path":"e1"}'), R('{"prefix":"EA-","path":"e1"}'), R('{"prefix":"ea-","path":""}'),
                  R('{"prefix":"ea-","path":"e2"}', '{"prefix":"ea-","path":"e1"}'), R('{"prefix":"ea-1","path":"e2"}', '{"prefix":"ea-","path":"e1"}'), R('{"prefix":"ea-","path":"e1","more":3}'), R('{"prefix":"ea-"}'),
                  R("", '{"prefix":"ea-","path":"e1"}', ""), R('{"prefix":"ea-","path":"e1"'), R("[]"), R('{"prefix":3,"path":"e1"}'), R('{"prefix":"zz-","path":"e1"}'), R('{"prefix":"ea-","path":"link"}') + " --link link=e1",
                  R('{"prefix":"ea-","path":"e3"}') + " --mode e3=755", R('{"prefix":"ea-","path":"e3"}') + " --mode e3/=755 --put e3/.beads=file", R('{"prefix":"ea-","path":"e3"}') + " --put e3=file"]
        for r in routes:
            out.append(f"--db {r} {E1} {E2} -- {cmd} {f}")
            out.append(f"{r} {E1} {E2} -- {cmd} {f}")
lines = list(dict.fromkeys(" ".join(l.split(" ")).replace("  ", " ").strip() for l in out))
print("\n".join(lines))
