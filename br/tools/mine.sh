#!/usr/bin/env bash
# mine.sh NAME FILE.. [-- TARGET..]: builds the last commit with only these files of the working tree laid over it, so that what others are
# still writing doesn't break the build. The files are named from br/, such as arm-64/file.S include/hold.h. Without a target: all four.
# next/NAME.S is a module that isn't finished: build.sh doesn't read next/, and here it stands in for arm-64/NAME.S.
# The copy is out/mine/NAME, and the programs are out/mine/NAME/br/out/TARGET/br.
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# -ge 1 ] || { sed -n 2,5p "$0" >&2; exit 2; }
name=$1; shift
files=() targets=()
while [ $# -gt 0 ] && [ "$1" != -- ]; do files+=("$1"); shift; done
[ $# -eq 0 ] || { shift; targets=("$@"); }
place=$PWD/out/mine/$name
mkdir -p "$place/last" "$place/br"
git -C .. archive -o "$place/last.tar" HEAD br      # no pipe: tar stops before the padding, and git would fail of that
tar -xf "$place/last.tar" -C "$place/last"
for file in ${files[@]+"${files[@]}"}; do
  [ -f "$file" ] || { echo "error: no file br/$file" >&2; exit 2; }
  to=$file
  case $file in next/*.S) to=arm-64/${file#next/} ;; esac
  mkdir -p "$(dirname "$place/last/br/$to")"
  cp "$file" "$place/last/br/$to"
done
rsync -rc "$place/last/br/" "$place/br/"      # by content, so that only what changed is assembled again
bash "$place/br/build.sh" ${targets[@]+"${targets[@]}"}
