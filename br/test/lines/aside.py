"""aside.py: lines for test/pairs.py: commands that open the tracker and neither import nor export, beside an issues.jsonl that has changed, unsaved issues, or both"""
T = "2026-01-02T03:04:05Z"
NEW = f"""--later-add '{{"id": "zz-9", "title": "Nine", "status": "open", "priority": 1, "issue_type": "task", "created_at": "{T}", "updated_at": "{T}"}}'"""
S = ["", NEW, "--later 'First=>Other'", "--later-add '<<<<<<< HEAD'", "--later-add '{bad'", """--sql "UPDATE issues SET title='mine' WHERE id='zz-1'; INSERT OR REPLACE INTO dirty_issues(issue_id, marked_at) VALUES('zz-1', '2026-01-02T03:04:05Z')\""""]
S += [S[5] + " " + NEW, S[5] + " --later 'First=>Other'", "--gone .beads/issues.jsonl", "--put .beads/issues.jsonl="]
S += ["""--sql "INSERT INTO config(key, value) VALUES('a.b', 'old')" """ + x for x in ("", NEW, "--later 'First=>Other'")]
C = """config set a.b c|config set a.b=c --json|config set default_priority 1|config set issue_prefix qq|config set issue_prefix --json qq|config set nope|config set display.color false -q|config delete a.b|config delete nope --json|config delete issue_prefix|config delete default_priority --json|config delete a.b -q
--no-db config set a.b c|--no-db config delete nope|--no-auto-import config set a.b c|--no-auto-import config delete a.b|--no-auto-flush config set a.b c|--no-auto-flush config delete a.b --json|--lock-timeout 200 config set a.b c|--allow-stale config delete a.b
agents --add --force|agents --check|agents --remove --force|agents --update --force|agents --add --dry-run|audit label int-x --label good|audit summary|config get a.b|config path|history prune --keep 1|history list|info|where|query list|vcs-status --json|schema issue|version""".replace("\n", "|").split("|")
for s in S:
    for c in C: print(f"--db {s} -- {c}".replace("  ", " "))
