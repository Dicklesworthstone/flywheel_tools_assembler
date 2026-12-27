# AGENTS.md: flywheel_tools_assembler

Machine-code ports of the agent flywheel tools. The first is `br` 0.7.6 (beads_rust), in `br/`, by hand in assembly for x86-64 and
arm64, on Linux and macOS, and then Windows. It starts from `~/projects/beads_rattle`, a port whose spec is written in AnTT and tested on 26,130 cases.

**RULE 0**: what the owner (Jeffrey) says overrides all of this. **Never delete files**, and never run `git reset --hard`, `git clean`,
`git checkout -- FILE`, `git stash` or `rm -rf`. Kill only processes whose PID you started. One branch: `main`. No worktrees.

## The owner's rule: ONE binary, a true drop-in

`out/TARGET/br` is the whole program. It has to do everything that `br` 0.7.6 does: every command, option and format, reads **and writes**
of the SQLite database, `issues.jsonl`, locks, history, config, errors, on macOS and Linux, and then on Windows.

- **Never a second program.** No bigger `br` beside it, no hand-over, no call of the installed `br`, no switch in the environment that
  turns to another way. The owner calls that reward hacking, and it is. The only programs that this one may start are those that `br`
  itself starts for the same command: `git`, `curl`, `$EDITOR`.
- **What isn't ported is missing.** Its handler returns `NOT_MINE`, and `main.S` ends with 97 and `br: this port doesn't do that yet`.
  There are no agreed refusals here: each `NOT_MINE` that a line of `br` can reach belongs to an open bead.
- **Never answer differently from `br`.** A wrong byte, or a wrong row in the database, is worse than a gap. When you aren't sure, return
  `NOT_MINE` and say in the bead what is left. Before a handler is sure, **nothing may be written, created, renamed or locked**.
- The numbers that count: of 26,130 cases, `native`, `missing`, and `WRONG`, which has to be 0 (`br/test/native.py`). Nobody tells a
  speed or a size without them.

## What the behavior is

In this order. Don't guess, and don't remember `br`: look.

1. `~/projects/beads_rattle/goldens.json` and `cases.tsv`: what `br` did. Never edited, by anyone.
2. `~/projects/beads_rattle/beads_rattle/specs/*.antt` and `docs/SPEC.md`: the rules. `Record.antt` is the order of an issue's fields.
3. `~/projects/beads_rattle/{beads_rattle,shell}/src/*.rt`: working code for all of it. `fast.rt` is the JSONL reader, `store.rt` the
   database reader. beads_rattle is **read-only** for you. Others work there.

## Code

- `br/include/layout.h` (struct offsets) and `br/include/api.h` (each function that a module offers) are the contract between modules.
  layout.h has one owner, the orchestrator: ask. In api.h you may add to your own module's part.
- **A module is written once, for arm64: `br/arm-64/NAME.S`.** `br/build.sh` translates it for x86-64 with `br/tools/a2x.py`. By hand for each
  machine are only `rt`, `kern`, `text` and `shablock`. Never write `br/x86-64/NAME.S` for another module. What the translator needs:
  - A function's answer is in a register, never in the flags. Flags don't live across a `bl`.
  - A frame begins with `stp x29, x30, [sp, #-N]!`, or with `sub sp, sp, #N` and right behind it `stp x29, x30, [sp]`. N is a multiple of 16.
    Only `x15` may hold a return address in a function without a frame.
  - x18 is never used. More than five arguments (`x5` and up) only between modules that are translated, never to `rt`, `kern`, `text`, `shablock`.
  - The system's own numbers (`O_*`, ..) are loaded with `NUMBER w1, (O_RDONLY | O_NOFOLLOW)`. Ask `#ifdef OS_MAC`, never `__APPLE__`.
  - A line that it doesn't know stops the build and is named. Use a plainer instruction. The translator is the orchestrator's: ask for a new form.
- Somebody's unfinished module breaks `br/build.sh` for all. Build the last commit with only your files over it instead:
  `bash br/tools/mine.sh NAME arm-64/file.S include/hold.h -- mac-arm64`. The program is in `br/out/mine/NAME/br/out/TARGET/br`.
- **A commit can happen at any moment**, by an automatic sweep of every file that rested for 90 seconds, so `br/arm-64/`, `br/include/` and
  `br/tools/` have to build at all times. A new module, or a change that takes longer than that, is written in **`br/next/NAME.S`**, which
  `build.sh` doesn't read. `mine.sh NAME next/NAME.S` builds with it in the place of `arm-64/NAME.S`. It moves to `arm-64/` when it links and
  its cases have no wrong answer. The line in `handlers.h` is the orchestrator's.
- After each change: `bash br/tools/mine.sh NAME FILE..` for all four targets. If x86-64 differs from arm64 in anything, tell the orchestrator at once.
- Every global function has the arm64 C ABI. Say above it what it takes, returns, and expects. Callee-saved registers are saved.
  In the modules by hand for x86-64: `rsp` is 16-aligned at each `call`, and `vzeroupper` comes before `ret` where `ymm` was used.
- Only `rt.S` makes system calls. Memory comes from `arena_alloc`. Nothing is freed.
- This repository is public, and a commit can be out a minute later: no names of hosts or people, no home folders, nothing from a real tracker.
- Never read past the end of a text, not even inside a page: files are mapped, and the next page may not be there.
- Vectors for what is long (scans, hashes, compares), plain code for the rest. The processors: x86-64-v3 with SHA, and armv8 with crypto.
- `bash br/build.sh mac-arm64` assembles and links in a second. Build all four targets before you hand over. Look at `cmd_show.S`, `main.S`
  and `record.S` for how things are written here.
- **This Mac is very busy.** Here only: assemble, and run your own small tests. Batches (conformance, fuzzing, timing) are the
  orchestrator's, on a Linux host. Don't use cargo, and don't start anything that runs for more than a minute.

## Honest work

- **Working code is the product.** No plans, reports, matrices, ledgers, dashboards or status files. If you feel like writing a document,
  write a function. A comment says what the code can't.
- Real code and its real test in the same bead. No stubs that pretend, no `TODO` that returns a success, no special case for a golden's
  input, no weakened check, no golden touched.
- A bead that still returns `NOT_MINE` for something in its scope isn't finished. It stays open. The bead names the cases that have to be
  native.
- **Only the orchestrator closes beads**, after running the cases. You say "ready", with the files, what you ran, its real output, and what
  doesn't work yet. "Didn't get to X" is welcome. "Done" that isn't is the one thing that is not forgiven.
- Commits are the orchestrator's. Don't commit, and don't touch files that another agent has reserved.

## Working together

- `br ready --json`, then `br update ID --status in_progress --assignee NAME`. Beads are in this repository's `.beads/`. Use the
  installed `br`, not the one that we build.
- Agent Mail, with this folder's absolute path as the project: register, reserve your files, mail short facts that others need
  (a function that is there now, a trap you hit). **If mail is down (it was at the start), use
  `br comments add BEAD --message "..."`** on the bead of whom it concerns, look at your own bead's comments between steps, and go on: the files
  that your bead names are yours, and no others.
- Blocked on somebody's function? Write against its comment in the bead, and go on. Don't wait.
