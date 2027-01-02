"""only_locks.py: lines for pairs.py: the commands that only lock beside the database, and change something else: config set, audit record, audit label, agents; beside a schema that lacks something, rows that say a merge
waits, keys that are there twice, a newer issues.jsonl, damage and lock files that others may read"""
import shlex
COMMANDS = ("config set no-db=true", "config set other=3", "audit record --kind note --response hi", "agents --add --force", "config delete other")
STATES = [f"--sql {shlex.quote(s)}" for s in (
    "drop table gate_results", "drop table events", "drop table labels", "drop table config", "drop table metadata", "drop index idx_metadata_key", "drop index idx_events_type", "drop table child_counters; drop index idx_issues_status",
    "insert into metadata(key, value) values ('other','x'); insert into metadata(key, value) values ('other','y')", "insert into config(key, value) values ('other','x'); insert into config(key, value) values ('other','y')",
    "insert into metadata(key, value) values ('sync_merge_pending_v1','{}')", "insert into metadata(key, value) values ('sync_merge_pending_v2','{}')", "drop table gate_results; insert into metadata(key, value) values ('sync_merge_pending_v2','{}')",
    "update metadata set value='true' where key='needs_flush'", "pragma user_version=18", "pragma user_version=20", "create table more(a)", "delete from metadata")]
STATES += ["--later", "--gone .beads/issues.jsonl", "--hurt issues", "--hurt config", "--hurt metadata", "--hurt idx_metadata_key", "--hurt idx_events_type:zero", "--hurt sqlite_sequence", "--after --cut .beads/beads.db=4096", "--after --cut .beads/beads.db=50",
           "--after --put .beads/beads.db=text", "--after --put .beads/beads.db=", "--after --gone .beads/beads.db", "--after --mode .beads/beads.db-fsqlite-ns-gate=664"]
for state in STATES:
    for command in COMMANDS: print("--db", state, "--", command)
