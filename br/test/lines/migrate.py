#!/usr/bin/env python3
"""migrate.py: lines for pairs.py: `sync --migrate-source-repo-path` (its plan, the plan applied, and applied twice), and the other modes of `sync`, in a folder
with and without a database"""
T = "2026-01-02T03:04:05Z"
row = lambda i, more="", status="open": '{"id":"%s","title":"T %s","status":"%s","priority":1,"issue_type":"task","created_at":"%s","updated_at":"%s"%s}' % (i, i, status, T, T, more)
note = ',"comments":[{"id":7,"issue_id":"zz-1","author":"a","text":"b","created_at":"%s"}]' % T
link = ',"dependencies":[{"issue_id":"zz-5","depends_on_id":"zz-99","type":"blocks","created_at":"%s","created_by":"a"}]' % T
STATES = {"FR": "", "SP": f"--add '{row('zz-5', ',\"source_repo_path\":\"/x/y\"')}'", "TB": f"--add '{row('zz-7', ',\"deleted_at\":\"2020-01-02T03:04:05Z\"', 'tombstone')}'",
          "TN": f"--add '{row('zz-7', ',\"deleted_at\":\"2026-12-02T03:04:05Z\"', 'tombstone')}'", "WI": f"--add '{row('zz-5', ',\"ephemeral\":true')}'", "NO": "--no-jsonl",
          "EM": "--jsonl /dev/null", "CF": "--put '.beads/config.yaml=issue_prefix: qq'", "BD": "--add '{'", "CO": f"--add '{row('zz-5', note)}'", "DE": f"--add '{row('zz-5', link)}'",
          "RF": f"--add '{row('zz-5', ',\"external_ref\":\"a\"')}' --add '{row('zz-6', ',\"external_ref\":\"a\"')}'"}
M = "sync --migrate-source-repo-path"
APPLY = f"{M} --apply --expect-plan-sha256"
OTHERS = """sync --merge | sync --merge --force-db | sync --merge --force-jsonl | sync --merge --force | sync --merge --json | sync --reconcile | sync --reconcile --dry-run
sync --reconcile --json | sync --reconcile-additive | sync --reconcile-additive --json | sync --witness | sync --witness --json | sync --status | sync --status --json | sync --import-only
sync --import-only --rename-prefix | sync --import-only --rebuild | sync --import-only --force | sync --import-only --skip-invalid-records | sync --flush-only
sync --flush-only --force | sync --flush-only --manifest | sync --flush-only --json | sync"""
words = lambda text: [c.strip() for c in text.replace("\n", " | ").split(" | ")]
for name, state in STATES.items():
    print(f"@{name} {state}".strip())
for name in STATES:
    for line in (f"{M} --json + {APPLY} PLAN", f"{M} --json + {APPLY} PLAN --json + {M} --json + list", M, f"{M} --json", f"{M} --dry-run", f"{M} --no-db", f"{APPLY} {'0' * 64}",
                 f"{M} + list", f"{M} + sync --status", f"{M} + {M}", f"list + {M}"):
        print(f"@{name} -- {line}")
    print(f"--tty 100 @{name} -- {M}")
for name in ("FR", "SP", "TB", "WI", "NO", "EM", "DE"):
    for command in words(OTHERS):
        print(f"@{name} -- {command}")
for name in ("SP", "WI", "TN", "CF"):
    for line in (M, f"{M} --json + {APPLY} PLAN + {M}"):
        print(f"--db @{name} -- {line}")
