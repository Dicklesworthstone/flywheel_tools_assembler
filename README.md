# flywheel_tools_assembler

Agent flywheel tools in machine code, written by hand for x86-64 and arm64. The first is
[`br`](https://github.com/Dicklesworthstone/beads_rust) 0.7.6.

The aim is a drop-in replacement: one file, `br/out/TARGET/br`, that takes every command and option of `br`, reads and writes the same
SQLite database and `issues.jsonl`, and prints the same bytes, on macOS and Linux, and then on Windows. It starts no other build of `br`
and needs none beside it.

**It isn't there yet.** What isn't ported ends with status 97 and `br: this port doesn't do that yet`. How much that is, is counted and
not estimated: `br/test/native.py` runs the port on 26,130 captured cases of `br`, and prints how many it answers the same (`native`),
how many it doesn't answer (`missing`) and how many it answers otherwise (`WRONG`, which has to be 0). Each gap has a bead: `br ready`.

A number about speed or size says something only together with that count.

## What is proved, what is tested

- Proved: only what a Rattle verdict covers, on x86-64 Linux: kernels written as `asm fn` with the contract that
  [beads_rattle](https://github.com/Dicklesworthstone/beads_rattle)'s own code has.
- Tested: everything else, arm64 included. The program against `br`'s captured cases, each kernel against beads_rattle's function on
  random input.

## Build

```bash
bash br/build.sh                # mac-arm64 linux-arm64 linux-x64 mac-x64, with clang and lld
bash br/test/smoke.sh br/out/mac-arm64/br
```

How to work on it: [AGENTS.md](AGENTS.md).
