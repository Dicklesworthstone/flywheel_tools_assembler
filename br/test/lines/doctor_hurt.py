"""doctor_hurt.py [FORM..]: lines for pairs.py: doctor beside a damaged first page of each table and index, as one whose kind nobody knows and as zeros.
A `doctor --repair` that isn't only a --dry-run keeps fewer files than br's, and counts its own: doctor_random.py compares that one.
br asks a `sqlite3` that it finds in PATH, which this port doesn't start yet: so PATH has only git."""
import sys
TREES = """blocked_issues_cache capacity_exemption_history capacity_exemptions capacity_occupancy child_counters close_metadata comments config dependencies dirty_issues events export_hashes gate_result_history gate_results issues labels metadata
 sqlite_sequence idx_blocked_cache_blocked_at idx_capacity_occupancy_actor idx_comments_issue idx_config_key idx_dependencies_blocking idx_dependencies_depends_on idx_dependencies_issue idx_dependencies_type idx_dirty_issues_marked_at
 idx_events_issue idx_gate_results_issue idx_issues_external_ref_unique idx_issues_list_active_order idx_issues_ready idx_issues_status idx_issues_updated_at idx_labels_issue idx_labels_label idx_metadata_key sqlite_autoindex_blocked_issues_cache_1
 sqlite_autoindex_dependencies_1 sqlite_autoindex_dirty_issues_1 sqlite_autoindex_export_hashes_1 sqlite_autoindex_issues_1 sqlite_autoindex_labels_1""".split()
GIT = "--link bin/git=/usr/bin/git --env PATH=HERE/bin"
for form in sys.argv[1:] or ["doctor", "doctor --json", "doctor --repair --dry-run", "doctor --repair-indexes"]:
    for tree in TREES:
        for kind in ("", ":zero"): print(f"--db {GIT} --after --hurt {tree}{kind} -- {form}")
