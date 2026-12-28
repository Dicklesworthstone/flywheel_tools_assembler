#!/usr/bin/env bash
# gates.sh [--br PATH] TARGET [COMMANDS]: one gate for native, missing, WRONG, stderr and database-after-write.
# Env: PORT_DIR (beads_rattle), SKILL_SCRIPTS (porting-to-rattle/scripts), BR_REF (br 0.7.6), CLOCK (fixed_clock.so),
#      ORACLE_WS (oracle workspace), JOBS (16), RUNNER (e.g. qemu-aarch64), ONLY (case filter), WHERE_PY (optional).
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
BR_BIN=""
[ "${1:-}" = "--br" ] && { BR_BIN=$2; shift 2; }
TARGET=${1:?usage: gates.sh [--br PATH] TARGET [COMMANDS]}
COMMANDS=${2:-}
BR_BIN=${BR_BIN:-$HERE/../out/$TARGET/br}
[ -x "$BR_BIN" ] || { echo "gates.sh: binary not executable: $BR_BIN" >&2; exit 2; }
BR_BIN=$(cd "$(dirname "$BR_BIN")" && pwd)/$(basename "$BR_BIN")
PORT_DIR=${PORT_DIR:-${BEADS_RATTLE:-$HERE/../../../beads_rattle}}
SKILL_SCRIPTS=${SKILL_SCRIPTS:-}
BR_REF=${BR_REF:-$(command -v br || true)}
CLOCK=${CLOCK:-$PORT_DIR/legacy/fixed_clock.so}
JOBS=${JOBS:-16} RUNNER=${RUNNER:-} ONLY=${ONLY:-} WHERE_PY=${WHERE_PY:-$HERE/where.py}
for req in "$PORT_DIR/cases.tsv" "$SKILL_SCRIPTS/cases.py" "$BR_REF" "$CLOCK"; do
  [ -e "$req" ] || { echo "gates.sh: missing required path: $req" >&2; exit 2; }
done
TMP=$(mktemp -d "${TMPDIR:-/tmp}/fta-gates.XXXXXXXX") || exit 2
if [ -z "${ORACLE_WS:-}" ]; then
  if [ -d /var/tmp/beads-rattle ] && [ -w /var/tmp/beads-rattle ]; then ORACLE_WS=/var/tmp/beads-rattle
  else ORACLE_WS=$TMP/ws; fi
fi
export ORACLE_WS
mkdir -p "$ORACLE_WS" || exit 2
RUN_BIN=$BR_BIN
if [ -n "$RUNNER" ]; then
  RUN_BIN=$TMP/run-br
  printf '#!/bin/sh\nexec %s %q "$@"\n' "$RUNNER" "$BR_BIN" > "$RUN_BIN" && chmod +x "$RUN_BIN"
fi

# 1. native.py (stdout, status, files, touched; handles two-word commands such as "dep add")
NAT_ARGS=(--port "$PORT_DIR" --skill "$SKILL_SCRIPTS" --br "$BR_BIN" --jobs "$JOBS" --names "$TMP/names.tsv")
[ -n "$RUNNER" ] && NAT_ARGS+=(--runner "$RUNNER")
[ -n "$COMMANDS" ] && NAT_ARGS+=(--command "$COMMANDS")
[ -n "$ONLY" ] && NAT_ARGS+=(--only "$ONLY")
python3 -I "$HERE/native.py" "${NAT_ARGS[@]}" > "$TMP/native.out" 2> "$TMP/native.err"; NAT_RC=$?
[ "$NAT_RC" -eq 2 ] && { cat "$TMP/native.err" >&2; exit 2; }
awk -F'\t' '$1=="native"{print $2}' "$TMP/names.tsv" > "$TMP/native.names"
awk -F'\t' '$1=="missing"{print $2}' "$TMP/names.tsv" > "$TMP/missing.names"

