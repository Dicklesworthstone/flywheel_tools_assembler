"""projects_more.py: every other command beside configured projects (projects.py has the ones that ask them), several projects, settings of its own and of the other
tracker; ids of other trackers (routes.jsonl) together with projects, also where both are the same folder; and what a close sets free: lines for pairs.py"""
import contextlib
import io
import pathlib
import runpy

with contextlib.redirect_stdout(io.StringIO()):
    globals().update({k: v for k, v in runpy.run_path(str(pathlib.Path(__file__).with_name("projects.py"))).items() if k.isupper() or k == "issue"})

ALL = """coordination status|coordination status --json|count --by-status|count --json|lint|lint --json|list|list --json --all|list --status blocked|epic status|epic status --json|epic close-eligible --json
status|status --json|stats --robot|changelog --json|search T --json|search zz|info|info --json|where --json|config list|config get external_projects.other|config list --json|doctor|doctor --json|sync --status --json|sync --status
sync --flush-only|sync --import-only|sync --flush-only --json|create Newone --parent zz-2|create Newone --parent zz-2 --deps external:other:cap9 --json|q Newone --parent zz-2|update zz-a --status in_progress --json|update zz-a --claim --actor ann
close zz-a --json|close zz-b --suggest-next --json|close zz-1 --suggest-next|reopen zz-2|reopen zz-a|dep add zz-1 external:other:cap1|dep add zz-1 external:nope:cap --json|dep add zz-1 external:other:cap2 --type related|dep remove zz-a external:other:cap1 --json
dep remove zz-b external:other:cap2|dep cycles --json|dep cycles|graph --json|graph --all --json|orphans --json|label list zz-a|label add zz-a hot|delete zz-a --force --json|delete zz-b --dry-run|defer zz-a --until tomorrow|undefer zz-a|comments add zz-a hi --json
comments list zz-a --json|show zz-a zz-c --json|show zz-e|show zz-p --json|history list --json|ready --sort oldest --json|ready --include-deferred|ready --type task --json|ready --label x --json|ready --epic zz-p --json|blocked --type epic --json|blocked --assignee ann
dep list zz-p.2 --json|dep list zz-1 --direction both|dep tree zz-p --json|dep tree zz-e --direction both --json|scheduler --json --limit 2|query list --json|capacity --json|ready --robot|blocked --robot|agents --check""".replace("\n", "|").split("|")
THREE = f"{BIG} --put '.beads/config.yaml=external_projects:\\n  other: o1\\n  nobody: o2\\n  third: o3\\n' {PUT} --put 'o2/.beads/issues.jsonl={issue('q-1', labels=['provides:cap'], **CLOSED)}\\n' {MADE}"
lines = [f"{SOUND} -- {c}" for c in ALL]
some = ["ready", "ready --json", "blocked", "blocked --json", "stats --json", "scheduler --json", "show zz-c", "show zz-c zz-b --json", "dep list zz-c", "dep tree zz-c --json", "coordination status --json", "close zz-c --suggest-next --json", "status"]
lines += [f"{THREE} -- {c}" for c in some]
newer = f"{SOUND} --after --put 'o1/.beads/issues.jsonl={MORE}'"
lines += [f"{newer} -- {c}" for c in ("status --json", "ready --type task", "blocked --type task --json", "coordination status --json", "close zz-1 --suggest-next --json", "count --json", "ready + ready --json + blocked", "ready + show zz-b", "blocked --json + sync --status --json")]
for conf in ("no-db: true", "no-auto-import: true", "no-auto-flush: true", "issue_prefix: yy", "display:\\n  color: always", "sync:\\n  auto_import: false"):
    lines += [f"{BIG} --put '.beads/config.yaml=external_projects:\\n  other: o1\\n{conf}\\n' {PUT} {MADE} --after --put 'o1/.beads/issues.jsonl={MORE}' -- {c}" for c in ("ready --json", "blocked", "show zz-b --json", "dep list zz-b")]
    lines += [f"{newer} --put 'o1/.beads/config.yaml={conf}\\n' -- {c}" for c in ("ready --json", "blocked", "show zz-b --json", "dep list zz-b")]

