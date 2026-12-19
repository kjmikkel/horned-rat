# Workflow improvements for the decompilation and the patch: design

Status: a prioritised list, agreed in conversation on 2026-12-19. Nothing here is built.
**The owner picked items 2 and 3 to plan first** (2026-12-19). Item 2 (`hr diffbuild`) lives in
the Decompilation repo; item 3 (safe launching) touches both repos. Item 1 follows item 2.

## Why

Both projects already move fast. In the Decompilation repo, GAMEF batches 11 to 16 landed in four
days (2026-12-15 to 12-18), and PRs #55 to #60 each merged within hours of opening. The slow parts
are around the work, not in it.

The owner named the one that hurts most: **the smoke tests pile up, because they need the owner at
the keyboard.** In their words they feel wasteful, they stopped finding anything to report, and
after a fair amount of play the repetition is rote.

## Evidence

Read from both repos on 2026-12-19.

- **Smoke tests.** `docs/notes/smoke-8.md` to `smoke-31.md` all say "not yet run": 24 checklists,
  the last played on 2026-11-23 (smoke 7). Smoke 7's two findings were both "the code that ran
  matches the original byte for byte", so not regressions. The owner reports that later issues
  were the original game's or came from savegames made with the earlier modification attempt.
- **What a smoke test can still catch.** Each matched function is byte-identical to the original,
  but each module is *relinked*. `hr roundtrip` checks the delink and relink of the untouched
  original, and `hr match` checks functions. Nothing compares the finished module with the
  original and explains every difference. That gap is what the checklists stood in for. The rest of
  what they check is the notes' claims ("this panel shows X"), which need reading, not playing.