# 2 & 3. errors_gate.py (errors + warnings stderr/status) and db_after_check.py (in parallel)
ERR_RC=0 WARN_RC=0 DB_RC=0
if [ -s "$TMP/native.names" ]; then
  EJ=$(( JOBS > 4 ? JOBS / 4 : 1 ))
  WJ=$(( JOBS > 2 ? JOBS / 2 : 1 ))
  (cd "$PORT_DIR" && python3 -I legacy/errors_gate.py check "$RUN_BIN" "$EJ" "@$TMP/native.names") > "$TMP/err.out" 2> "$TMP/err.err" & P_ERR=$!
  (cd "$PORT_DIR" && python3 -I legacy/errors_gate.py check --warnings "$RUN_BIN" "$WJ" "@$TMP/native.names") > "$TMP/warn.out" 2> "$TMP/warn.err" & P_WARN=$!
  (cd "$PORT_DIR" && python3 -I legacy/db_after_check.py "$BR_REF" "$CLOCK" "$RUN_BIN" "$WJ" "@$TMP/native.names") > "$TMP/db.out" 2> "$TMP/db.err" & P_DB=$!
  wait "$P_ERR"; ERR_RC=$?; wait "$P_WARN"; WARN_RC=$?; wait "$P_DB"; DB_RC=$?
else
  printf '{"cases":0,"same":0,"differ":0,"varying":0,"varying_fit":0,"answered_not_captured":0}\n' | tee "$TMP/err.out" > "$TMP/warn.out"
  printf '{"cases":0,"equal":0,"differ":0,"by_place":[]}\n' > "$TMP/db.out"
fi

# 4. where.py (refusal-origin ranking for missing cases, if present)
WHERE_STATE="none"
if [ -s "$TMP/missing.names" ]; then
  if [ -f "$WHERE_PY" ]; then
    python3 -I "$WHERE_PY" "$BR_BIN" "$TMP/missing.names" > "$TMP/where.out" 2>&1 && WHERE_STATE="ran" || WHERE_STATE="error"
    head -n 20 "$TMP/where.out"
  else WHERE_STATE="absent"; fi
fi

python3 -I -c '
import json, pathlib, sys
tmp, target, where_state = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
nat_rc, err_rc, warn_rc, db_rc = map(int, sys.argv[4:8])
def last_json(name):
    lines = [l for l in (tmp / name).read_text(errors="replace").splitlines() if l.strip()]
    for l in reversed(lines):
        if l.startswith("{"): return json.loads(l), lines
    err = (tmp / name.replace(".out", ".err")).read_text(errors="replace")[-300:]
    sys.exit(f"gates.sh: no JSON in {name}: {err or lines[-3:]}")
nat, nat_l = last_json("native.out")
err, err_l = last_json("err.out")
wrn, wrn_l = last_json("warn.out")
db,  db_l  = last_json("db.out")
for tag, ls, pfx in (("NATIVE", nat_l, ("WRONG ", "TOUCHED ")), ("STDERR-ERR", err_l, ("FAIL ", "differs ")),
                     ("STDERR-WARN", wrn_l, ("FAIL ", "differs ")), ("DB-AFTER", db_l, ("differs:",))):
    bad = [l for l in ls if l.startswith(pfx)]
    for l in bad[:10]: print(f"[{tag}] {l}")
    if len(bad) > 10: print(f"[{tag}] ... and {len(bad) - 10} more")
e_diff = int(err["differ"]) + int(err["varying"]) - int(err["varying_fit"]) + int(err.get("answered_not_captured", 0))
w_diff = int(wrn["differ"]) + int(wrn["varying"]) - int(wrn["varying_fit"])
stderr_diff, wrong, touched, db_diff = e_diff + w_diff, int(nat["wrong"]), int(nat["touched"] or 0), int(db["differ"])
ok = (wrong == 0 and touched == 0 and stderr_diff == 0 and db_diff == 0 and nat_rc == 0 and err_rc == 0 and warn_rc == 0 and db_rc == 0)
print(json.dumps({"target": target, "verdict": "PASS" if ok else "FAIL", "native": nat["native"], "missing": nat["missing"],
                  "wrong": wrong, "touched": nat["touched"], "stderr_diff": stderr_diff, "err_diff": e_diff,
                  "warn_diff": w_diff, "db_cases": db["cases"], "db_diff": db_diff, "asked": nat["asked"], "where": where_state}))
sys.exit(0 if ok else 1)
' "$TMP" "$TARGET" "$WHERE_STATE" "$NAT_RC" "$ERR_RC" "$WARN_RC" "$DB_RC"
RC=$?
[ "$RC" -eq 0 ] && echo "gates.sh: PASS (logs in $TMP)" || echo "gates.sh: FAIL (logs in $TMP)" >&2
exit "$RC"
