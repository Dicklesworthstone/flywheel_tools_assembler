# flywheel_tools_assembler

Agent flywheel tools in machine code, written by hand for x86-64 and arm64, on Linux and macOS. The first is
[`br`](https://github.com/Dicklesworthstone/beads_rust) 0.7.6.

`br/out/TARGET/br` is a few kilobytes that start in a fraction of a millisecond. What it can answer to the byte it answers itself. For
everything else it runs `br-full`, which lies beside it: [beads_rattle](https://github.com/Dicklesworthstone/beads_rattle), whose core is
proved equal to a spec that was tested on what `br` printed, compiled as plain Rust. So every command works, on each machine, from the
first day, and the machine code grows from the most used commands down.

## What is proved, what is tested

- Proved: only what a Rattle verdict covers, on x86-64 Linux: kernels written as `asm fn` with the contract that beads_rattle's own code has.
- Tested: everything else, arm64 included. `br` against its 26,130 captured cases, each kernel against beads_rattle's function on random
  input. `br-full` is beads_rattle's source without its proofs, compiled by rustc, so it is tested too, and not proved.

## Build

```bash
bash br/build.sh                # mac-arm64 linux-arm64 linux-x64 mac-x64, with clang and lld
bash br/test/smoke.sh br/out/mac-arm64/br
```

How to work on it: [AGENTS.md](AGENTS.md).
