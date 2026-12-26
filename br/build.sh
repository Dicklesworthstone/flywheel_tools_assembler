#!/usr/bin/env bash
# build.sh [TARGET..]: assembles and links br for each target into br/out/TARGET/br. It takes about a second a target.
# targets: mac-arm64 linux-arm64 linux-x64 mac-x64 (all four without an argument)
# br/out/TARGET/br-full, the plain build of beads_rattle, is what a command that isn't native falls back to: build-full.sh.
set -euo pipefail
cd "$(dirname "$0")"
CLANG=${CLANG:-$(command -v /opt/homebrew/opt/llvm/bin/clang || command -v clang)}
LLD=${LLD:-$(command -v ld.lld || true)}
[ $# -gt 0 ] || set -- mac-arm64 linux-arm64 linux-x64 mac-x64
for target in "$@"; do
  case $target in
    mac-arm64) dir=arm-64 triple=arm64-apple-macos12 flags=(-march=armv8.4-a+crypto+sha2) ;;
    linux-arm64) dir=arm-64 triple=aarch64-unknown-linux-gnu flags=(-march=armv8-a+crypto+crc) ;;
    linux-x64) dir=x86-64 triple=x86_64-unknown-linux-gnu flags=(-march=x86-64-v3 -msha -mpclmul) ;;
    mac-x64) dir=x86-64 triple=x86_64-apple-macos12 flags=(-march=x86-64-v3 -msha -mpclmul) ;;
    *) echo "error: unknown target $target" >&2; exit 2 ;;
  esac
  out=out/$target
  mkdir -p "$out/obj"
  objects=()
  for source in "$dir"/*.S; do
    object=$out/obj/$(basename "$source" .S).o
    objects+=("$object")
    if [ ! "$object" -nt "$source" ] || [ -n "$(find include -newer "$object" -name '*.h')" ]; then
      "$CLANG" -target "$triple" "${flags[@]}" -Iinclude -g0 -c "$source" -o "$object"
    fi
  done
  case $target in
    mac-*) "$CLANG" -target "$triple" -isysroot "$(xcrun --show-sdk-path)" -Wl,-dead_strip -o "$out/br" "${objects[@]}" ;;
    *) # the names of the functions stay in br.sym, at the same addresses: for a trace or a profile
       "$LLD" -static -nostdlib --gc-sections -z noexecstack -z noseparate-code -o "$out/br.sym" "${objects[@]}"
       "$LLD" -static -nostdlib --gc-sections -z noexecstack -z noseparate-code -s -o "$out/br" "${objects[@]}" ;;
  esac
  echo "$target: $(wc -c < "$out/br" | tr -d ' ') bytes"
done
