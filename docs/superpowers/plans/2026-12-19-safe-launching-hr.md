# Safe launching, the `hr` half: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.
>
> **Where this runs:** the **Decompilation** repo, on a new branch cut from `main` **after `pinned-patch` is merged** (that branch adds `patch_dll`, `stage_patch` and the staging in `hr build` and `hr run`; this plan edits those). If it is not merged yet, cut from `pinned-patch` instead and say so in the PR. This plan lives in the Patch repo only because it was written there; copy it into the Decompilation repo's `docs/superpowers/plans/` as the first commit.

**Goal:** `hr run`, `hr run --original` and `hr launch-check` heal a registry redirect left by a killed run, and `hr build` / `hr run` print and check one build stamp.

**Architecture:** A journal of the registry values `registry_install_dir` replaced, in the format the Patch plan fixes, written before the first registry write and removed after the restore. The next start restores from it. A stamp (patch DLL hash, installed hash, `GAMEF.DLL` kind) is printed by `_stage` and refused on a mismatch.

**Tech Stack:** Python 3.12 (`winreg`, `ctypes`, `json`), pytest.

**Spec:** `docs/superpowers/specs/2026-12-19-workflow-improvements-design.md`, item 3 (Patch repo). The journal format and the golden file come from `docs/superpowers/plans/2026-12-19-safe-launching-patch.md`, "Global Constraints" and `tests/tools/fixtures/registry-journal-v1.json`.

## Global Constraints

- **Journal:** the same file and format as the Patch plan: `%LOCALAPPDATA%\HornedRat\registry-journal.json`, `version` 1, keys `launcher`, `pid`, `processStart` (UTC ISO-8601), `runDir`, `key`, `values` (the five subkeys, each `{existed, value}`), `createdKeys` (relative to HKCU, shallowest first). `launcher` is `"hr run"`. Atomic write (temp file in the same folder, then `os.replace`) before the first registry write; removed only after the restore.
- A journal whose launcher is alive (`pid` alive and its start time within 2 s of `processStart`) refuses the start with `another launcher (<launcher>, pid <pid>) is running on this game; nothing was changed`, exit code 2 from the CLI. A journal that cannot be parsed is moved to `<path>.bad` with a warning and does not block.
- Tests never use the real journal path or the real key; they use `Software\HornedRatTest\...` (`TEST_KEY` in `test_build.py`) and a journal under `tmp_path`. An autouse fixture in `conftest.py` points the default journal path at `tmp_path` so no test touches `%LOCALAPPDATA%`.
- Tests that touch the registry carry `@pytest.mark.xdist_group("registry")`.
- The stamp compares the **installed** `wing32.dll` in the run folder with `patch_dll`; it never requires a rewrite (`stage_patch` already skips identical bytes, because a running game locks its DLL).
- `docs/tools.md` rows are updated in the commit that changes the command. Lines at most 100 columns in C and headers; Python has no limit rule.
- `hr check` stays green. Red/green TDD for every task.

## Review Focus

- Killing `hr run` leaves a journal; the next `hr run`, `hr run --original` or `hr launch-check` restores the previous values (Task 2).
- A leftover redirect from before journals existed (no journal) is still not silently saved as "previous": the start warns when a value points into a run folder (Task 2).
- A journal written by the PowerShell launcher is restored by `hr`, and the reverse (Task 1, golden file).
- A live launcher's journal refuses the start, and a reused pid with another start time does not (Task 1).
- The stamp refuses when `patch_dll_sha256` is set and the file differs, and says which pin was used (Task 3).
- The stamp line says `rebuilt` for `build/game`'s `GAMEF.DLL` without refusing: the patch treats every rebuild as an unknown build (Task 3).

---

### Task 1: `tools/hr/journal.py`

**Risk: high** (it decides what the registry gets restored to).

