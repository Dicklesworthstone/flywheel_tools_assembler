#!/usr/bin/env bash
# build.sh SOURCES TARGET OUT: libref.a from beads_rattle's core as plain Rust (porting-to-rattle's as_rust.py made SOURCES).
# TARGET is a rustc target, such as x86_64-unknown-linux-gnu or aarch64-apple-darwin. Private functions and modules become public in a copy.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
SOURCES=$1 TARGET=$2 OUT=$3
mkdir -p "$OUT/src"
for f in "$SOURCES"/*.rs; do sed -E 's/^(pub\(crate\) )?fn /pub fn /; s/^(pub\(crate\) )?mod /pub mod /' "$f" > "$OUT/src/$(basename "$f")"; done
FLAGS=(--edition 2024 --target "$TARGET" -C opt-level=2 -C panic=abort -A warnings --out-dir "$OUT" -L "$OUT")
rustc "${FLAGS[@]}" --crate-type rlib --crate-name beads_rattle "$OUT/src/lib.rs"
rustc "${FLAGS[@]}" --crate-type staticlib --crate-name ref --extern "beads_rattle=$OUT/libbeads_rattle.rlib" "$HERE/ref.rs"
ls -l "$OUT/libref.a"