- **`NONMATCHING`.** 142 functions in `src/GAMEF` carry the marker, mostly register or
  instruction-order ties. Each batch caps sampled searching at 60 minutes. decomp-permuter was tried
  once (`permuter-trial/`, PR #54) and made seven match.
- **Reviews.** Every GAMEF batch ends with a "batch N's review" commit that corrects the notes
  (batches 12 to 16). In the patch repo, the final reviews of 2026-12-19 found a CI format failure
  (five files) and an untested path, both mechanical enough for a script.
- **Checks.** `hr check` runs about ten minutes and must pass before a push. The patch repo's CI
  has three jobs (Windows: build, ctest and Pester; Linux core, per compiler; clang-format
  19.1.7); a local run of all of them is not one command.
- **Launching.** `hr run` killed mid-game left `HKCU\Software\Mindscape\WarHammerFB` pointing at its
  run folder; `run-game.ps1` now warns but does not heal. The owner once ran `hr run` while the
  new patch build was elsewhere. The `pinned-patch` branch (decomp) is not merged.
- **Planning.** Each batch writes a design and a plan (batch 16: 213-line plan; the patch's
  2026-12-19 specs and plans: 67 to 261 lines). The designs repeat the same approach ("one way,
  batch 15's"). Whether this costs much is **not measured**.
- **Hand-over notes.** The patch repo's `docs/handoff.md` was last written 2026-10-17 and does not
  describe the screenshot or run-game work. It is owner-only; this spec leaves it alone.

## Goals

- The owner plays the game for things only they can judge, not to confirm a build.
- A batch is shown correct by something a command can print.
- A mistake in launching (stale build, leftover registry redirect) is impossible to miss, or
  heals itself.
- Reviews spend their time on meaning, not on format and lint.

## Non-goals and anti-goals

- No change to how functions are matched or what counts as a match.
- Not "skip verification". Dropping a smoke test is only acceptable because something stronger
  replaces it (item 2). Until item 2 exists, item 1 does not start.
- No change to the Decompilation repo's, the GOG install's or the patch's owner-only files from
  this branch; the items are for later plans.

## Approaches considered for the smoke-test problem

| | What | Trade-off |
|---|---|---|
| **A. Prove it** | `hr diffbuild`: compare each built module with the original, sort every differing byte range into a known kind, fail on any unexplained one. | About one tools batch. Cannot see a behaviour change hidden inside an explained difference, which the layout checks make rare. |
| **B. Scripted drive** | An input script run inside the patch reaches a battle and presses F11 at fixed ticks; the agent reads the PNGs and compares original with rebuild. | One or two batches in the patch repo. Catches runtime breakage A cannot, but randomness and timing may make frames differ. Also self-tests patch features. |
| **C. Retire the checklist** | Keep one 15-minute smoke test for milestones and for pipeline or modded-build changes. | Free. Adds no safety by itself, matching what the history shows. |

**Chosen by the owner: C and A together, B later and as a patch-side project.**

## The list, in priority order

Items marked *(owner)* were agreed. The rest are proposals; the owner has not yet picked them.

### 1. Retire the per-batch smoke checklist *(owner)*
- **Removes:** 24 unplayed checklists, and a new one with each batch.
- **Cost:** none to do; one decomp docs change.
- **Approach:** a batch is done when `hr check` and the `hr diffbuild` report (item 2) are clean. The
  full `docs/smoke-test.md` run happens at milestones, when the build pipeline changes, or when
  the modded build changes. Each batch's `smoke-N.md` shrinks to "what is new" plus any claim
  still judged, which a reviewer settles by reading. **Starts only after item 2 exists.**

### 2. `hr diffbuild` *(owner)*
- **Removes:** the one thing the smoke tests did that nothing else does: confirming that the
  relinked module equals the original, apart from what is meant to differ.
- **Cost:** about one tools batch (the `hr tools` batches are one to two days).
- **Approach:** after `hr build`, map each byte range of `build/game/<module>` back to the
  original and classify differences: relocation fields (under `--shift`, also the moved
  addresses), the linker's headers, timestamp and checksum, a C-defined global at its split
  address, relinked runtime, and functions that run from C in the modded build. Print totals per
  kind and each unexplained range; exit 1 if any exists. Run it from `hr check`. Its first
  output also answers why the rebuilt `GAMEF.DLL` is not byte-identical.

### 3. Safe launching
- **Removes:** running a stale patch build by mistake; a leftover registry redirect after a
  killed run.
- **Cost:** small, about half a day.
- **Approach:** merge `pinned-patch`. Both launchers (`hr run`, `run-game.ps1`) print and log
  one build stamp at start: the patch DLL's commit and hash, and the GAMEF hash. A mismatch with
  the pinned one refuses to start. Each launcher writes a journal of the registry values it
  replaced, and the next start of either restores from it, instead of only warning.

### 4. One gate before review, and risk-tagged task reviews *(owner, for the review rule)*
- **Removes:** mechanical findings in final reviews (format, doc lint, untested path); a per-task
  review on every task.
- **Cost:** small.
- **Approach:**
  - Patch repo: `tools/check.ps1` runs what CI runs: configure, build, ctest, Pester,
    `clang-format --dry-run --Werror` (19.1.7), plus the Linux core job's compile where possible.
  - Decomp: `hr check --fast` runs `match --baseline` on the changed files, `lint`, `protos`,
    `externs`, `layouts` and the tests.
  - Plans mark each task `risk: high` or `risk: low`. Only `high` tasks get a per-task
    subagent review. The final review stays. The implementer runs the gate before asking for any
    review.

### 5. The patch accepts the rebuilt GAMEF
- **Removes:** the patch's battle view being off on the rebuilt `GAMEF.DLL`.
- **Cost:** small to medium; depends on item 2's findings.
- **Approach:** once the diff says what differs, either make the layout match where the patch reads
  (the camera block, `battle_view`'s offsets) or let the patch recognise the rebuild by a marker.
  Decide with the data.

### 6. Overnight permuter
- **Removes:** the 60-minute search cap per batch; hand-run permuter sessions.
- **Cost:** medium. Only changes the match percentage and the modded build, so it ranks below
  the above.
- **Approach:** `hr permute` takes the `NONMATCHING` functions as a queue, runs the permuter
  under a time and memory limit, and writes a report (matches found, best score otherwise) while
  the owner is away. A match is applied as a normal commit on a branch for review.

### 7. Range card
- **Removes:** a hand-written design and plan for each batch, which repeat the same approach.
- **Cost:** medium. Benefit not measured; confirm before planning.
- **Approach:** `hr range <va>..<va>` prints function count, bytes, x87 use, callers and callees
  outside the range, the data it touches and its likely class. A fixed template turns that into
  the batch's one-page design.

### 8. Patch scripted drive (approach B)
- **Removes:** the patch's in-game checks (zoom-out, sharp view), which also need the owner at
  the keyboard; also confirms original against rebuild at runtime.
- **Cost:** large.
- **Approach:** a script file read by the patch (`wait`, `click`, `key`, `shot`) drives a
  run; F11 writes PNGs and the existing `shot:` log line. The agent reads both. Decide after
  item 2, whether it earns its cost.

## Calls made in writing this (not the owner's)

- The order of items 3 to 8, and their costs. They are estimates from the history above.
- That item 1 waits for item 2.
- That `risk: high/low` is a field in the plan's task header. The owner chose the rule, not the
  mechanism.
- The "one tools batch" size for item 2.

## Left to the planner

- How `hr diffbuild` names its kinds, and its report format.
- Where the build stamp is logged, and the format of the registry journal.
- Whether item 6's report is JSON or markdown.

## Open

- The owner has not said whether the patch's own in-game checks feel as rote as the decomp's.
  Item 8 depends on it.
