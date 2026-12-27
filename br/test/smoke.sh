#!/usr/bin/env bash
# smoke.sh BR [RUNNER]: the start of the program, in a second. RUNNER is for instance /usr/bin/qemu-aarch64, on a machine that isn't BR's.
# It runs a copy in an empty folder, with an empty PATH: the program has to work with nothing beside it.
set -uo pipefail
RUN=${2:-}
place=$(mktemp -d) || exit 2
cp "$1" "$place/br" || exit 2
BR=$place/br
bad=0
check() { # WHAT WANTED-STATUS WANTED-OUTPUT, then the run's status and output
  if [ "$2" = "$4" ] && [ "$3" = "$5" ]; then echo "ok    $1"; else echo "FAIL  $1: wanted $2 '$3', got $4 '$5'"; bad=1; fi
}
out=$(PATH= $RUN "$BR" --version); check "--version" 0 "br 0.7.6" $? "$out"
out=$(PATH= $RUN "$BR" --now 5 -V); check "-V behind --now" 0 "br 0.7.6" $? "$out"
exit $bad
