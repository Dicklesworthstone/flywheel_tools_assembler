# AGENTS.md: flywheel_tools_assembler

Machine-code ports of the agent flywheel tools. The first is `br` 0.7.6 (beads_rust), in `br/`, by hand in assembly for x86-64 and
arm64, on Linux and macOS. It starts from `~/projects/beads_rattle`, a port whose spec is written in AnTT and tested on 26,130 cases.

**RULE 0**: what the owner (Jeffrey) says overrides all of this. **Never delete files**, and never run `git reset --hard`, `git clean`,
`git checkout -- FILE`, `git stash` or `rm -rf`. Kill only processes whose PID you started. One branch: `main`. No worktrees.

## The rule that makes this fast and safe: native, or br-full

`out/TARGET/br` is the assembly. `out/TARGET/br-full` beside it is beads_rattle compiled as it is, with all 101 commands.

- A handler answers a command **only when it is sure of every byte**, and else returns `NOT_MINE`. Then `main.S` runs `br-full` on the
  same line. An odd option, a strange file, an unknown schema, a config key that you don't read: `NOT_MINE`. Never a guess.
- So before a handler returns a status, **nothing may be written, created, renamed or locked**. The answer goes to the out buffer.
- **Never answer differently from `br`.** A wrong byte is a bug. A `NOT_MINE` is only work left to do.
- `BR_ASM_NO_FALLBACK=1` turns the hand-over into a refusal with status 97. What still passes then is **native**. That is the one number
  that counts: native cases of 26,130, and each is compared byte for byte with what `br` printed.

## What the behavior is

In this order. Don't guess, and don't remember `br`: look.

1. `~/projects/beads_rattle/goldens.json` and `cases.tsv`: what `br` did. Never edited, by anyone.
2. `~/projects/beads_rattle/beads_rattle/specs/*.antt` and `docs/SPEC.md`: the rules. `Record.antt` is the order of an issue's fields.
3. `~/projects/beads_rattle/{beads_rattle,shell}/src/*.rt`: working code for all of it. `fast.rt` is the JSONL reader, `store.rt` the
   database reader. beads_rattle is **read-only** for you. Others work there.

## Code

- `br/include/layout.h` (struct offsets) and `br/include/api.h` (each function that a module offers) are the contract between modules.
  layout.h has one owner, the orchestrator: ask. In api.h you may add to your own module's part.
- `br/arm-64/NAME.S` and `br/x86-64/NAME.S`: the same module, the same functions, on both machines. A bead is done with both.
- Every global function has the platform's C ABI. Say above it what it takes, returns, and expects. Callee-saved registers are saved.
  x86-64: `rsp` is 16-aligned at each `call`, and `vzeroupper` comes before `ret` where `ymm` was used.
- Only `rt.S` makes system calls. Memory comes from `arena_alloc`. Nothing is freed.
- Never read past the end of a text, not even inside a page: files are mapped, and the next page may not be there.
- Vectors for what is long (scans, hashes, compares), plain code for the rest. The processors: x86-64-v3 with SHA, and armv8 with crypto.
- `bash br/build.sh mac-arm64` assembles and links in a second. Build all four targets before you hand over. Look at `rt.S`, `main.S`
  and `cmd_version.S` for how things are written here.
- **This Mac is very busy.** Here only: assemble, and run your own small tests. Batches (conformance, fuzzing, timing) are the
  orchestrator's, on a Linux host. Don't use cargo, and don't start anything that runs for more than a minute.

## Honest work

- **Working code is the product.** No plans, reports, matrices, ledgers, dashboards or status files. If you feel like writing a document,
  write a function. A comment says what the code can't.
- Real code and its real test in the same bead. No stubs that pretend, no `TODO` that returns a success, no special case for a golden's
  input, no weakened check, no golden touched.
- Returning `NOT_MINE` for the common case doesn't finish a bead. The bead names the cases that have to be native.
- **Only the orchestrator closes beads**, after running the cases. You say "ready", with the files, what you ran, its real output, and what
  doesn't work yet. "Didn't get to X" is welcome. "Done" that isn't is the one thing that is not forgiven.
- Commits are the orchestrator's. Don't commit, and don't touch files that another agent has reserved.

## Working together

- `br ready --json`, then `br update ID --status in_progress --assignee NAME`. Beads are in this repository's `.beads/`. Use the
  installed `br`, not the one that we build.
- Agent Mail, project `/Users/jemanuel/projects/flywheel_tools_assembler`: register, reserve your files, mail short facts that others need
  (a function that is there now, a trap you hit). **If mail is down (it was at the start), use
  `br comments add BEAD --message "..."`** on the bead of whom it concerns, look at your own bead's comments between steps, and go on: the files
  that your bead names are yours, and no others.
- Blocked on somebody's function? Write against its comment in the bead, and go on. Don't wait.
