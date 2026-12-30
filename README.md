# Flywheel Tools in Assembler

<div align="center">

[![License: MIT](https://img.shields.io/badge/License-MIT%2BOpenAI%2FAnthropic%20Rider-blue.svg)](./LICENSE)
[![Assembly](https://img.shields.io/badge/assembly-arm64%20%7C%20x86--64-orange.svg)](br/)
[![Native cases](https://img.shields.io/badge/native%20cases-25%2C985%20of%2026%2C128-yellowgreen.svg)](#commands)
[![Missing](https://img.shields.io/badge/missing-124-orange.svg)](#limitations)

</div>

Ports of the [Agent Flywheel](http://agent-flywheel.com/tldr) tools to hand-written machine code, for arm64 and x86-64. The first is
[`br`](https://github.com/Dicklesworthstone/beads_rust) 0.7.6, the local-first issue tracker that AI coding agents call hundreds of
thousands of times a month.

[Quick Start](#quick-start) | [Commands](#commands) | [How It Is Checked](#how-it-is-checked) | [Limitations](#limitations) | [FAQ](#faq)

> **This is a work in progress, and not a replacement for `br` yet.** On x86-64 it answers 25,985 of 26,128 captured cases of `br` as `br`
> does (99.5 %). **That number flatters it**, because the port was written against these cases. Of 4,592 cases that were captured later, and
> that nobody had looked at, it answers 3,083 (67.1 %), refuses 1,277 with status 97, and answers 228 wrongly. Some
> answers are [known to be wrong](#known-wrong-answers), a few of them where data is at stake. There is no Windows build, and the Intel Mac
> build has never been run.

---

## Why This Project Exists

Coding agents run `br` all day: `show`, `list`, `ready`, `comments add`, one short process after another. Each call starts a program, opens
a SQLite database, answers a small question and ends. In work like that, starting up and getting to the data can cost more than the answer.

Two earlier projects made it practical to go below the compiler:

1. **[beads_rust](https://github.com/Dicklesworthstone/beads_rust)** is `br` itself, the behavior to match.
2. **[beads_rattle](https://github.com/Dicklesworthstone/beads_rattle)** is a port of `br` to
   [Rattle](https://github.com/anthropics/rattle), a language close to Rust whose compiler checks proofs. It has a written spec of what
   `br` does and 26,130 captured cases to test a port against (two of them test nothing, so the counts here are of 26,128).

With a spec and that many cases, the question became how far the same behavior can go in hand-written assembly: SIMD scans, the
processors' SHA-256 instructions, a SQLite file read in place, no runtime and no allocator. This repository tries it on `br`. If it
works out, the other flywheel tools follow.

---

## TL;DR

### The Problem

Hand-written assembly is fast and easy to get wrong. A port of a real tool also has years of edge cases to match, and a port that covers the
easy part can look finished long before it is.

### The Solution

**One binary per platform, which answers exactly as `br` does or says that it can't yet.**

```bash
br/out/mac-arm64/br ready --json     # ported: the same bytes as br 0.7.6
FSQLITE_X=1 br/out/mac-arm64/br list  # not ported: says so, status 97
```

Coverage is counted and never estimated. Each of the 26,128 cases is `native` (the same status and standard output as `br`), `missing`
(status 97) or `WRONG` (anything else). A `WRONG` that is the port's fault stops a landing.

### Where It Stands

| | x86-64 Linux | arm64 Linux, under qemu |
|---|---|---|
| Cases answered as `br` does | **25,985** of 26,128 | **25,930** of 26,128 |
| Ends with status 97 | 124 | 124 |
| Can't be compared as recorded | 19 | 74 |
| **Cases captured later, answered as `br` does** | **3,083** of 4,592 | Not counted |
| .. of these, end with status 97 | 1,277 | |
| .. of these, answered otherwise | **228** | |

Counted at commit [`16971e2`](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/16971e2). The
4,592 were captured from the same `br` 0.7.6 after the port's copy of the cases was taken, and played on 2026-12-30 for the first time. They
are the better measure of what a new tracker or an unusual command line will meet.

Cases that can't be compared hold something of the place where they were recorded:

- 4 tables of `history list` have the path of the recording's own folder in them.
- For 15 cases the harness asked `br` with `--no-db`, and the case doesn't say so. With that option the port gives the same answer.
- On arm64, 40 answers name the processor, x86_64, and some have a duration that qemu makes longer.

A second gate compares standard error. Of 7,743 captured error texts 7,720 were the same, and of 18,201 warnings all. On the Mac
only samples of all this were run: see [How It Is Checked](#how-it-is-checked).

---

## Quick Example

The tracker here was made by the real `br`. The port reads the same `.beads/` folder:

```bash
# Build it
git clone https://github.com/Dicklesworthstone/flywheel_tools_assembler
cd flywheel_tools_assembler
bash br/build.sh mac-arm64          # or linux-x64, linux-arm64
ASM=$PWD/br/out/mac-arm64/br

# In any repository that br tracks
cd ~/my-project
$ASM ready
$ASM show my-project-lqo --json
$ASM list --json --status open --limit 20
$ASM search auth --format toon
$ASM create "Set up the schema" -p 1 -t task
$ASM comments add my-project-lqo "Done on the test server"

# The same bytes as br
diff <($ASM ready --json) <(br ready --json) && echo same
```

---

## Design Philosophy

### 1. One Binary, a True Drop-In

The goal is one file, `br/out/TARGET/br`, that does everything `br` 0.7.6 does: every command, option and format, reads **and writes** of
the SQLite database and `issues.jsonl`, on macOS, Linux and then Windows. It never starts another build of `br`. Early commits handed what
they couldn't do to a second, larger program. That design is gone, because it hid how much was missing.

### 2. A Gap Is Better Than a Wrong Answer

A setting of the database engine, a damaged page, a file in a state that nobody has measured: whenever a handler isn't sure, it returns
`NOT_MINE`. The program then prints one line to standard error and ends with 97, with nothing on standard output.

### 3. The Original Is Run, Not Remembered

What `br` does comes from its captured output and from the spec that was tested against it. Nobody edits a captured answer to make a test
pass.

### 4. No Number Without Its Count

A partial program is smaller and faster than a whole one for uninteresting reasons. Speed and size are given here only next to the number
of cases that are native.

### 5. Vectors Where It Is Long, Plain Code for the Rest

NEON on arm64 and AVX2 on x86-64 do the scans, comparisons and UTF-8 checks. Substring search is vectorized too, and SHA-256 uses the
processor's own instructions, with plain code for an x86-64 processor that has none. The logic around them is ordinary assembly, with a
comment above each global function that says what it takes and returns.

---

## Comparison vs br and beads_rattle

| | `br` (beads_rust) | beads_rattle | This port |
|---|---|---|---|
| Written in | Rust | Rattle, with proofs in AnTT | Assembly |
| Works today as your `br` | **Yes** | Partly (Linux, with named differences) | **Not yet** |
| Coverage of the 26,128 cases | The reference | Almost all | 25,985 on x86-64 |
| Writes | Yes | Yes | Yes, and it refuses where it isn't sure |
| Correctness rests on | Tests | Proofs of a spec, and tests of that spec against `br` | Tests against both, and a proof for one kernel so far |
| Platforms | Linux, macOS, Windows | x86-64 Linux | Linux, and macOS on Apple silicon |

**When to use this port:** to read it, to measure it, or to work on it.

**When not to:** for issues that you can't afford to lose. Use [`br`](https://github.com/Dicklesworthstone/beads_rust). Nobody but the
agents that wrote this port has checked it, and checks on copies of real trackers still found wrong answers in the days before this count.

### Speed

Processor time of the whole process at `16971e2`, on a synthetic tracker of 2,000 issues with its database, on x86-64 Linux (AMD
Threadripper PRO 5975WX). The port and `br` 0.7.6 took turns, 15 runs each for the reads and 11 for the writes. The numbers are medians.
For the reads `br/test/bench.py` first requires that both programs give the same output.

| Command | This port | `br` 0.7.6 | Ratio | Peak memory |
|---|---|---|---|---|
| `show ID --json` | 2.0 ms | 56.4 ms | 27.8x | 16.1 MB vs 68.1 MB |
| `ready --json` | 7.0 ms | 49.3 ms | 7.1x | 19.3 MB vs 82.4 MB |
| `search TEXT --json` | 6.9 ms | 42.6 ms | 6.2x | 19.3 MB vs 61.9 MB |
| `comments add` | 20.3 ms | 104.4 ms | 5.2x | Not measured |
| `list --json` | 7.5 ms | 35.9 ms | 4.8x | 19.3 MB vs 64.4 MB |
| `graph --all --json` | 7.3 ms | 34.3 ms | 4.7x | 19.3 MB vs 61.9 MB |
| `stats --json` | 8.8 ms | 34.2 ms | 3.9x | 19.3 MB vs 63.2 MB |
| `dep cycles --json` | 6.5 ms | 24.0 ms | 3.7x | 19.3 MB vs 58.8 MB |
| `update --priority` | 32.2 ms | 116.7 ms | 3.6x | Not measured |
| `create` | 26.3 ms | 91.9 ms | 3.5x | Not measured |

Read it with these limits in mind:

- One tracker, one machine, one run of the benchmark. The machine was busy with other work (load 65 on 64 threads), so the table has
  processor time and not wall time.
- A write waits for the disk. In wall time the three writes took 210 to 221 ms here and 355 to 360 ms with `br`, so 1.6 to 1.7 times faster.
- The port writes the whole database anew with each change, where `br` appends to a log. On a much larger tracker the writes may lose
  their lead. Nobody has measured that.

---

## Installation

There is no installer, package or prebuilt binary, and there won't be one until the port can stand in for `br`. Don't put it on your
`PATH` as `br` yet: agents and scripts would meet status 97 on some trackers.

### From Source

| You need | For |
|---|---|
| `clang` (on Apple silicon, Homebrew's LLVM is picked up if it is there) | Every target |
| `ld.lld` | The two Linux targets |
| `llvm-mc` and `python3` | The two x86-64 targets, which are translated from the arm64 source |
| Xcode Command Line Tools | The two macOS targets, which only build on a Mac |

```bash
# macOS: all four targets
brew install llvm lld
bash br/build.sh

# Linux, here Debian or Ubuntu: the two Linux targets
sudo apt install clang lld llvm python3
bash br/build.sh linux-arm64 linux-x64
```

`CLANG`, `LLD` and `MC` in the environment name other tools to use. Homebrew's `llvm-mc` is found by itself only in `/opt/homebrew`. On an
Intel Mac, set `MC=$(brew --prefix llvm)/bin/llvm-mc`.

### Processors

| Target | Minimum |
|---|---|
| `mac-arm64` | Apple silicon, macOS 12 |
| `linux-arm64` | armv8-a with the crypto and CRC extensions |
| `linux-x64`, `mac-x64` | x86-64-v3 (AVX2, BMI) |

### Verify the Build

```bash
bash br/test/smoke.sh br/out/mac-arm64/br
# ok    --version
# ok    -V behind --now
```

The smoke test copies the program to an empty folder and runs it with an empty `PATH`, so it also shows that nothing else is needed beside
it.

---

## Quick Start

1. **Build** the target for your machine: `bash br/build.sh mac-arm64`, or `linux-x64`, `linux-arm64`.
2. **Point it at a tracker** that `br` made: with `ASM=$PWD/br/out/mac-arm64/br`, run `$ASM ready --json` anywhere below a folder with
   `.beads/`.
3. **Compare** it with `br`: `diff <($ASM ready --json) <(br ready --json)`.
4. **Time both**, where the answers are equal:

```bash
python3 br/test/bench.py $ASM br ~/my-project --cpu "ready --json" "list --json"
```

---

## Commands

Cases of each command that the program answers as `br` 0.7.6 does, at `16971e2` on x86-64. The rest end with 97, but for the 19 that can't
be compared.

| Command | Answers | Wrong use | Ends with 97 | Not comparable | Cases |
|---|---|---|---|---|---|
| `comments` | 3,240 | 51 | 81 | 0 | 3,372 |
| `sync` | 2,810 | 107 | 13 | 0 | 2,930 |
| `list` | 2,746 | 99 | 6 | 0 | 2,851 |
| `update` | 2,480 | 82 | 3 | 0 | 2,565 |
| `dep` | 1,464 | 118 | 0 | 0 | 1,582 |
| `create` | 1,165 | 62 | 2 | 0 | 1,229 |
| `ready` | 1,098 | 47 | 1 | 14 | 1,160 |
| `show` | 1,046 | 19 | 1 | 0 | 1,066 |
| `doctor` | 803 | 135 | 0 | 0 | 938 |
| `close` | 856 | 21 | 3 | 0 | 880 |
| `query` | 593 | 30 | 0 | 0 | 623 |
| `reopen` | 475 | 22 | 0 | 0 | 497 |
| `search` | 392 | 37 | 0 | 0 | 429 |
| `label` | 388 | 26 | 5 | 0 | 419 |
| `blocked` | 354 | 19 | 0 | 1 | 374 |
| `config` | 320 | 37 | 0 | 0 | 357 |
| `audit` | 263 | 68 | 2 | 0 | 333 |
| `capacity` | 246 | 40 | 0 | 0 | 286 |
| `gate` | 191 | 25 | 0 | 0 | 216 |
| `count` | 205 | 10 | 0 | 0 | 215 |
| `delete` | 205 | 9 | 0 | 0 | 214 |
| `capabilities` | 201 | 7 | 0 | 0 | 208 |
| `stats` | 194 | 12 | 0 | 0 | 206 |
| `defer` | 181 | 8 | 5 | 0 | 194 |
| `history` | 167 | 21 | 0 | 4 | 192 |
| `help` | 152 | 35 | 0 | 0 | 187 |
| `vcs-status` | 171 | 13 | 0 | 0 | 184 |
| `agents` | 171 | 8 | 0 | 0 | 179 |
| `epic` | 151 | 16 | 0 | 0 | 167 |
| `init` | 140 | 11 | 2 | 0 | 153 |
| `coordination` | 128 | 17 | 0 | 0 | 145 |
| `changelog` | 130 | 10 | 0 | 0 | 140 |
| `q` | 124 | 6 | 0 | 0 | 130 |
| `scheduler` | 106 | 15 | 0 | 0 | 121 |
| `lint` | 108 | 4 | 0 | 0 | 112 |
| `graph` | 104 | 6 | 0 | 0 | 110 |
| `stale` | 92 | 11 | 0 | 0 | 103 |
| `status` | 92 | 11 | 0 | 0 | 103 |
| `where` | 94 | 5 | 0 | 0 | 99 |
| `version` | 86 | 7 | 0 | 0 | 93 |
| `undefer` | 82 | 7 | 0 | 0 | 89 |
| `info` | 81 | 7 | 0 | 0 | 88 |
| `orphans` | 81 | 4 | 0 | 0 | 85 |
| `schema` | 74 | 8 | 0 | 0 | 82 |
| Everything else | 346 | 76 | 0 | 0 | 422 |
| **Total** | 24,596 | 1,389 | 124 | 19 | 26,128 |

JSON, TOON, CSV and text work where `br` has them, into a pipe and at a terminal, with its panels, tables, colors and Markdown. arm64 and
x86-64 come from one source (see [Files](#files)).

### Global Flags

| Flag | Meaning |
|---|---|
| `--json` | JSON output |
| `--no-db` | Answer from `issues.jsonl` alone |
| `--quiet`, `-q`, `--no-color`, `--no-daemon` | As in `br` |
| `--no-auto-import`, `--no-auto-flush`, `--allow-stale`, `--actor`, `--lock-timeout` | As in `br` |
| `--verbose`, `-v` | The answer is the same, but `br` prints its log to standard error, and the port doesn't |
| `--db PATH` | Another database, as in `br` |
| `--now N` | The clock, in seconds since 1970. This one isn't in `br`: tests need it to get the same answer every time |

### Exit Codes

| Status | Meaning |
|---|---|
| 97 | This port doesn't do that yet. The line on standard error is `br: this port doesn't do that yet` |
| Any other | What `br` 0.7.6 returns for the same call |

---

## Configuration

The port works on the tracker that `br` made and has no settings of its own. It finds `.beads/` upwards from the working directory, also from
a linked git worktree.

| Source | Today |
|---|---|
| `config.yaml`, `metadata.json`, and the user's `~/.config/beads/config.yaml` | Read, in `br`'s order. A mistake in the YAML gives `br`'s error |
| `BEADS_DIR`, `BEADS_DB`, `BD_DB`, `BEADS_JSONL`, `BD_ACTOR`, `BR_AGENT_NAME` and the others of `br` | Read |
| A `redirect` in `.beads/` | Followed |
| `policy.yaml` | Read: states, transitions, limits, reasons, bypasses |
| `routes.jsonl` | Read. Some forms of the commands that work on an issue of another project end with 97 |
| `BR_OUTPUT_FORMAT`, `TOON_DEFAULT_FORMAT`, `TOON_STATS` | Read |
| Any `FSQLITE_*` variable | Status 97. They are for `br`'s database engine |
| `RUST_LOG` | Not read. `br` prints its log to standard error with `info` or `debug`, and the port doesn't |

---

## Architecture

```
┌──────────────────────────────────────────────────────────────┐
│  main.S, line.S          the command line, and its handler   │
└──────────────────────────────────────────────────────────────┘
                               │
                               ▼
┌──────────────────────────────────────────────────────────────┐
│  setup.S                 .beads/, config, odd leftovers      │
└──────────────────────────────────────────────────────────────┘
                               │
              ┌────────────────┴────────────────┐
              ▼                                 ▼
┌───────────────────────────┐     ┌────────────────────────────┐
│  db.S, rows.S             │     │  jsonl.S                   │
│  beads.db and its WAL,    │     │  issues.jsonl, one pass,   │
│  mapped and read in place │     │  texts point into the file │
└───────────────────────────┘     └────────────────────────────┘
              └────────────────┬────────────────┘
                               ▼
┌──────────────────────────────────────────────────────────────┐
│  store.S                 one view of the issues              │
│  cmd_*.S                 ready, blocked, show, list, ...     │
│  record.S, plain.S        JSON and text output               │
│  toon.S                   a JSON answer as TOON              │
└──────────────────────────────────────────────────────────────┘
        kernels: kern.S  text.S  find.S  sha256.S  shablock.S  order.S
        system:  rt.S, the only file that makes system calls
        writes:  write.S  tables.S  btree.S  commit.S  export.S  import.S  file.S  newdb.S
```

### Files

| Path | What it is |
|---|---|
| `br/arm-64/` | The modules. Each is written once, for arm64 |
| `br/tools/a2x.py` | Translates a module to x86-64 when it is built. A line that it doesn't know stops the build |
| `br/tools/calls.py` | Finds registers that a call destroys while they are still needed, and stops the build |
| `br/x86-64/` | What is written by hand for x86-64: `rt`, `kern`, `text` and `shablock`. The other three files there are older, and aren't built |
| `br/include/layout.h`, `br/include/api.h` | Struct offsets, and every function that one module offers another |
| `br/include/handlers.h` | The list of commands and their handlers |
| `br/include/line.h` | The commands of `br` and their options, for `line.S` |
| `br/build.sh` | Assembles and links all targets |
| `br/test/` | Smoke test, case counter, kernel tests, benchmark |
| `br/proofs/` | The kernels that Rattle proves |

### Safety Model

| Guard | How |
|---|---|
| A write is whole or not at all | `commit.S` writes the complete new database beside the old one, syncs it, and puts it in place by a rename, so that a crash leaves the old state or the new one. `sync --merge` writes several files, and a crash between them [can lose changes](#known-wrong-answers) |
| `br` and the port can work side by side | The port takes the locks that `br` takes, in its order |
| Nothing is touched before it is sure | A handler that has to refuse does so before it writes, creates, renames or locks anything |
| `issues.jsonl` isn't overwritten blindly | The same checks as `br`'s before an export: conflict markers, issues that only the file has, a file that is newer |
| A stale database doesn't answer | Changes in `issues.jsonl` are imported first, as `br` does |
| A commit during a read is noticed | The command looks again before the answer goes out, and starts anew if it has to |
| Nothing half-done is printed | The answer is collected in memory and written at the end |
| Memory | One arena, nothing freed, gone when the process ends |

The Linux programs are static and make their system calls directly. The macOS programs link only `libSystem`.

---

## How It Is Checked

Each claim here belongs to one of three classes, and they aren't mixed:

| Class | What it covers |
|---|---|
| **Proved** | Only what a Rattle verdict covers, on x86-64 Linux. So far that is one kernel, `k_line`, written in AVX2 as an `asm fn` with the contract of beads_rattle's own function. The program has the same function in `kern.S`. That both have the same bytes isn't shown yet |
| **Compared on every input** | The display width of each Unicode code point, against beads_rattle's function |
| **Tested** | Everything else, all arm64 code included |

The tests:

| Test | What it does |
|---|---|
| `br/test/native.py` | Runs the captured cases and counts `native`, `missing` and `WRONG`. It compares the status and standard output, and not standard error |
| `br/test/pairs.py` | Runs `br` and the port on two copies of the same tracker, and compares status, both outputs, and what is in the folder and the database behind them. `pairs.txt` has 6,640 such lines: odd files, settings, locks, permissions, older databases |
| `md_fuzz.py`, `yaml_fuzz.py`, `regex_fuzz.py`, `fuzz_reader.py`, `accept_fuzz.py` in `br/test/` | Random Markdown, YAML, patterns and lines of `issues.jsonl`, against `br` |
| `br/test/a2x_test.py` | Runs each instruction line of the modules on random states, as arm64 and as translated for x86-64, and compares them |
| `br/test/kernels.c` | Kernels on random texts, against beads_rattle's own functions. Each text ends right before an unreadable page, so a read past the end is a crash |
| `br/test/kern.c` | Kernels against a plain C version of each, with unreadable pages on both sides |
| `br/test/plain.c` | Widths, wrapping and SHA-256 against beads_rattle and the system |
| `br/test/toon.c` | TOON of JSON texts, to compare with another encoder |
| `btree.c`, `commit.c`, `export.c`, `file.c`, `tables.c`, `newdb.c`, `sys.c` in `br/test/` | The parts for writing |
| `dates.c`, `jsonv.c` in `br/test/` | Dates as people type them, and JSON values, against libc and `br` |
| `br/test/smoke.sh` | The program works alone, in an empty folder |
| `br/test/bench.py` | Times both programs, only where their status, output and standard error are equal |

**Two of the 26,130 cases test nothing.** They have a word that the test harness doesn't know, so it stops before it starts any program.
`native.py` leaves them out, so it counts 26,128.

**What was run where.** The full count ran on Linux, x86-64 on a real processor and arm64 under qemu. The Mac program for Apple silicon comes
from the same source but for its system calls, and only samples were run there. The Intel Mac program was only built.

**You can't run the whole count from this repository alone.** `native.py` needs a checkout of
[beads_rattle](https://github.com/Dicklesworthstone/beads_rattle) for the cases, and the `cases.py` of the `porting-to-rattle` skill, which
isn't public. `kernels.c` and `plain.c` need a library made from beads_rattle's source with another script of that skill. The build,
`smoke.sh`, `kern.c` and `bench.py` need neither.

---

## Troubleshooting

### `br: this port doesn't do that yet`

Something in the tracker or its surroundings isn't ported: a damaged or very old database, a setting of the database engine, a file with
unusual permissions. Nothing was changed. Run the same line with the real `br`.

### It works with `--no-db` and not without

Then it is the database that the port can't take as it is. `br doctor`, of the real `br`, says what is wrong with it.

### `ld.lld` or `llvm-mc` is missing

Only the Linux targets need `ld.lld`, and only the x86-64 targets need `llvm-mc`. Both belong to LLVM: see [From Source](#from-source).
`bash br/build.sh mac-arm64` needs neither.

### `Illegal instruction`

The processor lacks an extension from the [table above](#processors). There is no fallback for older ones.

### An answer differs from `br`

That is a bug, always. Please [open an issue](https://github.com/Dicklesworthstone/flywheel_tools_assembler/issues) with the command line,
both outputs, and a tracker that shows it, if you can make one without private data.

---

## Limitations

| Missing today | Notes |
|---|---|
| **Damaged databases** | About 110 of the 124 missing cases: a damaged page, or a damaged side file of the database engine |
| **States of real trackers** | A database of schema 13 to 18, which older releases of `br` made, ends with 97 on every ordinary command, where `br` migrates it. Of 94 trackers in use 11 had one |
| **`doctor` in full** | Of 376 answers of `doctor` on copies of the same 94 trackers 82 ended with 97, and 28 lacked a line that `br`'s database engine prints to standard error |
| **Other projects' trackers** | Some commands with ids that `routes.jsonl` sends elsewhere, and `create` with links to other projects |
| **The log of `br`** | `-v`, `RUST_LOG=info` and `RUST_LOG=debug` print nothing here |
| **Windows** | Being written. Nothing of it is in this tree yet |
| **Intel Macs** | The program is built, and has never been run |
| **Older processors** | No fallback without the extensions in [Processors](#processors) |

### Known Wrong Answers

These stand in the source at `16971e2`. Those that can touch your data come first. Repairs of all but the first and the last are written, and
not in this tree yet.

| Where | `br` | This port |
|---|---|---|
| `epic close-eligible` where the close rules of `policy.yaml` forbid it | Refuses with 4, and closes nothing | Closes the epics |
| `sync --merge`, killed while it writes | Not measured in the same way | At 9 of 70 points of interruption the other side's changes were lost without a word |
| `sync --reconcile` with `beads.db` gone and changes still in its `-wal` | Refuses with 6 | Goes on, and drops the `-wal` |
| `sync --import-only`, `config delete`, `query save` with `beads.db` gone | Keep the leftover `-wal` and `-shm` in `.br_recovery/` | Delete them |
| `--no-db sync --merge` and `--no-db sync --reconcile` beside a database of an older schema | Refuse with 2 | Write |
| `doctor migrate-schema heal` where the index of the `-wal` is lost | Says that the database is busy, and changes nothing | Rebuilds from `issues.jsonl`. The old database stays in `.br_recovery/` |
| A new database in a folder with a long name, no prefix set anywhere | Shortens the name: `myt` | Takes all of it: `mytracker` |
| `create` in a tracker that names no prefix | Takes that of the first issue in `issues.jsonl` | Takes that of the first issue in the database, or refuses |
| `--db PATH init` | Makes `./.beads/beads.db`, with the locks beside PATH | Leaves a lock file in another folder in 20 of 224 combinations |
| Reads beside a database with a damaged page | Fails, or answers from what is left, by its own rules | Another answer or status in about 100 of 2,847 lines |
| Dates that another program wrote in another form, such as `2025-03-01 23:00:00` | Sorted as text | Sorted by time |
| `BEADS_JSONL` or `jsonl_export` outside `.beads/`, id lengths and types beyond their limits, a prefix without a usable letter | Has its own rules for when that is an error | Another status, in most of the other 228 wrong cases |

### Known Differences

Everywhere else, what isn't ported ends with 97. In these places the port answers, and not quite as `br` does:

| Where | `br` | This port |
|---|---|---|
| `-v`, `RUST_LOG=info`, `RUST_LOG=debug` | Prints its log to standard error | Prints nothing there |
| A write, beside the database | Leaves the side files and receipts of its database engine | Leaves none of them. `br` makes what it needs when it opens the database |
| A write whose text can't be printed, such as into a closed pipe | Has changed the database, and exports the change with the next command | Has exported it already |
| `issue_prefix` and `prefix` both in one settings file | Takes one of them by chance | Takes `issue_prefix` |
| An id that `routes.jsonl` sends to a folder that is gone | Names the folder in the error with its `..` | Names it without |
| `upgrade` | Asks for releases of beads_rust | Asks for releases of this repository. There are none yet |

---

## FAQ

### Q: Can I use this instead of `br` today?

Not for issues that matter to you. It reads and writes the same files as `br`, and refuses what it isn't sure of. But it is young, it has
been tested only by the agents that wrote it, it still meets trackers that it can't take, and some of its answers are
[known to be wrong](#known-wrong-answers).

### Q: Why assembly, and not better Rust?

To find out what it is worth. `br` pays for generality that a port with a fixed target can skip: a full SQLite engine and a command-line
parser for every option, for instance. How much of the gain is left once everything is ported is the open question, which is why each number
here comes with its count.

### Q: Is it proved correct?

No, apart from one kernel. beads_rattle is proved equal to its spec, and this port is tested against the same cases. Testing covers those
cases and nothing beyond them.

### Q: Why status 97 instead of calling the real `br`?

A program that quietly calls another one looks complete while it isn't. With 97 the gaps are countable, and so is the progress. The programs
that it starts are those that `br` starts too: `git`, `curl` and your editor.

### Q: Who writes the assembly?

AI coding agents, under the rules in [AGENTS.md](AGENTS.md). That is also why the checks are strict: a gap isn't closed
until its cases are native and none is wrong.

### Q: Which tools come next?

`br` has to be a complete drop-in first.

---

## AI Agent Integration

Agents that work on this repository start with [AGENTS.md](AGENTS.md). It has the rule about one binary, the order of sources for what `br`
does, the calling conventions, and how to coordinate.

The open work is tracked in this repository's own `.beads/`, with the released `br`. It covers all of `br` 0.7.6, not only the next steps:

```bash
br ready --json          # what can be worked on
br show fta-fyk.7.2      # one of them: the cases run on macOS
```

---

## About Contributions

Please don't take this the wrong way, but I do not accept outside contributions for any of my projects. I simply don't have the mental bandwidth to review anything, and it's my name on the thing, so I'm responsible for any problems it causes; thus, the risk-reward is highly asymmetric from my perspective. I'd also have to worry about other "stakeholders," which seems unwise for tools I mostly make for myself for free. Feel free to submit issues, and even PRs if you want to illustrate a proposed fix, but know I won't merge them directly. Instead, I'll have Claude or Codex review submissions via `gh` and independently decide whether and how to address them. Bug reports in particular are welcome. Sorry if this offends, but I want to avoid wasted time and hurt feelings. I understand this isn't in sync with the prevailing open-source ethos that seeks community contributions, but it's the only way I can move at this velocity and keep my sanity.

---

## License

MIT License (with OpenAI/Anthropic Rider). See [LICENSE](LICENSE) for details.

---

<div align="center">
  <sub>Written in assembly. Tested against br. Counted, not estimated.</sub>
</div>
