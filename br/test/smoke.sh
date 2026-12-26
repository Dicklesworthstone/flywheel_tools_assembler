#!/usr/bin/env bash
# smoke.sh BR [RUNNER]: the start of the program, in a second: a native answer, the hand-over to br-full, and the refusal
# without it. RUNNER is for instance /usr/bin/qemu-aarch64, on a machine that isn't BR's.
set -uo pipefail
BR=$1 RUN=${2:-}
bad=0
check() { # WHAT WANTED-STATUS WANTED-OUTPUT, then the run's status and output
  if [ "$2" = "$4" ] && [ "$3" = "$5" ]; then echo "ok    $1"; else echo "FAIL  $1: wanted $2 '$3', got $4 '$5'"; bad=1; fi
}
out=$($RUN "$BR" --version); check "native --version" 0 "br 0.7.6" $? "$out"
out=$($RUN "$BR" --now 5 -V); check "native -V behind --now" 0 "br 0.7.6" $? "$out"
out=$(BR_ASM_NO_FALLBACK=1 $RUN "$BR" version --short 2>/dev/null); check "refuses without br-full" 97 "" $? "$out"
out=$(BR_FULL=/nonexistent $RUN "$BR" version --short 2>/dev/null); check "says so if br-full can't run" 7 "" $? "$out"
if [ -z "$RUN" ]; then
  out=$("$BR" version --short); check "br-full answers the rest" 0 "0.7.6" $? "$out"
  out=$("$BR" version extra 2>/dev/null); check "br-full's status comes through" 2 "" $? "$out"
fi
exit $bad
