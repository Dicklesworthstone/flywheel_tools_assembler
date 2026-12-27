# Changelog

All notable changes to **flywheel\_tools\_assembler** -- ports of the Agent Flywheel tools to hand-written arm64 and x86-64 machine code. The first is [`br`](https://github.com/Dicklesworthstone/beads_rust) 0.7.6.

Project inception: 2026-12-26. Repository: <https://github.com/Dicklesworthstone/flywheel_tools_assembler>.

This changelog is organized by capability rather than diff order. Each version section groups changes into what they mean for users, not how they fell out of the commit graph. Commit links are live and point to the canonical GitHub URL.

**Notation**

- **Release** = published GitHub Release with pre-built binaries attached.
- **Tag** = git tag without a published GitHub Release.
- **Native** = a captured case of `br` that the port answers with the same status and standard output. From 4a9bb05 on, standard error is compared too, on x86-64. **Missing** = it ends with status 97, "not ported yet". **Wrong** = it answers otherwise, which is always a bug.
- Commit links: `https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/<HASH>`

**Scope window:** every commit from inception ([9c7f5bd](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/9c7f5bd), 2026-12-26) through [cd2bae8](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/cd2bae8), 2026-12-26. Later commits aren't described yet. Counts are those that each commit recorded.

## Version Timeline

There are no releases or tags yet. The first release waits until the port can stand in for `br`.

| Version | Date | Kind | Headline |
|---|---|---|---|
| [Unreleased](#unreleased) | 2026-12-26 | None | 3,803 of 26,128 captured cases native on arm64 and on x86-64, 0 wrong: 2,414 answers and 1,389 messages on wrong command lines. `init` is the only write. No Windows |

How the count grew. The first rows cover only the commands that were being ported, so their totals differ:

| Commit | Scope of the count | Native | Wrong |
|---|---|---|---|
| [ed41ad7](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/ed41ad7) | `ready`, `blocked`: 1,534 cases | 359 | 0 |
| [992d6bc](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/992d6bc) | `ready`, `blocked`, `show`: 2,600 cases | 638 | 0 |
| [b7ccd81](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/b7ccd81) | The same and `list`: 5,451 cases | 1,097 | 0 |
| [502bf70](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/502bf70) | The same: 5,451 cases | 1,288 | 0 |
| [c2b0cdf](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/c2b0cdf) | Everything: 26,130 cases | 1,473 | 0 |
| [803773e](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/803773e) | The same, and x86-64 for the first time: 1,473, from 28 | 1,473 | 0 |
| [4a9bb05](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/4a9bb05) | The same, with standard error compared too | 1,470 | 0 |
| [1ddbcd7](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/1ddbcd7) | The same | 1,677 | 0 |
| [cd2bae8](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/cd2bae8) | The same without the two empty cases: 26,128 cases, 1,389 of them wrong command lines | 3,803 | 0 |

**The counts of all 26,130 cases are 2 too high as recorded.** Two cases have a word that the test harness doesn't know, so it stops before it starts any program, and `native.py` finds them native whatever the port does. Without them the four rows before the last are 1,471, 1,471, 1,468 and 1,675. `native.py` leaves them out since cd2bae8.
Up to 803773e the counts say nothing about standard error. Three of those 1,473 answers were wrong there: `br` moves a torn WAL away and warns, and the port said nothing. It ends with 97 there now. Five of the native cases at 1ddbcd7 have `-v`, where `br` prints its log to standard error and the port prints nothing.

## Representative commits

The commits to read first:

- [cd2bae8](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/cd2bae8) -- `init`, the first command that writes, and `br`'s messages for wrong command lines.
- [1ddbcd7](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/1ddbcd7) -- TOON, one parser for the options of every command, and the parts of a write.
- [803773e](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/803773e) -- x86-64 from the same source as arm64, by a translator, and the test of each instruction line.
- [c2b0cdf](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/c2b0cdf) -- one binary: the hand-over to a second program is removed, and what isn't ported ends with 97.
- [59f4e73](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/59f4e73) -- the first answers from `br`'s SQLite database, read in place.
- [521d7c1](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/521d7c1) -- the vector kernels, their tests against beads\_rattle, and the first proved kernel.
- [b7ccd81](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/b7ccd81) -- `list` with its filters, as JSON and as text.
- [9c7f5bd](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/9c7f5bd) -- the start: a freestanding program on four targets, and the counter of native cases.

---

## Unreleased

Everything so far, from one day of work on 2026-12-26. It began in [beads\_rattle](https://github.com/Dicklesworthstone/beads_rattle), the port of `br` to Rattle, as the question whether that project's spec, proofs and 26,130 captured cases could carry a much smaller and faster port in machine code.

### One binary, and an honest gap

- **The hand-over to a second program is gone** ([c2b0cdf](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/c2b0cdf)). Until this commit, a call that the assembly couldn't answer started `br-full`, a larger build of the Rattle port beside it. Commit messages before it mention that program. It hid what was missing, so it is removed, with its environment variables.
- What isn't ported now prints `br: this port doesn't do that yet` and ends with status 97, before anything is written to standard output.
- The smoke test runs the program alone, in an empty folder with an empty `PATH`.

### Commands

Text output means text into a pipe or a file. At a terminal, where `br` draws panels and colors, it ends with 97.

- **`ready` and `blocked`** ([ed41ad7](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/ed41ad7), [59f4e73](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/59f4e73)): first from `issues.jsonl`, then from `br`'s database, with labels read by their index and `blocked_issues_cache` used where `br` uses it.
- **`show`** as JSON ([992d6bc](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/992d6bc)) and as text ([7c8cbc9](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/7c8cbc9)). The database answers by its indexes, without a scan of the table. Text is wrapped by Unicode width.
- **`list`** as JSON and text, with its common filters ([b7ccd81](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/b7ccd81)).
- **`comments ID`** as JSON and text ([ef5adae](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/ef5adae)). `comments add` is a write, and missing.
- **`search`** with `--all` and `--limit`, for ASCII texts ([3620bf6](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/3620bf6)).
- **`dep cycles`**, first only where there is no cycle ([2e611ad](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/2e611ad)), and with cycles too since [cd2bae8](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/cd2bae8).
- **TOON**, made from the JSON answer ([1ddbcd7](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/1ddbcd7)): `--format toon` for `list`, `ready`, `blocked` and `search`, for `show` since cd2bae8, and `BR_OUTPUT_FORMAT` and `TOON_DEFAULT_FORMAT` for these and `show`, `comments` and `dep cycles`.
- One parser knows the options of every command of `br` ([1ddbcd7](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/1ddbcd7)). That a line is understood doesn't mean that its command is ported.
- **Wrong command lines** end with status 2 and `br`'s message, for every command ([cd2bae8](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/cd2bae8)): all 1,389 such cases.
- `dep tree` and `dep list`, more forms of `show`, `list` and `comments ID`, and settings from `config.yaml`, the user's files and the environment ([cd2bae8](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/cd2bae8)).

### Reading the tracker

- `beads.db` and its WAL are mapped and read in place. Before the rows may answer, the port checks for what `br` would import or flush first ([59f4e73](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/59f4e73)).
- Locks and leftover files beside a missing database are recognized ([992d6bc](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/992d6bc)), and every read looks at the database's other files ([b7ccd81](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/b7ccd81)).
- `issues.jsonl` is read in one pass. Dates with offsets, other forms of the file, and wisps are read too ([502bf70](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/502bf70)).

### Toward writes

- **`init`** makes a tracker ([cd2bae8](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/cd2bae8)): 136 of its 153 cases are answered. `br` reads the new databases as it reads its own. The side files of `br`'s database engine aren't made: `br` makes them when it opens the database.

No other command writes yet. These parts are there with tests of their own, and only `init` calls some of them:

- The system calls that a write needs ([55e2008](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/55e2008)).
- Locks, history and whole files (`file.S`), SQLite's pages and trees (`btree.S`), the commit of a change (`commit.S`), the lines of `issues.jsonl` (`export.S`), and the rows that each change makes (`tables.S`) ([1ddbcd7](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/1ddbcd7)).

### Kernels

- NEON and AVX2 scans, UTF-8 validation, comparison and hashing, and the text functions for numbers, JSON strings and dates ([521d7c1](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/521d7c1), [ed41ad7](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/ed41ad7)).
- SHA-256 with the ARMv8 instructions ([ed41ad7](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/ed41ad7)). On x86-64 with SHA-NI, or plain code where the processor has none ([803773e](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/803773e)).
- Case-insensitive substring search in NEON, equal to beads\_rattle's on 400,000 random texts ([3620bf6](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/3620bf6)).

### Platforms

- The program starts on four targets: `mac-arm64`, `linux-arm64`, `linux-x64` and `mac-x64`. Linux programs are static and use no libc ([9c7f5bd](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/9c7f5bd)).
- **x86-64 answers the same cases as arm64** ([803773e](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/803773e)). A module is written once, for arm64, and `br/tools/a2x.py` translates it when it is built. Before that commit only `--version` and `-V` worked there.
- `br/test/a2x_test.py` runs each instruction line of the modules, and each shape of a line again with other registers, on random states on both machines: 18,441 tests with 40 states each, no difference, and 43,964 at [cd2bae8](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/cd2bae8).
- `br/tools/calls.py` stops the build where a register is still needed behind a call that destroys it ([1ddbcd7](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/1ddbcd7)). It found two such places, and one went wrong on x86-64 only.
- The x86-64 targets need `llvm-mc` and Python to build, since [803773e](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/803773e).
- The Intel Mac build links, and has never been run. Windows isn't started.

### Proofs, tests and measurement

- `k_line`, the scan for the end of a line, is proved by Rattle as an AVX2 `asm fn` for x86-64 Linux ([521d7c1](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/521d7c1)). The program has the same function in `kern.S`, and that both have the same bytes isn't shown yet. Everything else is tested, not proved.
- `br/test/native.py` counts native, missing and wrong answers over `br`'s captured cases ([9c7f5bd](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/9c7f5bd)).
- Kernels run on random texts that end right before an unreadable page, against beads\_rattle's own functions ([521d7c1](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/521d7c1)).
- The display width was compared for every Unicode code point ([7c8cbc9](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/7c8cbc9)).
- `br/test/bench.py` times the port and `br` in turns, and refuses to time a command whose answers differ ([09e1c36](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/09e1c36)).

### Known gaps

- All writes, most commands, text at a terminal, and Windows. Many calls that `br` answers with an error end with 97 here.
- `br`'s log to standard error (`-v`, `RUST_LOG=info` or `debug`) isn't printed.
- At a terminal, messages on wrong command lines have no color, and the panel of `init` is always made for 80 columns. The counts don't show it, because the terminal of the captured cases always has 80 columns, and standard error is never one.
- The work left is in `.beads/issues.jsonl`: 74 beads that cover all of `br` 0.7.6 ([ca858e1](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/ca858e1)).
