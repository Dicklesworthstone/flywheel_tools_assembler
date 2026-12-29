"""across_states.py: more states of other trackers, as lines for pairs.py: across2.lines"""
import pathlib
import runpy
M = runpy.run_path(str(pathlib.Path(__file__).with_name("across.py")))
issue, put, ROUTES, E1, E2, T = (M[k] for k in ("issue", "put", "ROUTES", "E1", "E2", "T"))
out = []
ALL = f"{ROUTES} {E1} {E2}"
forms = ["", "--json"]
for f in forms:
    for local in ("--db", ""):
        # the lock of another tracker
        for held in ("e1/.beads/.write.lock", "e2/.beads/.write.lock", ".beads/.write.lock"):
            for words in ("ea-1", "zz-1 ea-1", "eb-1 ea-1 zz-1", "ea-9 eb-1"):
                out.append(f"{local} {ALL} --held {held} -- show {words} {f} --lock-timeout 150")
        out.append(f"{local} {ALL} --held e1/.beads/.write.lock -- comments list ea-1 {f} --lock-timeout 150")
        out.append(f"{local} {ALL} --held e1/.beads/.write.lock -- show ea-1 --no-db {f} --lock-timeout 150")
        # last-touched
        for word in ("ea-1", "ea-9", "eb-2.1", "ec-1", "zz-1", "ea1"):
            out.append(f"{local} {ALL} --put .beads/last-touched={word} -- show {f}")
            out.append(f"{local} {ALL} --put .beads/last-touched={word} -- show {f} --no-db")
        out.append(f"{local} {ALL} --put .beads/last-touched=ea-1 -- show {f} --no-auto-import")
        # comments
        for word in ("ea-1", "ea-2", "ea-9", "ea-ab", "ec-1", "eb-1", "zz-1", "ea1"):
            for g in (f, f + " --no-db", f + " -q", f + " --no-auto-import"):
                out.append(f"{local} {ALL} -- comments list {word} {g}")
            out.append(f"{local} {ALL} -- comments {word} {f}")
        out.append(f"{local} {ALL} -- comments list ea-1 --format toon".replace(" --format toon", " --format toon") if False else f"{local} {ALL} -- comments ea-1 {f} --allow-stale")
        for extra in (put("e1/.beads/config.yaml", "a: [1"), put("e1/.beads/policy.yaml", "close_policy: 3"), put("e1/.beads/policy.yaml", "other: 1"), put(".beads/policy.yaml", "other: 1"),
                      put(".beads/policy.yaml", "close_policy: 3"), put(".beads/config.yaml", "a: [1"), put("e1/.beads/config.yaml", "no-db: true"), put(".beads/config.yaml", "no-db: true"),
                      put(".beads/config.yaml", "no-auto-import: true"), put("e1/.beads/metadata.json", "{"), put("e1/.beads/metadata.json", '{"database":3}'),
                      put("e1/.beads/routes.jsonl", '{"prefix":"ea-","path":"../e2"}'), put("e1/.beads/redirect", "../../e2/.beads"), put("e1/.beads/config.yaml", 'issue_prefix: "--"'),
                      "--env BR_DISABLE_READ_ONLY_FAST_OPEN=1", "--env BR_INHERITED_CONTEXT=1", "--env BR_OUTPUT_FORMAT=toon", "--env BR_OUTPUT_FORMAT=json", "--env BD_DB=x.db", "--env BEADS_DB=.beads/beads.db"):
            for cmd in ("show ea-1", "show zz-1 ea-1", "show ea-1 zz-1 eb-1", "comments list ea-1", "show zz-1"):
                out.append(f"{local} {ALL} {extra} -- {cmd} {f}")
        for cmd in ("show ea-1", "show ea-1 zz-1", "comments list ea-1"):
            out.append(f"{local} {ALL} -- {cmd} {f} --db .beads/beads.db")
            out.append(f"{local} {ALL} -- {cmd} {f} --db .beads/beads.db --no-auto-import")
            out.append(f"{local} {ALL} -- {cmd} {f} --allow-stale")
            out.append(f"{local} {ALL} -- {cmd} {f} --no-auto-flush --no-auto-import")
            out.append(f"{local} {ALL} -- {cmd} {f} --actor bob")
            out.append(f"{local} {ALL} --mode e1/.beads=555 -- {cmd} {f}")
            out.append(f"{local} {ALL} --mode e1/.beads/issues.jsonl=000 -- {cmd} {f}")
            out.append(f"{local} {ALL} --mode .beads=555 -- {cmd} {f}")
    # databases that were there, and then the file changed
    made = "--br 'list --db e1/.beads/beads.db' --br 'list --db e2/.beads/beads.db'"
    changed = put("e1/.beads/issues.jsonl", issue("ea-1", title="Later"), issue("ea-7"))
    for cmd in ("show ea-1", "show ea-7 zz-1", "show ea-2", "show ea-1 eb-1", "comments list ea-1", "comments list ea-2"):
        for g in ("", "--no-auto-import", "--allow-stale", "--no-db", "--no-auto-flush"):
            out.append(f"--db {ALL} {made} --after {changed} -- {cmd} {f} {g}")
        out.append(f"--db {ALL} {made} -- {cmd} {f}")
        out.append(f"--db {ALL} {made} --after {put('e1/.beads/config.yaml', 'no-auto-import: true')} {changed} -- {cmd} {f}")
        out.append(f"--db {ALL} {made} --after --put 'e1/.beads/issues.jsonl={{\\n' -- {cmd} {f}")
        out.append(f"--db {ALL} {made} --after --gone e1/.beads/issues.jsonl -- {cmd} {f}")
        out.append(f"--db {ALL} {made} --after --put 'e1/.beads/beads.db=nothing' -- {cmd} {f}")
        out.append(f"--db {ALL} {made} --after --put '.beads/beads.db=nothing' -- {cmd} {f} --no-auto-import")
        out.append(f"--db {ALL} {made} --after --put '.beads/beads.db=nothing' -- {cmd} {f}")
        out.append(f"--db {ALL} {made} --after --mode e1/.beads/beads.db=444 -- {cmd} {f}")
        out.append(f"--db {ALL} {made} --after --mode e1/.beads=555 -- {cmd} {f}")
        out.append(f"--db {ALL} {made} --after --mode .beads=555 -- {cmd} {f}")
lines = list(dict.fromkeys(" ".join(l.split(" ")).replace("  ", " ").strip() for l in out))
print("\n".join(lines))
