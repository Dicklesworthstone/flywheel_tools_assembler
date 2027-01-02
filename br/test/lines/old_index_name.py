"""old_index_name.py: lines for test/pairs.py: a database of an old schema whose index of `issues` has another name than the engine expects (real trackers have that): br warns, and a few commands go on"""
import shlex
R = "sqlite_autoindex_issues_rebuild_tmp_1"
S = {"slot": f"UPDATE sqlite_master SET name='{R}' WHERE name='sqlite_autoindex_issues_1';",
     "text": f"UPDATE sqlite_master SET name='{R}', sql='CREATE UNIQUE INDEX \"{R}\" ON \"issues\"(\"id\")' WHERE name='sqlite_autoindex_issues_1';",
     "gone": "UPDATE sqlite_master SET tbl_name='gone' WHERE name='idx_events_actor';"}
C = """where|where --json|info|info --json|audit summary|audit summary --json|audit log zz-1|audit log zz-1 --json|audit log nix|audit record --kind llm_call --response x|audit label a b|label list|label list zz-1|label list zz-1 --json|label list-all|gate list|gate list --json|gate report zz-1|capacity exemptions|capacity exemptions --json|capacity status
epic close-eligible|epic close-eligible --dry-run|epic close-eligible --dry-run --json|epic status|config list|config get issue_prefix|config get issue_prefix --json|config path|config set a.b c|config delete a.b|history list|query list|query run x|orphans|orphans --json|stats|status|scheduler|sync --status|sync --witness|sync --merge|sync --reconcile|sync --flush-only|sync --import-only
doctor|dep cycles|dep list zz-1|dep tree zz-1|comments list zz-1|coordination status|changelog|lint|version|list|show zz-1|create New|--no-db where|--no-db where --json|--no-db info|--no-db info --json|--no-db list|--no-db audit summary|--no-db label list zz-1|--no-db config list|--no-db update zz-1 --title x|--no-auto-import where
--no-auto-import info --json|--no-auto-import audit summary|--no-auto-import label list zz-1|--no-auto-import --no-auto-flush where|--no-auto-import --no-auto-flush label list zz-1|--no-auto-import --no-auto-flush audit summary --json|--allow-stale where --json|--allow-stale label list zz-1|--no-auto-flush epic close-eligible --dry-run|sync --merge --json|sync --merge --force-db|sync --merge --force-jsonl --json|sync --merge --dry-run|sync --merge --no-auto-import|--no-db sync --merge|--no-db sync --reconcile|--lock-timeout 50 sync --merge|-v where|-q where|-q audit summary"""
for n, v in (("text", 4), ("slot", 4), ("text", 17), ("gone", 9)):
    for c in C.replace("\n", "|").split("|"):
        print(f"--db --sql {shlex.quote('PRAGMA writable_schema=ON; ' + S[n] + f' PRAGMA user_version={v}')} -- {c}")
import sys
if len(sys.argv) > 1:                                             # newer and older clean schemas, and the lock files gone
    for v in (20, 25, 18, 9):
        for c in C.replace("\n", "|").split("|"): print(f"--db --sql 'PRAGMA user_version={v}' -- {c}")
