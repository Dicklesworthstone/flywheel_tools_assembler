#!/usr/bin/env bash
# on_lab.sh try|prove [bazel arguments]: runs beside a checkout of Rattle. LAB is the folder with bin/bazel and proving-checkout.
# try shows open goals and proves nothing. prove is the gate: only its exit status 0 is a proof.
set -uo pipefail
: "${LAB:?set LAB}"
cd "$(dirname "$0")" || exit 2
export BAZELISK_HOME=$LAB/bazelisk
what=$1
shift
FLAGS=(--ui_event_filters=-info --noshow_progress --jobs=16 --local_resources=cpu=16 --local_resources=memory=60000 "--disk_cache=$LAB/bazel-disk-cache")
case $what in
  try) nice "$LAB/bin/bazel" --output_user_root="$LAB/bazel" run "${FLAGS[@]}" //kernels:kernels.dev -- "$@" ;;
  prove) nice "$LAB/bin/bazel" --output_user_root="$LAB/bazel" build "${FLAGS[@]}" //kernels "$@" ;;
  *) exit 2 ;;
esac
