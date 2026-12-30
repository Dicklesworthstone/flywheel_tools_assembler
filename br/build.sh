#!/usr/bin/env bash
# build.sh [TARGET..]: assembles and links br for each target into br/out/TARGET/br (or br.exe). It takes about a second a target.
# targets: mac-arm64 linux-arm64 linux-x64 mac-x64 win-x64 (the four Unix targets without an argument)
# That one file is the whole program: it starts no other build of br, and needs none beside it.
# A module is written once, in arm-64/. For x86-64 tools/a2x.py translates it, but for those in BYHAND, which x86-64/ has by hand.
set -euo pipefail
cd "$(dirname "$0")"
CLANG=${CLANG:-$(command -v /opt/homebrew/opt/llvm/bin/clang || command -v clang)}
MC=${MC:-$(command -v /opt/homebrew/opt/llvm/bin/llvm-mc || command -v llvm-mc || true)}
LLD=${LLD:-$(command -v ld.lld || true)}
LLD_LINK=${LLD_LINK:-$(command -v /opt/homebrew/bin/lld-link || command -v /opt/homebrew/opt/llvm/bin/lld-link || command -v lld-link || true)}
DLLTOOL=${DLLTOOL:-$(command -v /opt/homebrew/opt/llvm/bin/llvm-dlltool || command -v llvm-dlltool || true)}
BYHAND=" rt kern text shablock "
[ $# -gt 0 ] || set -- mac-arm64 linux-arm64 linux-x64 mac-x64

need() {
  [ -n "$1" ] || { echo "error: $target needs $2 of LLVM: put it in PATH, or name it in $3" >&2; exit 2; }
}
# old OBJECT SOURCE..: is it missing, or older than a source or a header?
old() {
  local object=$1 source; shift
  for source in "$@"; do [ "$object" -nt "$source" ] || return 0; done
  [ -n "$(find include -newer "$object" -name '*.h')" ]
}

# assemble SOURCE OBJECT: one module for $target
assemble() {
  local source=$1 object=$2 name part src
  name=$(basename "$source" .S)
  if [ $dir = arm-64 ] || [[ $BYHAND == *" $name "* ]]; then
    src="$dir/$name.S"
    if [ "$target" = win-x64 ] && [ "$name" = rt ]; then src="x86-64/rt_win.S"; fi
    ! old "$object" "$src" || "$CLANG" -target "$triple" "${flags[@]}" -Iinclude -g0 -c "$src" -o "$object"
  elif old "$object" "$source" tools/a2x.py; then
    part=$out/obj/$name
    "$CLANG" -target aarch64-unknown-linux-gnu -march=armv8-a+crypto+crc -Iinclude "${numbers[@]}" -E "$source" |
      "$MC" -triple aarch64-unknown-linux-gnu -mattr=+aes,+sha2,+crc -filetype=asm -o "$part.arm" &&
      python3 -I tools/a2x.py "$part.arm" /dev/stdout $mac |
      "$CLANG" -target "$triple" "${flags[@]}" -g0 -x assembler -c - -o "$part.new" && mv "$part.new" "$object"
  fi
}

for target in "$@"; do
  mac= numbers=(-DBR_FOR_X64)
  case $target in
    mac-arm64) dir=arm-64 triple=arm64-apple-macos12 flags=(-march=armv8.4-a+crypto+sha2) ;;
    linux-arm64) dir=arm-64 triple=aarch64-unknown-linux-gnu flags=(-march=armv8-a+crypto+crc) ;;
    linux-x64) dir=x86-64 triple=x86_64-unknown-linux-gnu flags=(-march=x86-64-v3 -msha -mpclmul) ;;
    mac-x64) dir=x86-64 triple=x86_64-apple-macos12 flags=(-march=x86-64-v3 -msha -mpclmul) mac=--mac numbers+=(-DOS_MAC) ;;
    win-x64) dir=x86-64 triple=x86_64-pc-windows-msvc flags=(-march=x86-64-v3 -msha -mpclmul) mac=--win numbers+=(-DOS_WIN) ;;
    *) echo "error: unknown target $target" >&2; exit 2 ;;
  esac
  case $target in
    linux-*) need "$LLD" ld.lld LLD ;;
    win-*) need "$LLD_LINK" lld-link LLD_LINK; need "$DLLTOOL" llvm-dlltool DLLTOOL ;;
  esac
  [ $dir = arm-64 ] || need "$MC" llvm-mc MC
  out=out/$target
  mkdir -p "$out/obj"
  objects=() jobs=()
  for source in arm-64/*.S; do      # side by side: a module takes a moment, and waits for the disk most of it
    objects+=("$out/obj/$(basename "$source" .S).o")
    assemble "$source" "${objects[${#objects[@]}-1]}" &
    jobs+=($!)
  done
  bad=
  for job in "${jobs[@]}"; do wait "$job" || bad=1; done
  [ -z "$bad" ] || { echo "error: $target isn't linked" >&2; exit 1; }
  # A register that is needed behind a call that may change it: that works on one machine, and not on another.
  [ $dir = arm-64 ] || python3 -I tools/calls.py "$out"/obj/*.arm > "$out/obj/calls.txt" || { cat "$out/obj/calls.txt" >&2; exit 1; }
  case $target in
    mac-*) "$CLANG" -target "$triple" -isysroot "$(xcrun --show-sdk-path)" -Wl,-dead_strip -o "$out/br" "${objects[@]}"
           echo "$target: $(wc -c < "$out/br" | tr -d ' ') bytes" ;;
    win-*) if [ ! -f "$out/kernel32.lib" ] || [ x86-64/kernel32.def -nt "$out/kernel32.lib" ]; then
             "$DLLTOOL" -m i386:x86-64 -d x86-64/kernel32.def -l "$out/kernel32.lib"
           fi
           if [ ! -f "$out/bcrypt.lib" ] || [ x86-64/bcrypt.def -nt "$out/bcrypt.lib" ]; then
             "$DLLTOOL" -m i386:x86-64 -d x86-64/bcrypt.def -l "$out/bcrypt.lib"
           fi
           "$LLD_LINK" /subsystem:console /nodefaultlib /entry:mainCRTStartup /stack:0x400000,0x100000 /opt:ref /out:"$out/br.exe" "${objects[@]}" "$out/kernel32.lib" "$out/bcrypt.lib"
           echo "$target: $(wc -c < "$out/br.exe" | tr -d ' ') bytes" ;;
    *) # the names of the functions stay in br.sym, at the same addresses: for a trace or a profile
       "$LLD" -static -nostdlib --gc-sections -z noexecstack -z noseparate-code -o "$out/br.sym" "${objects[@]}"
       "$LLD" -static -nostdlib --gc-sections -z noexecstack -z noseparate-code -s -o "$out/br" "${objects[@]}"
       echo "$target: $(wc -c < "$out/br" | tr -d ' ') bytes" ;;
  esac
done
