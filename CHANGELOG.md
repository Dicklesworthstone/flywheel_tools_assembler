# Changelog

All notable changes to **flywheel\_tools\_assembler** -- ports of the Agent Flywheel tools to hand-written arm64 and x86-64 machine code. The first is [`br`](https://github.com/Dicklesworthstone/beads_rust) 0.7.6.

Project inception: 2026-12-26. Repository: <https://github.com/Dicklesworthstone/flywheel_tools_assembler>.

This changelog is organized by capability rather than diff order. Each version section groups changes into what they mean for users, not how they fell out of the commit graph. Commit links are live and point to the canonical GitHub URL.

**Notation**

- **Release** = published GitHub Release with pre-built binaries attached.
- **Tag** = git tag without a published GitHub Release.
- **Native** = a captured case of `br` that the port answers with the same status and standard output. From 4a9bb05 on, standard error is compared too, on x86-64. **Missing** = it ends with status 97, "not ported yet". **Wrong** = it answers otherwise, which is always a bug.
- Commit links: `https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/<HASH>`

**Scope window:** every commit from inception ([9c7f5bd](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/9c7f5bd), 2026-12-26) through [3187394](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/3187394), 2027-01-01.

## Version Timeline

There are no releases or tags yet. The first release waits until the port can stand in for `br`.

| Version | Date | Kind | Headline |
|---|---|---|---|
| [Unreleased](#unreleased) | 2027-01-01 | None | 32,013 of 32,109 captured cases native on x86-64 Linux, 76 missing, none otherwise. On Windows a write can still lose data if another SQLite program has the database open. No release for Windows |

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
| [6fde1a2](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/6fde1a2) | The same: the first writes, and imports | 9,812 | 0 |
| [e63f0a1](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/e63f0a1) | The same: text at a terminal, `count`, `stale`, `stats` | 10,892 | 0 |
| [1a61fe4](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/1a61fe4) | The same: most writing commands | 17,391 | 0 |
| [e18bb7d](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/e18bb7d) | The same: damaged and older databases, `policy.yaml` | 23,088 | 0 |
| [7af0684](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/7af0684) | The same: `graph`, `orphans`, more of `sync` | 23,336 | 0 |
| [c6d226a](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/c6d226a) | The same: `upgrade`, dead links | 25,556 | 0 |
| [ff4ffcc](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/ff4ffcc) | The same: Markdown by an exact reader | 25,880 | 0 |
| [542afa3](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/542afa3) | The same | 25,925 | 0 |
| [548992e](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/548992e) | The same: YAML by an exact reader | 25,938 | 0 |
| [3bb8bbd](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/3bb8bbd) | The same: `doctor` on databases from use, files that may not be written | 25,943 | 4 |
| [6194f0b](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/6194f0b) | The same: issues of other trackers in `show` | 25,954 | 0 |
| [4182b86](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/4182b86) | The same: `doctor --repair` keeps what stands only in the database | 25,975 | 5 |
| [039086a](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/039086a) | The same: links to other projects | 25,983 | 0 |
| [16971e2](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/16971e2) | The same: the order of `doctor`'s checks | 25,985 | 4 |
| [f6981b3](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/f6981b3) | With 4,592 cases that were captured later: 30,720 cases. Changes to issues of other trackers, close gates, capacity limits | 29,068 | 228 |
| [1bd3e86](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/1bd3e86) | With 601 more: 31,321 cases. Lost, older and damaged databases, dates of other programs | 30,135 | 5 |
| [a0f6d2e](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/a0f6d2e) | With 788 more: 32,109 cases. Odd databases, odd places for `issues.jsonl`, patterns for close reasons | 30,835 | 0 |
| [1afbc3c](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/1afbc3c) | The same: dates that `br` can't read, tables that lack a column | 31,876 | 0 |
| [724d44a](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/724d44a) | The same: indexes that lack entries, `config edit`, paths behind `--db`. 31 cases that had counted with made-up sums are missing now | 31,899 | 0 |
| [9fbb018](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/9fbb018) | The same: a safety check that was missing with `--no-db`, `sync --merge` in memory, dates that `br` can't read in every export and import | 32,036 | 0 |
| [4da9516](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/4da9516) | The same: `doctor` and its repairs beside damaged databases, another database or a folder behind `--db`. 23 cases that had counted with a copy that was never made are missing now | 32,013 | 0 |
| [a09ba98](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/a09ba98) | The same: the files beside the database, `RUST_LOG`, terminals, held locks in `doctor`, and the formats that the environment asks for. Hardly any recorded case has these | 32,013 | 0 |
| [3187394](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/3187394) | The same: repairs beside a database that lacks a table or an index, and keys that stand twice. No recorded case shows them | 32,013 | 0 |

From e18bb7d to cf94a83 up to 23 cases counted as native and were wrong: see [Wrong answers on healthy trackers](#wrong-answers-on-healthy-trackers).

From c6d226a on, 15 to 18 cases of `ready` and `blocked` are counted apart: the harness asked `br` with `--no-db`, and the case doesn't say so. The 4 or 5 in some of the last rows are tables of `history list` with the path of the folder in them where the cases were recorded.

**The count flatters the port**, which was written against these cases. Of 4,592 cases that were captured from the same `br` later and played on 2026-12-30 for the first time, the build of 16971e2 answers 3,083 (67.1 %), refuses 1,277 and answers 228 wrongly. The captured cases come from small trackers that a test made. Beside a live `br` 0.7.6, on copies of real trackers and on files in odd states, the port gave wrong answers at every one of these commits, also where the last column says 0. The sections below name the worst.

**The counts of all 26,130 cases are 2 too high as recorded.** Two cases have a word that the test harness doesn't know, so it stops before it starts any program, and `native.py` finds them native whatever the port does. Without them the four rows before cd2bae8 are 1,471, 1,471, 1,468 and 1,675. `native.py` leaves them out since cd2bae8.
Up to 803773e the counts say nothing about standard error. Three of those 1,473 answers were wrong there: `br` moves a torn WAL away and warns, and the port said nothing. It ends with 97 there now. Five of the native cases at 1ddbcd7 have `-v`, where `br` prints its log to standard error and the port prints nothing.

## Representative commits

The commits to read first:

- [3187394](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/3187394) -- `doctor --repair` and `--repair-indexes` beside a database that lacks a table or an index, and what the commits before it did wrong there. Its message lists it.
- [a09ba98](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/a09ba98) -- what was wrong in everyday use in every commit before it, and no recorded case shows: `RUST_LOG`, `doctor` beside a held lock or on a terminal, a command that is killed in a fresh clone. Its message lists it.
- [4da9516](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/4da9516) -- the end of recovery copies that were named and never made, `doctor` and its repairs beside a damaged table or index, `--db` with a folder or another database, and what was wrong in every commit before it on healthy trackers. Its message lists it.
- [9fbb018](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/9fbb018) -- the check for an interrupted merge, which every commit before it lacks with `--no-db`, and what `sync --merge` did wrong on healthy trackers. Its message lists it.
- [1afbc3c](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/1afbc3c) -- dates that `br` can't read either, tables that lack a column, and the answers of `search` and `doctor` that were wrong on healthy trackers. Its message lists them.
- [724d44a](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/724d44a) -- indexes that lack entries, a table `issues` that lacks columns, damaged copies and older databases beside a log, `config edit`, and the end of two made-up sums. Its message lists what was wrong before.
- [a0f6d2e](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/a0f6d2e) -- odd databases, odd places for `issues.jsonl`, patterns for close reasons. Its message lists what was answered wrongly before it.
- [9f5eceb](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/9f5eceb) -- a write goes into the database's own file, so that another SQLite program beside it loses nothing.
- [1bd3e86](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/1bd3e86) -- the last of eleven that were tested together: what `br` does beside a database that is gone, cut off, of an older schema, lacking a table or damaged, and with dates that another program wrote. Its message says what is known to be wrong, the loss of data beside another open SQLite program first.
- [59ac932](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/59ac932) and [f6981b3](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/f6981b3) -- of the 228 wrong answers in the cases captured later 196 are right now and 32 are refused, and `sync --merge` no longer loses the other side's changes when it is killed midway (83 points of interruption).
- ([6275888](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/6275888)) and ([4182b86](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/4182b86)) -- `doctor --repair` threw away what stood only in the database, and what it does now.
- [039086a](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/039086a) -- links to issues of other projects, and rows that other programs leave behind.
- [3bb8bbd](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/3bb8bbd) -- `doctor` on databases from use, history and settings that name another database, and how the program ends when its output breaks off.
- [c6faaf6](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/c6faaf6) -- rows of comments and events that the port hadn't seen, and that an export would have dropped.
- [b5358e2](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/b5358e2) -- rules that were measured on copied trackers only and were wrong for one in its own place.
- [548992e](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/548992e) -- YAML and policies read the way that `br`'s own reader does it.
- [ff4ffcc](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/ff4ffcc) -- Markdown at a terminal, written from the source of `br`'s parser.
- [e18bb7d](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/e18bb7d) -- older and damaged databases, `policy.yaml` in the writes, and most of the commands that were missing.
- [6fde1a2](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/6fde1a2) -- a write leaves the rows that `br` leaves.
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

Everything so far, from a week of work from 2026-12-26 to 2027-01-01. It began in [beads\_rattle](https://github.com/Dicklesworthstone/beads_rattle), the port of `br` to Rattle, as the question whether that project's spec, proofs and 26,130 captured cases could carry a much smaller and faster port in machine code.

### One binary, and an honest gap

- **The hand-over to a second program is gone** ([c2b0cdf](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/c2b0cdf)). Until this commit, a call that the assembly couldn't answer started `br-full`, a larger build of the Rattle port beside it. Commit messages before it mention that program. It hid what was missing, so it is removed, with its environment variables.
- What isn't ported now prints `br: this port doesn't do that yet` and ends with status 97, before anything is written to standard output.
- The smoke test runs the program alone, in an empty folder with an empty `PATH`.

### Data that could have been lost

Wrong answers of earlier commits that touched data, or could have:

- **The copy that `doctor --repair-indexes` keeps lacked the newest changes** ([3187394](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/3187394)). `br` writes the log into the database first and then copies it. The port copied the file alone, without what was still in the log beside it. The database itself lost nothing. But whoever went back to the copy lost these changes.
- **`sync --import-only --rebuild` changed columns of the issues that it takes along** ([3187394](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/3187394)), which are deleted ones, and unsaved ones that `issues.jsonl` doesn't have. An `original_size` that is NULL became -9223372036854775808, an empty `external_ref` became NULL, and a missing `content_hash` was computed.
- **A schema that lacks a table or an index was completed while an interrupted merge waits** ([3187394](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/3187394)). `br` refuses there and leaves the database alone. The port refused changes with the same words, but had already changed the schema. Reading commands answered, where `br` ends with an error.
- **`sync --merge --force-db` and `--force-jsonl` wrote links, labels and comments twice** ([a09ba98](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/a09ba98)), where another program had deleted an issue and left them in the database. Comments were doubled in `issues.jsonl`, too, and a unique index no longer fitted its table.
- **The same merges went on beside a link of an issue that isn't there** ([a09ba98](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/a09ba98)). `br` ends with `FOREIGN KEY constraint failed`, and changes nothing.
- **A command that was killed in a fresh clone could block the tracker for good** ([a09ba98](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/a09ba98)). Between making `beads.db-shm` and giving it its size there was a moment in which the file is empty. Beside an empty one both `br` and the port say "database is busy" until somebody deletes it. 6 of 542 places to kill the first command had this.
- **`doctor --robot-triage --repair-indexes` rebuilt the indexes of the database** ([a09ba98](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/a09ba98)), and left a copy of it. `br` ignores `--repair-indexes` there, and only reads.
- **With `--no-db`, `sync --merge` and `sync --reconcile` went ahead beside an interrupted merge** ([9fbb018](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/9fbb018)). `br` refuses there until `sync --merge` has finished it. The port didn't look at the database, and with `--force-db` it wrote `issues.jsonl` anew. The same look was missing with `--no-db` in `sync --import-only --rebuild`, `init`, `orphans --fix`, `query save` and `delete`, `history prune` and `restore` and `doctor --repair`, and with a database in `init --force`, in `sync --migrate-source-repo-path`, and in `sync --import-only` beside a damaged index of the table `metadata`.
- **`doctor --repair` deleted links to other projects that are written in capitals**, such as `EXTERNAL:a:b`, as links to an issue that isn't there ([4da9516](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/4da9516)). `br` keeps them. 9fbb018 had repaired this for imports and exports only.
- **The wrong file was taken for `issues.jsonl`** ([4da9516](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/4da9516)) where `metadata.json` names one that `br` never takes. `br` passes over six names there, such as `deletions.jsonl`, also with a folder before them. This port knew another list: it read and wrote `sync_base.jsonl` and any of the six with a folder before it, and passed over `routes.jsonl`, which `br` takes.
- **`doctor --repair` changed files where `br` refuses to** ([4da9516](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/4da9516)): in a tracker whose folder is called `_beads`, which `BEADS_DIR` allows. `br` repairs nothing outside of `.beads` and `.doctor`. The port ends with 97 there now.
- **Imports and exports deleted links to other projects that are written in capitals**, such as `EXTERNAL:a:b` ([9fbb018](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/9fbb018)). `br`'s SQL takes them for what they are and keeps them.
- **Every write lost data if another SQLite connection had the database open** ([9f5eceb](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/9f5eceb)). The port put a new file in the place of `beads.db`, so the other program went on in the old one, and its change or the port's was gone. On Linux and macOS a write now goes into the same file, under SQLite's own locks. On Apple silicon `br/test/beside.py` passes too, with [4e9667c](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/4e9667c): a0f6d2e, which changed this part again, didn't link for macOS. On Windows nothing has changed. The captured cases couldn't show this: none of them has a second program. `br/test/beside.py` does.
- **`sync --reconcile` and `sync --merge` could write an issue twice** ([a0f6d2e](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/a0f6d2e)). `--reconcile` did it where the database had the issue as an ephemeral one only, and `--merge` with `--force-db` or `--force-jsonl` could give two rows the same `external_ref`.
- **A change dropped comments, links or labels from `issues.jsonl`** where an index of the database had no entry for them ([724d44a](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/724d44a)). The rows were still in the database, but the line that the export wrote lacked them. `br` reads some of these tables without the index. The port compares the index with the table now before it changes anything, and ends with 97 where it can't do what `br` does.
- **`config set` and `config delete` went on without a tracker** where `--db` names a folder `.beads` that isn't there, and wrote the user's own settings ([724d44a](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/724d44a)). `br` ends with an error.
- **`sync --reconcile` beside an emptied `beads.db`** made a new database, though the log beside it still had the data ([a0f6d2e](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/a0f6d2e)). `br` refuses there, and so does the port now.
- **`doctor --repair` threw away what stood only in the database** ([6275888](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/6275888), [4182b86](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/4182b86)). Where the database could be read but had an error, it was made anew from `issues.jsonl`: unsaved issues and changes were gone, deleted issues came back, `events` and the other tables of history were empty, and the command ended with 0. If you ran it with a build before 6275888, the whole old database is in `.beads/.br_recovery/` and in `.doctor/runs/*/backups/.beads/`.
- **A doubled key in `config` made every changing command rebuild the database** from `issues.jsonl`, and deleted issues came back. Only 0a23b81 has this. It is repaired in 4182b86.
- **An export dropped comments** ([c6faaf6](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/c6faaf6)). Rows of `comments` and `events` that an early version of `br`'s engine had stored without the slot of their number were read as nothing. `sync --flush-only --force` wrote `issues.jsonl` without these comments and ended with 0. 9 of 94 real trackers that were looked at have such rows.
- **`history prune` deleted backups in a folder that may not be written**, where `br` refuses ([3bb8bbd](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/3bb8bbd)).
- **`.sync.lock` wasn't asked** before the import at a command's start, so an import could run beside somebody else's `sync` ([b5358e2](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/b5358e2)).

### Wrong answers on healthy trackers

Up to a0f6d2e these were wrong without any damage or odd data. All are repaired in [1afbc3c](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/1afbc3c):

- **`search` found issues that `br` misses.** Once some hundred comments have the word, `br`'s engine loses some of them, which is a mistake of `br`. The port gives the same list now.
- **`doctor` said "External changes pending import"** as soon as somebody had added an index, a column or a trigger to `br`'s tables. `br` says that all is in sync.
- **A command that only reads answered although it couldn't have the locks** where unsaved changes and a changed `issues.jsonl` come together. `br` ends with 7 there.
- **A change wrote an empty text over NULL** in six columns of `issues`. No answer shows it.

Up to 7638b06, repaired in [9fbb018](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/9fbb018):

- **`sync --merge`** lost an `external_ref` that is an empty text from `issues.jsonl`, and stored labels in another order than the line has them.
- **`--no-db sync --merge`** gave its note about an issue that both sides had made a number that another comment already has, and invented a `closed_at` for a deleted issue that has none.
- **With `--no-db`, an issue whose `updated_at` is before its `created_at`**: `sync --merge` wrote the old date, and `sync --migrate-source-repo-path` ended with an error.
- **`sync --flush-only`** beside a changed `issues.jsonl` and a date that `br` can't read said that the database is stale. `br` names the date.
- `update --claim` and `update --status in_progress` named the issues that block in another order than `br`: it has `zz-1.10` before `zz-1.1`.
- `sync --import-only --force --rename-prefix` counted deleted issues by their new ids, and some of its errors named the old id or had other words.
- `doctor` beside the receipt of an interrupted merge printed a sentence that `br` doesn't have. It ends with 97 now.

Up to da41a77, repaired in [3187394](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/3187394):

- **`doctor --repair` where the database lacks a table or an index** made it anew from `issues.jsonl` where `br` mends it in its place, and left links, labels, comments and marks that belong to no issue. `br` takes them out.
- **`doctor --repair-indexes`** added tables that aren't there, which `br` leaves alone. Where the database's name doesn't end in `.db`, its copy had another name than `br`'s.
- **An issue with an empty status** made `doctor --repair` rebuild the database without need.
- `config list` beside an interrupted merge of an older version had another warning.

Up to bfbdc72, repaired in [a09ba98](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/a09ba98):

- **With `RUST_LOG` set to anything**, and `br`'s own README recommends `RUST_LOG=error`, every error behind the first call of `git`, and every error of `doctor`, ended with 97, some of them after the work was done.
- **`doctor` beside another program that holds the write lock** gave up at once and called it a broken configuration. `br` waits up to 30 seconds, and then tells who may hold the lock. `doctor migrate-schema plan` printed an error there and its answer as well.
- **`doctor --repair` on a terminal** ended with 97, always. `--repair-indexes` had no colors there.
- **After `update ID --status in-progress`**, which makes a status of its own, every later write in that tracker ended with 97.
- `ready`, `blocked`, `stats` and `scheduler` with a stale cache showed other issues than `br`, where an ephemeral issue is the parent of another one and waits for something.
- A database that the port made lacked the files by which `br`'s engine knows that it is in order. So `br` looked through all of it when it opened it for the first time, and `doctor --json` had other words. In a fresh clone the files beside the database were readable for their owner only, whatever the umask says.
- Every error of `status --format json` came as text. `sync --status`, `--flush-only`, `--reconcile` and `--witness` with `--quiet` printed JSON if `BR_OUTPUT_FORMAT=json` is set, where `br` prints nothing. `dep tree`, `doctor` and `sync --reconcile-additive` took that variable otherwise than `br`, too.
- `info --schema` printed a list of tables that was written into the program, and not what is there.
- `create`, `search` and `update --if-unchanged` with two bad values named the other one.
- `sync --merge` and `sync --migrate-source-repo-path` wrote the present time into every row of `export_hashes`, also where nothing had changed.
- Beside databases of older versions, or of newer ones: reading commands took no locks, `epic close-eligible --dry-run` ended with an error, `gate list` had another one, and an index with an odd name was called missing.

Up to cf94a83, repaired in [4da9516](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/4da9516):

- **Recovery copies were named that were never made.** In some states `br` copies the whole database into `.beads/.br_recovery/` before it ends with an error that says so. The port printed the same sentence and made no copy: `doctor migrate-schema recover` on a healthy database without a log, and `list`, `comments add`, `sync` and others beside a log that is nothing but a header. 23 captured cases counted as native with it, because the comparison leaves out the folder's name, which changes from run to run. They end with 97 now. The README has a section about it.
- **`doctor --repair-indexes`** on a database that `br` packs again left the schema's number in the file as it was. `br` counts it up.
- `doctor migrate-schema plan`, `apply` and `heal` had other words than `br` beside an empty database, and with `--no-db` beside one that is cut off.
- `gate list ID` and `capacity exemptions` with `--no-auto-import` or `--allow-stale` gave another error than `br` beside a folder or a link behind `--db`.
- Reading commands with a folder behind `--db`, `doctor --no-db` with a database that isn't there, and `doctor health --json` beside a link. These four stood in the README's list of known wrong answers.

Up to 606a463, repaired in [724d44a](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/724d44a):

- **Two SHA-256 sums were made up.** `comments add`, `label add` and `defer` beside a damaged certificate of the log end in `br` with an error that names the sums of a recovery copy. The port printed this error without making such a copy, with the sums of other files. 31 captured cases counted as native with it, because the comparison leaves out what changes from run to run. They end with 97 now.
- **A database that is cut off** was called busy, with the right status and the wrong words, in 25 captured cases.
- `where` and `info` showed the path of `issues.jsonl` as it was typed where `--db` has `..` in it, and `config path` answered where `br` ends with an error.
- a0f6d2e had lost a warning on standard error. One of the 10,330 lines of `br/test/pairs.txt` showed it.

### Commands

- **Every command of `br` has a handler** ([e18bb7d](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/e18bb7d), [c30e109](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/c30e109), [c6d226a](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/c6d226a)). The writing ones came with [029c5ed](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/029c5ed), [cf37611](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/cf37611) and [be0e5aa](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/be0e5aa): `create`, `update`, `close`, `reopen`, `defer`, `delete`, `comments add`, `dep add`, `label`, `gate`, `epic`, `config`, `sync` and the rest.
- **Text at a terminal** has `br`'s panels, tables, trees and colors ([2e44992](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/2e44992)), and descriptions are drawn by an exact Markdown reader ([ff4ffcc](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/ff4ffcc)).
- `history` with a tracker or a database that an option, a variable or a setting names, whole paths in `db:` and `BD_DB`, and `doctor` on databases of older schemas ([3bb8bbd](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/3bb8bbd)).
- **Patterns for close reasons** in `policy.yaml`, all of them ([a0f6d2e](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/a0f6d2e)). The engine for them is written after the crate that `br` uses.
- `metadata.json` and `BEADS_JSONL` that name a file outside the folder, below a link or in a folder that isn't there; an empty `beads.db` or one that is no database; and lock files that are held or can't be opened, for every command ([a0f6d2e](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/a0f6d2e)).
- **Dates that `br` can't read** ([1afbc3c](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/1afbc3c)): a word, a day that no month has, a BLOB. `br` ends with an error where it reads one and works on where it doesn't. The port knows for each command which rows `br` would have read, also in `sync --merge`, `sync --reconcile` and the import at a command's start.
- **Tables that lack a column**, and a database without `metadata`, are made whole as `br` does it ([1afbc3c](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/1afbc3c)).
- **`config edit`** ([724d44a](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/724d44a)), which was missing altogether, though no captured case shows it: `$EDITOR`, `$VISUAL` or `vi`, only if it is one of the 23 editors that `br` allows, with `br`'s locks held while it runs. `br/test/editors.py` compares it in 212 situations. 6 of them, with an empty `HOME`, end with 97.
- **Indexes that lack entries**, a table `issues` that lacks some of its columns, damaged copies of a database, older databases beside a log, and variables that aren't UTF-8 ([724d44a](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/724d44a)): answered as `br` does, or refused before anything is touched.
- **All exports and imports beside dates that `br` can't read** ([9fbb018](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/9fbb018)): which of several bad dates `br` names depends on the order in which it reads issues, links and comments. The port reads in the same order now, and refuses where `br`'s order is chance.
- **`doctor` beside a damaged first page** of a table or index ([4da9516](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/4da9516)), which ended with 97 before: the report, `--repair --dry-run`, `--repair-indexes` and `--repair`, as text and as JSON, where no `sqlite3` is in `PATH`. `br/test/doctor_random.py` makes random trackers, damages one page and compares the answers, the rows, the row numbers and the kept copy with `br`'s.
- **`doctor` with another database or a folder behind `--db`** ([4da9516](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/4da9516)), and a folder behind `--db` for the other commands. A text or an empty file there still ends with 97.
- **`doctor --repair` beside keys that stand twice** in `metadata` or `config`, beside lock files of the engine that others may read, and beside rows that belong to nothing ([3187394](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/3187394)), which ended with 97 before, and `sync --import-only` beside such keys. `config set`, `audit` and `agents` work beside databases that `br` never opens for them.
- An answer that can't be written ends as `br` ends it: status 8 for JSON and TOON, an abort for text, the signal for a closed pipe. Usage lines have the name that the program was called by ([3bb8bbd](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/3bb8bbd)).

What the first commits brought:

- **`ready` and `blocked`** ([ed41ad7](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/ed41ad7), [59f4e73](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/59f4e73)): first from `issues.jsonl`, then from `br`'s database, with labels read by their index and `blocked_issues_cache` used where `br` uses it.
- **`show`** as JSON ([992d6bc](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/992d6bc)) and as text ([7c8cbc9](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/7c8cbc9)). The database answers by its indexes, without a scan of the table. Text is wrapped by Unicode width.
- **`list`** as JSON and text, with its common filters ([b7ccd81](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/b7ccd81)).
- **`comments ID`** as JSON and text ([ef5adae](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/ef5adae)).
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
- YAML and policies are read by a reader written after the crate that `br` uses, with its error texts ([548992e](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/548992e)). The one before was wrong or refused on most random files.
- A lost index of the WAL, databases of older schemas, namespace sidecars and files that may not be written behave as beside `br`, or end with 97 ([4c8a135](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/4c8a135), [b5358e2](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/b5358e2), [3bb8bbd](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/3bb8bbd)).
- Two programs can work on one tracker: the port takes the locks that `br` takes, in its order ([41e2f77](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/41e2f77), [4e0075f](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/4e0075f)).

### Writes

- **`init`** makes a tracker ([cd2bae8](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/cd2bae8)): 136 of its 153 cases are answered. `br` reads the new databases as it reads its own. The side files of `br`'s database engine aren't made: `br` makes them when it opens the database.

The parts behind every write:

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
- The Intel Mac build links, and has never been run.

### Proofs, tests and measurement

- `k_line`, the scan for the end of a line, is proved by Rattle as an AVX2 `asm fn` for x86-64 Linux ([521d7c1](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/521d7c1)). The program has the same function in `kern.S`, and that both have the same bytes isn't shown yet. Everything else is tested, not proved.
- `br/test/native.py` counts native, missing and wrong answers over `br`'s captured cases ([9c7f5bd](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/9c7f5bd)).
- Kernels run on random texts that end right before an unreadable page, against beads\_rattle's own functions ([521d7c1](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/521d7c1)).
- The display width was compared for every Unicode code point ([7c8cbc9](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/7c8cbc9)).
- `br/test/bench.py` times the port and `br` in turns, and refuses to time a command whose answers differ ([09e1c36](https://github.com/Dicklesworthstone/flywheel_tools_assembler/commit/09e1c36)).

### Known gaps

- 76 of the captured cases end with 97, 47 of them where `br` names two sums of a recovery copy, 23 where it makes a whole copy first, and most of the others beside a damaged database.
- Some answers are known to be wrong, a few of them where data is at stake: the README lists them under Known Wrong Answers.
- `br`'s log to standard error (`-v`, `RUST_LOG=info` or `debug`) isn't printed.
- The Windows build was tried on small invented trackers only, and the Intel Mac build has never been run. On Apple silicon only samples of the cases were run.
- Nobody but the agents that wrote it has checked the port.
- The work left is in `.beads/issues.jsonl`.
