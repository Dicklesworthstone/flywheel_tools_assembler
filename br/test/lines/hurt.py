"""hurt.py: the first page of one table or index is no page of a tree any more. Beside most of them br changes what it was asked to, beside some it makes the database anew,
and beside some it refuses. A command that only reads refuses if it comes to that page. Lines for pairs.py"""
TABLES = "blocked_issues_cache capacity_exemption_history capacity_exemptions capacity_occupancy child_counters close_metadata comments config dependencies dirty_issues events export_hashes gate_result_history gate_results issues labels metadata".split()
INDEXES = """blocked_cache_blocked_at capacity_exemption_history_issue capacity_exemptions_capacity capacity_occupancy_actor capacity_occupancy_harness
capacity_occupancy_session close_metadata_bypassed close_metadata_recorded_at comments_created_at comments_issue config_key dependencies_blocking
dependencies_depends_on dependencies_depends_on_type dependencies_issue dependencies_thread dependencies_type dirty_issues_marked_at events_actor
events_created_at events_issue events_type gate_result_history_issue gate_result_history_scope gate_results_issue issues_assignee issues_content_hash
issues_created_at issues_defer_until issues_due_at issues_ephemeral issues_external_ref_unique issues_issue_type issues_list_active_order issues_pinned
issues_priority issues_ready issues_status issues_status_priority_created issues_tombstone issues_updated_at labels_issue labels_label metadata_key""".split()
AUTO = "blocked_issues_cache capacity_exemptions capacity_occupancy child_counters close_metadata dependencies dirty_issues export_hashes gate_results issues labels".split()
COMMANDS = """close zz-1 --json|update zz-2 --title y --json|create T --type bug -l a --json|comments add zz-1 hi --json|label add zz-1 l --json|dep add zz-1 zz-3 --json|update zz-1 --status in_progress|defer zz-2 --json|q T|close zz-9
label remove zz-1 a|update zz-1 --priority 0 --no-auto-flush|config set a.b c|reopen zz-3|sync --flush-only --json|delete zz-3 --force|close zz-2 --reason x --no-auto-import|create T --parent zz-99 --dry-run""".replace("\n", "|").split("|")
READS = """list --json|show zz-1 --json|ready|stats --json|blocked --json|search T --json|label list zz-1|label list-all|audit log zz-1|audit summary|orphans|comments list zz-2|dep list zz-3|dep tree zz-3|dep cycles
graph zz-3|graph --all|stale|lint|lint zz-1|changelog|epic status|query list|sync --status|sync --reconcile --dry-run|coordination status --json|scheduler --json|list --no-auto-import --no-auto-flush|count --by status --json
list --assignee ann --json|list --label a|list --fields id,title --json|ready --label a --json|blocked --detailed|stats --no-activity|status --no-activity --json|search T --status open --json|config list|show zz-99|list|count""".replace("\n", "|").split("|")
TREES = [*TABLES, *("idx_" + i for i in INDEXES), *(f"sqlite_autoindex_{a}_1" for a in AUTO)]
for n, tree in enumerate(TREES):
    for k in range(5):
        command = COMMANDS[(n * 5 + k) % len(COMMANDS)]
        if (tree, command[:8]) != ("idx_dependencies_depends_on", "create T"):              # its random id isn't in issues.jsonl, so nobody could mask it
            print(f"--db --hurt {tree} -- {command}")
    for k in range(7):
        print(f"--db --hurt {tree} -- {READS[(n * 7 + k) % len(READS)]}")
for k, damage in enumerate(("zero", "kind", "cells", "begin")):                         # and other DAMAGE than 0xff
    for n, tree in enumerate(TREES):
        command = COMMANDS[(n * 3 + k * 7 + 1) % len(COMMANDS)]
        if not command.startswith("create T --type"):
            print(f"--db --hurt {tree}:{damage} -- {command}")
        print(f"--db --hurt {tree}:{damage} -- {READS[(n * 5 + k * 11) % len(READS)]}")
