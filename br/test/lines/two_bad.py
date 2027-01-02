"""two_bad.py: lines for test/pairs.py: commands with two things wrong at once: which one br names"""
import itertools, shlex
def pairs(cmd, bad, tails):
    for a, b in itertools.combinations(bad, 2):
        if a.split()[0] == b.split()[0]: continue
        for x, y in ((a, b), (b, a)) if cmd == "" else ((a, b),):
            for t in tails: yield f"{cmd} {x} {y}{t}".strip()
new = ["--priority high", "--type ''", "--due nonsense", "--defer nonsense", "--agent-context '{bad'", "--agent-context @nofile.json", "--parent zz-none", "--status ''", "--labels 'a b'", "--deps zz-none", "--deps bad:zz-1", "--external-ref 'a b'", "--slug '!!'",
       "--description-file nofile.md", "--estimate nan", "--estimate -5", "--assignee ''", "--owner ''"]
up = ["--priority high", "--type ''", "--due nonsense", "--defer nonsense", "--agent-context '{bad'", "--parent zz-none", "--status ''", "--add-label 'a b'", "--remove-label 'a b'", "--set-labels 'a b'", "--external-ref 'a b'", "--title ''", "--estimate -5", "--claim", "--status closed",
      "--design-file nofile.md", "--description-file nofile.md", "--notes-file nofile.md", "--append-notes ''", "--session ''"]
L = []
for c in ("create Thing", "create ''", "create Thing --dry-run"): L += pairs(c, new, (" --json",) if "dry" in c or "''" in c else ("", " --json"))
L += pairs("q Thing", ["--priority high", "--type ''", "--labels 'a b'", "--estimate -5", "--parent zz-none", "--due nonsense"], ("", " --json"))
L += pairs("update zz-1", up, ("", " --json")); L += pairs("update zz-none", up, ("",)); L += pairs("update", up, ("",))
L += pairs("close zz-1", ["zz-none", "--reason ''", "--session ''", "--suggest-next", "--force", "zz-3"], ("", " --json"))
L += pairs("defer zz-1", ["zz-none", "--until nonsense", "zz-3", "--until ''"], ("", " --json"))
L += pairs("dep add zz-1", ["zz-none", "--type ''", "zz-1", "--type nonsense", "zz-2", "--metadata '{bad'"], ("", " --json"))
L += pairs("list", ["--priority high", "--status ''", "--type ''", "--sort nonsense", "--limit x", "--priority-min 9", "--created-after nonsense", "--format nonsense", "--offset -1", "--fields nonsense"], ("", " --json"))
L += pairs("ready", ["--priority high", "--type ''", "--sort nonsense", "--limit x", "--parent zz-none", "--format nonsense"], ("", " --json"))
L += pairs("search thing", ["--priority high", "--status ''", "--type ''", "--sort nonsense", "--limit x", "--priority-min 9"], ("", " --json"))
L += pairs("comments add zz-1", ["--author ''", "''", "--file nofile.md", "text"], ("", " --json"))
L += pairs("count", ["--by nonsense", "--priority high", "--status ''", "--type ''"], ("", " --json"))
L += pairs("stale", ["--days -1", "--status ''", "--limit x", "--days x"], ("", " --json"))
L = list(dict.fromkeys(L))
for i, l in enumerate(L): print(("--db -- " if i % 2 else "-- ") + l)