# ids of another tracker
ASKS = [("external:other:cap1", "blocks"), ("external:other:cap2", "blocks")]
OWN_ONE = f"--db --add '{issue('zz-a', ASKS)}' --add '{issue('zz-q', labels=['provides:cap1'], **CLOSED)}'"
ROUTE = "--put '.beads/routes.jsonl={\"prefix\":\"ee-\",\"path\":\"%s\"}\\n'"
E_MADE = "--br 'list --db e1/.beads/beads.db'"
E3 = issue("ee-3", labels=["provides:cap1"], **CLOSED) + "\\n"


def e1(deps, more=""):
    return f"--put 'e1/.beads/issues.jsonl={issue('ee-1', deps)}\\n{issue('ee-2')}\\n{more}'"


def conf(folder, path):
    return f"--put '{folder}.beads/config.yaml=external_projects:\\n  other: {path}\\n'"


BOTH = f"{OWN_ONE} {ROUTE % 'e1'} {conf('', 'e1')}"
ROUTED = {
    "own links, the other tracker has none": f"{OWN_ONE} {ROUTE % 'e1'} {conf('', 'o1')} {PUT} {MADE} {e1([])} {E_MADE}",
    "it has links, but no projects": f"{OWN_ONE} {ROUTE % 'e1'} {conf('', 'o1')} {PUT} {MADE} {e1(ASKS)} {E_MADE}",
    "its project by dots": f"{OWN_ONE} {ROUTE % 'e1'} {conf('', 'o1')} {PUT} {MADE} {e1(ASKS)} {conf('e1/', '../o1')} {E_MADE}",
    "its project below itself": f"{OWN_ONE} {ROUTE % 'e1'} {conf('', 'o1')} {PUT} {MADE} {e1(ASKS)} {conf('e1/', 'o1')} {PUT.replace(chr(39) + 'o1/', chr(39) + 'e1/o1/')} {E_MADE}",
    "it is the project": f"{BOTH} {e1([], E3)} {E_MADE}",
    "it is the project, without a database": f"{BOTH} {e1([], E3)}",
    "it is the project, and its file is newer": f"{BOTH} {e1([])} {E_MADE} --after {e1([], E3)}",
    "it is the project, and our file is newer": f"{BOTH} {e1([], E3)} {E_MADE} --later-add '{issue('zz-n', ASKS)}'",
    "whole paths": f"{OWN_ONE} {ROUTE % 'HERE/e1'} {conf('', 'HERE/o1')} {PUT} {MADE} {e1(ASKS)} {conf('e1/', 'HERE/o1')} {E_MADE}",
    "both ask the same one, which has no database": f"{OWN_ONE} {ROUTE % 'HERE/e1'} {conf('', 'HERE/o1')} {PUT} {e1(ASKS)} {conf('e1/', 'HERE/o1')} {E_MADE}",
    "it asks us": f"{OWN_ONE} {ROUTE % 'e1'} {e1(ASKS)} {conf('e1/', 'HERE/')} {E_MADE}",       # with a newer file of our own br waits 30 seconds for its own lock here
    "each asks the other": f"{BOTH} {e1(ASKS)} {conf('e1/', 'HERE/')} {E_MADE}",
}
lines += [f"{s} -- {c}" for s in ROUTED.values() for c in (
    "show ee-1", "show ee-1 --json", "show zz-a ee-1 --json", "show ee-1 zz-a", "show ee-1 --json --no-auto-import", "show zz-a ee-1 --no-db", "show ee-2 zz-1 --json", "show ee-1 zz-a ee-2", "show ee-1 --json --allow-stale", "ready --json")]

# what a close sets free: links to other projects don't count there
FREED = [[issue("zz-a", [("zz-1", "blocks"), ("external:o:c", "blocks")])], [issue("zz-a", [("external:o:c", "blocks")])],
         [issue("zz-p", [("external:o:c", "blocks"), ("zz-1", "blocks")], issue_type="epic"), issue("zz-p.1", [("zz-p", "parent-child")])],
         [issue("zz-a", [("zz-1", "waits-for"), ("external:o:c", "waits-for")]), issue("zz-b", [("zz-1", "conditional-blocks"), ("external:x", "conditional-blocks")])]]
lines += [f"{db}{' '.join(f'--add {chr(39)}{i}{chr(39)}' for i in some_issues)} -- {c}" for some_issues in FREED for db in ("--db ", "") for c in (
    "close zz-1 --suggest-next --json", "close zz-1 --suggest-next", "close zz-1 --suggest-next --json --no-db", "close zz-a --suggest-next --json", "close zz-p.1 --suggest-next --json --force")]
print("\n".join(dict.fromkeys(lines)))
