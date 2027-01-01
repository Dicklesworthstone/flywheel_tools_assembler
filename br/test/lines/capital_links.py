"""capital_links.py: lines for pairs.py: links to EXTERNAL:.. in capitals. br's SQL takes them for links to another project (LIKE knows no capitals), its other code doesn't"""
LINK = "INSERT INTO dependencies(issue_id, depends_on_id, type, created_at, created_by) VALUES "
ROWS = [("zz-1", "EXTERNAL:a:b", "related"), ("zz-1", "External:a:b", "blocks"), ("zz-2", "eXternal:a:b", "parent-child"), ("zz-1", "externa:a", "related")]
for row in ROWS:
    for more in ("", ", ('zz-1', 'zz-gone', 'related', '2026-01-02T03:04:05Z', 'ann')", ", ('zz-gone', 'external:a:b', 'related', '2026-01-02T03:04:05Z', 'ann')"):
        sql = f"{LINK}('{row[0]}', '{row[1]}', '{row[2]}', '2026-01-02T03:04:05Z', 'ann'){more}"
        for form in ("doctor", "doctor --json", "doctor --repair", "doctor --repair --dry-run", "ready --json", "blocked", "dep list zz-1", "show zz-1", "sync --flush-only --force", "close zz-1"): print(f'--db --sql "{sql}" -- {form}')