**Files:**
- Create: `tools/hr/journal.py`, `tools/tests/test_journal.py`, `tools/tests/fixtures/registry-journal-v1.json` (a copy of the Patch repo's golden file)
- Modify: `tools/tests/conftest.py` (the autouse default-path fixture)

**Interfaces:**
- Produces:
  - `default_path() -> Path`: `%LOCALAPPDATA%\HornedRat\registry-journal.json`, overridable through the module variable `DEFAULT_PATH` (what the conftest fixture sets).
  - `@dataclass Journal`: `launcher: str`, `pid: int`, `process_start: str`, `run_dir: str`, `key: str`, `values: dict[str, tuple[bool, str | None]]`, `created_keys: list[str]`.
  - `write(journal: Journal, path: Path | None = None) -> None`, `read(path: Path | None = None) -> Journal | None` (`None` when absent; a parse error moves the file to `.bad`, warns on stderr and returns `None`), `remove(path=None)`.
  - `owner_alive(journal: Journal) -> bool`: `OpenProcess` / `GetProcessTimes` through `ctypes`; alive only when the process exists and its creation time is within 2 s of `process_start`.
  - `restore(journal: Journal, winreg_module=winreg) -> list[str]`: sets each `existed` value, deletes each subkey that did not exist, then deletes `created_keys` deepest first while empty; tolerates keys already gone; returns the restored subkey names.
  - `current_process_start() -> str`: this process's creation time, UTC ISO-8601.

- [ ] **Step 1: Write the failing tests** (`test_journal.py`, `xdist_group("registry")`): write then read round-trips; `read` of the golden file gives the expected values (`C:\gog`, `C:\copy`) and `launcher == "run-game.ps1"`; `read` of `not json` returns `None` and leaves `<path>.bad`; `owner_alive` is true for `os.getpid()` with `current_process_start()`, false for the same pid with a start a day earlier, false for pid `2**31 - 1`; `restore` against `Software\HornedRatTest\<uuid>` puts back two seeded values and deletes a subkey with `existed: false`, and a second `restore` of the same journal does not raise.
- [ ] **Step 2: Run `python -m pytest tools/tests/test_journal.py -q`; expect FAIL.**
- [ ] **Step 3: Implement the module** as above; write the file with `json.dumps(..., indent=2)` UTF-8 without BOM, keys in the Patch plan's spelling (`processStart`, `runDir`, `createdKeys`) mapped from the dataclass's snake_case.
- [ ] **Step 4: Run the tests; expect PASS.**
- [ ] **Step 5: Commit** `feat(hr): a registry journal both launchers share`.

---

### Task 2: `registry_install_dir` uses the journal

**Risk: high.**

**Files:**
- Modify: `tools/hr/build.py` (`registry_install_dir`, with `PATH_KEYS`, `GAME_KEY` nearby; `run_game`, `launch_check`), `tools/hr/cli.py` (the exit code 2 path in `_cmd_run`, `_cmd_launch_check`), `tools/tests/test_build.py` (the tests at lines 85-141 keep passing; new ones added), `docs/tools.md` (the `hr run` and `hr launch-check` rows), `docs/notes/run-directory.md` (the registry paragraph), `docs/smoke-test.md` (the last item)

**Interfaces:**
- Consumes: Task 1.
- Produces: `registry_install_dir(run_dir: Path, key: str = GAME_KEY, *, journal_path: Path | None = None, launcher: str = "hr run")` as a context manager. Order: (1) read the journal; if present and `owner_alive`, raise `LauncherBusy(str)` (new exception in `build.py`); if present and dead, `restore` it, remove it and print `restored the registry from an earlier run (<launcher>, pid <pid>) that was killed`; (2) save the current values as now; if a saved value lies inside a run folder (`build\game`, `build\game-original` under the repo, or the given `run_dir`) and no journal explained it, print a warning naming the key and value; (3) write the journal, then redirect; (4) in `finally`, restore as now, then `journal.remove`.

- [ ] **Step 1: Write the failing tests** in `test_build.py` (`xdist_group("registry")`, `TEST_KEY`, `tmp_path` journal): a clean run leaves no journal and has one inside the block; a raising run restores and removes it; **a killed run**, simulated by writing the journal and the redirected values by hand and calling `registry_install_dir` again, restores the earlier values and prints the warning; a live-owner journal raises `LauncherBusy` with registry and journal unchanged; a pre-journal leftover (value inside `run_dir`, no journal) prints the warning and still restores that value afterwards; `_cmd_run` returns 2 and prints the message on `LauncherBusy` (the `_run_cli` helper, line ~481).
- [ ] **Step 2: Run them; expect FAIL.**
- [ ] **Step 3: Implement** as in Interfaces; `launch_check` and `run_game` pass through (they call `registry_install_dir` already).
- [ ] **Step 4: Run `python -m pytest tools/tests/test_build.py tools/tests/test_journal.py -q`; expect PASS.**
- [ ] **Step 5: Commit** `feat(hr): registry_install_dir journals its redirect and heals a killed run`.

---

### Task 3: The build stamp and the optional pin

**Risk: low.**

**Files:**
- Modify: `tools/hr/build.py` (`stage_patch`, line ~218 on `pinned-patch`), `tools/hr/cli.py` (`_stage`, line ~2387), `tools/hr/config.py` (`LocalConfig`, `load_local`), `config/local.example.toml`, `tools/tests/test_build.py`, `tools/tests/test_config.py`, `docs/tools.md` (`hr build`, `hr run`, `hr log` rows), `README.md` (step 6), `docs/notes/run-directory.md`

**Interfaces:**
- Produces:
  - `@dataclass(frozen=True) Stamp`: `patch_sha256: str | None` (of `patch_dll`, `None` when no patch), `installed_sha256: str | None` (of `run_dir/wing32.dll`), `gamef_sha256: str`, `gamef_kind: str` (`"original"` when equal to the GOG `GAMEF.DLL`'s SHA-256, else `"rebuilt"`), `line() -> str`: `Build stamp: patch <12 hex>, GAMEF.DLL <12 hex> (original|rebuilt)`; with no patch `Build stamp: no patch, GAMEF.DLL ...`; `rebuilt` ends `(rebuilt: the patch's battle view is off for it)`.
  - `stamp(gog_dir: Path, run_dir: Path, patch_dll: Path | None) -> Stamp`.
  - `stage_patch(...)` keeps returning its message and the CLI then prints `stamp(...).line()`; `PatchError` when `installed_sha256 != patch_sha256` (`the run folder's wing32.dll is not the build at <patch_dll> ...: is the game still running and holding it?`) and when `LocalConfig.patch_dll_sha256` is set and `patch_sha256` differs (`patch_dll is <12 hex> but patch_dll_sha256 pins <12 hex>`).
  - `LocalConfig.patch_dll_sha256: str | None`, read from `config/local.toml` (optional key `patch_dll_sha256`, 64 hex digits, validated; a bad value is a `ConfigError` naming the key).

- [ ] **Step 1: Write the failing tests**: `stamp` on a fake tree gives equal patch and installed hashes after `stage_patch`, `original` for an identical `GAMEF.DLL` and `rebuilt` for another; `Stamp.line()` for the three cases; `stage_patch` raising when the installed file differs (`patch_dirs` fixture, line ~674, plus a hand-overwritten `wing32.dll` and a second file held open for the locked case); the pin: matching passes, differing raises; `load_local` reads, validates and defaults `patch_dll_sha256`; the `_stage` CLI test (`_fake_stage`, line ~749) shows the stamp line in the output.
- [ ] **Step 2: Run them; expect FAIL.** **Step 3: Implement.**
- [ ] **Step 4: Run `python -m pytest -n auto`; expect PASS.**
- [ ] **Step 5: Commit** `feat(hr): hr build and hr run print and check a build stamp`.

---

### Task 4: `hr log` shows the patch's own first line

**Risk: low.**

**Files:**
- Modify: `tools/hr/runlog.py`, `tools/tests/test_runlog.py` (find the existing file), `docs/tools.md` (`hr log` row)

**Interfaces:**
- Produces: `hr log` prints `patch: horned-rat 0.1.0 (<commit>) loaded`, taken from the log's first `loaded` line, so the run's patch build is on record next to the build stamp `hr run` printed. (The commit comes from the Patch plan's Task 3; a log line without a commit prints as before. `hr` knows only hashes, so it makes no comparison.)

- [ ] **Step 1: Write the failing test**: a sample log with the new first line prints the `patch:` line with the commit; an old-format line (`horned-rat 0.1.0 loaded`) prints as before. **Step 2: run, expect FAIL. Step 3: implement. Step 4: run, expect PASS.**
- [ ] **Step 5: Commit** `feat(hr): hr log shows which patch build ran`.

---

### After the four tasks

Run `hr check` and open the PR. Then, with both halves merged, kill an `hr run` by hand and start `run-game.ps1`: the registry should heal and the warning name the dead launcher; that manual check is the only part no test covers.
