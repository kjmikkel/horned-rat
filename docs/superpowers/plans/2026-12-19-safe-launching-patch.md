# Safe launching, the patch repo's half: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `tools/run-game.ps1` heals a registry redirect left by a killed run, and prints and checks one build stamp at start; the patch DLL logs its commit on its first line.

**Architecture:** A JSON journal of the registry values the launcher replaced is written before the first registry write and deleted after a clean restore. The next start of either launcher restores from it. A stamp function hashes the patch and the game's `GAMEF.DLL`, and refuses to start when the copy's `wing32.dll` is not the build just made. The DLL gets its commit from a CMake step that runs on every build.

**Tech Stack:** PowerShell 7 and Pester 5 (`tools/`, `tests/tools/`), CMake and C++20 (`src/wing32/`), Catch2 via ctest.

**Spec:** `docs/superpowers/specs/2026-12-19-workflow-improvements-design.md`, item 3. The Decompilation repo's half is `docs/superpowers/plans/2026-12-19-safe-launching-hr.md`; it reads this plan's journal format.

## Global Constraints

- **Journal path (default):** `%LOCALAPPDATA%\HornedRat\registry-journal.json`. One fixed per-user path: the two launchers use different run folders and must find the same file.
- **Journal format v1** (UTF-8 without BOM, keys exactly as written, other launchers read this file):
  ```json
  { "version": 1, "launcher": "run-game.ps1", "pid": 1234,
    "processStart": "2026-12-19T15:00:00.0000000Z", "runDir": "C:\\...\\build\\game",
    "key": "Software\\Mindscape\\WarHammerFB",
    "values": { "InstallDir": { "existed": true, "value": "C:\\gog" },
                "LocalDir": { "existed": false, "value": null } },
    "createdKeys": ["Software\\Mindscape", "Software\\Mindscape\\WarHammerFB"] }
  ```
  `values` has the five subkeys `InstallDir`, `LocalDir`, `RemoteDir`, `SaveDir`, `UpdateDir`; `value` is the subkey's default value. `createdKeys` are relative to HKCU, shallowest first. `processStart` is the launcher process's start time, UTC.
- The journal is written atomically (temp file in the same folder, then rename) **before** the first registry write, and deleted only after the restore.
- Never touch the GOG folder, `horned-rat.ini`, or the owner-only files (`.trail/`, `.claude/`, `CLAUDE.md`, `AGENTS.md`, `.mcp.json`, `docs/handoff.md`).
- Tests never use the real journal path or the real key `Software\Mindscape\WarHammerFB`; they use `HKCU:\Software\HornedRatTest\<guid>` and a journal under `$TestDrive`.
- `clang-format` 19.1.7 clean (`clang-format --dry-run --Werror $(git ls-files '*.cpp' '*.h')`); Pester, ctest and the build pass.
- Red/green TDD for every task.

## Review Focus

- A journal whose launcher is dead is restored, warned about, and deleted (Task 1).
- A journal whose launcher is **alive** refuses the start and leaves the registry alone; two launchers can never run at once (Task 1).
- A journal that cannot be parsed is moved to `registry-journal.json.bad` with a warning and does not block the start (Task 1).
- A restore from a journal tolerates a subkey that is already gone and a key that was already removed (Task 1).
- The stamp refuses when the copy's `wing32.dll` differs from the build just made, e.g. locked by a running game, and works with `-NoStart` (Task 2).
- No git, or a shallow clone, in the configure step: the commit is `unknown`, the build still works (Task 3).

---

### Task 1: The registry journal and recovery in `tools/GameCopy.psm1`

**Risk: high** (it writes to the registry and decides what to restore).

**Files:**
- Modify: `tools/GameCopy.psm1` (`Invoke-WithGameRegistry`, lines 87-174; export list, line 209)
- Create: `tests/tools/fixtures/registry-journal-v1.json` (a golden file in the format above, with the values `C:\gog` and `C:\copy` that the tests use)
- Modify: `tests/tools/GameCopy.Tests.ps1` (the `Describe 'Invoke-WithGameRegistry'` block at line 124: its `BeforeEach` gets the journal default; the warn tests at lines 168-203 keep passing)
- Modify: `docs/smoke-test.md` (a line on the journal under the registry item)

**Interfaces:**
- Produces:
  - `Get-RegistryJournalPath [-Path <string>] -> string`: `$Path` when given, else `%LOCALAPPDATA%\HornedRat\registry-journal.json`.
  - `Restore-RegistryFromJournal -JournalPath <string> -> string[]`: if no file, returns `@()`. Parses it, restores each `values` entry (sets the default value, or removes the subkey when `existed` is false), then removes `createdKeys` deepest first while empty, deletes the file, and returns the restored subkey names. On a parse error: moves the file to `<path>.bad`, warns, returns `@()`.
  - `Invoke-WithGameRegistry` gains `-JournalPath <string>` (default `(Get-RegistryJournalPath)`) and `-Launcher <string> = 'run-game.ps1'`. Order of work: (1) if a journal exists and its `pid` is alive with a matching `processStart` (within 2 s), throw `"another launcher (<launcher>, pid <pid>) is running on this game; nothing was changed"`; (2) otherwise call `Restore-RegistryFromJournal` and, if it restored anything, warn `"restored the registry from an earlier run (<launcher>, pid <pid>) that was killed"`; (3) save values as now, write the journal, then redirect; (4) in `finally`, restore as now, then delete the journal.
- Exported: `Get-RegistryJournalPath`, `Restore-RegistryFromJournal`.

- [ ] **Step 1: Write the failing tests**, in `GameCopy.Tests.ps1`. In the `BeforeEach` of the `Invoke-WithGameRegistry` block set `$PSDefaultParameterValues['Invoke-WithGameRegistry:JournalPath'] = Join-Path $TestDrive 'journal.json'` (and `'Restore-RegistryFromJournal:JournalPath'` likewise). New `It` blocks, each seeding a journal file by hand with the helper `New-TestJournal -Pid <int> -Start <datetime> -Values <hashtable>`, defined in the file:
  - `'writes the journal before redirecting and deletes it after a clean run'`: inside the script block, the journal file exists and has `version` 1, `pid` equal to `$PID`, `key` equal to `$key`, and `values.SaveDir.existed` equal to the seeded state; afterwards it does not exist.
  - `'deletes the journal when the run throws, after restoring'`.
  - `'restores the registry from a dead launcher's journal, warns, and deletes it'`: seed `SaveDir` as `C:\copy\SAVE` (redirected) and a journal for a pid that does not exist (use `[int]::MaxValue`) saying `SaveDir` was `C:\gog\SAVE`; run `{ 1 }`; afterwards `SaveDir` is `C:\gog\SAVE`, the warning matches `*restored the registry from an earlier run*`, the file is gone.
  - `'refuses to start when the journal's launcher is alive'`: journal with `pid` = `$PID` and `processStart` = this process's `StartTime.ToUniversalTime()`; expect `Should -Throw '*another launcher*'`; the registry value and the journal file are unchanged.
  - `'a pid that is alive but started at another time counts as dead'`: same pid, `processStart` one day earlier: restores.
  - `'moves an unreadable journal aside and carries on'`: file content `not json`; the run succeeds, `journal.json.bad` exists, a warning matches `*unreadable*`.
  - `'a journal naming a subkey that is gone restores without error'`.
  - `'reads the golden file'`: `Restore-RegistryFromJournal` on a copy of `fixtures/registry-journal-v1.json` (with its `key` replaced by the test key) restores its two values.

- [ ] **Step 2: Run the tests; they fail** (`Invoke-Pester -Path tests/tools/GameCopy.Tests.ps1 -Output Detailed`: the new `It`s fail on the missing parameter and functions).

- [ ] **Step 3: Implement `Get-RegistryJournalPath` and `Restore-RegistryFromJournal`** in `GameCopy.psm1`, using `ConvertFrom-Json` and the existing key-creation helpers. Process liveness: `Get-Process -Id $pid -ErrorAction SilentlyContinue` and `StartTime.ToUniversalTime()` within 2 seconds of `processStart`.

- [ ] **Step 4: Change `Invoke-WithGameRegistry`** as in Interfaces. Write the journal with `ConvertTo-Json -Depth 5` to `<path>.tmp` then `Move-Item -Force`; create the folder when missing. Keep the existing `-GogDir` and copy-prefix warnings: they cover leftovers made before journals existed.

- [ ] **Step 5: Run Pester**: `Invoke-Pester -Path tests/tools -Output Detailed -CI`. Expected: all pass, including the old warn tests.

- [ ] **Step 6: Commit**
  ```powershell
  git add tools/GameCopy.psm1 tests/tools docs/smoke-test.md
  git commit -m "feat(tools): a registry journal, so the next start heals a killed run"
  ```

---

### Task 2: The build stamp and its refusal in `run-game.ps1`

**Risk: low.**

**Files:**
- Modify: `tools/GameCopy.psm1` (new function, export), `tools/run-game.ps1` (print it, lines 56-58)
- Modify: `tests/tools/GameCopy.Tests.ps1`, `tests/tools/run-game.Tests.ps1`

**Interfaces:**
- Produces: `Get-BuildStamp -CopyDir <string> -SourceDll <string> [-GogGamefSha256 <string>] -> pscustomobject` with `PatchSha256` (of `SourceDll`), `InstalledSha256` (of `<CopyDir>\wing32.dll`), `GamefSha256` (of `<CopyDir>\GAMEF.DLL`, or `$null` when missing) and `GamefKind` (`'GOG'` when equal to `-GogGamefSha256`, `'rebuilt'` otherwise, `'missing'`). All hashes lower-case hex. `-GogGamefSha256` defaults to the module constant `$script:GogGamefSha256`, equal to `kGogSha256` in `src/core/gamef_layout.cpp`.
- Consumes: `Install-PatchIntoCopy` (existing, `tools/GameCopy.psm1:64`).

- [ ] **Step 1: Write the failing tests** in `GameCopy.Tests.ps1`: `Get-BuildStamp` on a fake copy returns equal `PatchSha256` and `InstalledSha256` after `Install-PatchIntoCopy`; `GamefKind` is `GOG` for a file whose hash is passed as `-GogGamefSha256`, `rebuilt` for other content, `missing` with no file. In `run-game.Tests.ps1`: with `-NoStart`, the output has one line matching `Build stamp: patch [0-9a-f]{12}, GAMEF.DLL [0-9a-f]{12} \((GOG build|rebuilt)\)`; and a second test that overwrites `<copy>\wing32.dll` with other bytes through a mock `Install-PatchIntoCopy` (or by locking the file with an open `FileStream`) expects `Should -Throw '*is not the build just made*'`.
- [ ] **Step 2: Run them; they fail** (`Get-BuildStamp` is not defined).
- [ ] **Step 3: Implement `Get-BuildStamp`** (`Get-FileHash -Algorithm SHA256`), export it, and in `run-game.ps1` replace the `Patch installed (...)` line with the stamp line from the test; throw `"the copy's wing32.dll is not the build just made (sha256 <installed12> against <patch12>): is the game still running and holding it?"` when `InstalledSha256 -ne PatchSha256`. For `rebuilt`, the line ends `(rebuilt: the patch's battle view is off for it)`.
- [ ] **Step 4: Run Pester; expected all pass.**
- [ ] **Step 5: Commit** `feat(tools): run-game prints a build stamp and refuses a stale install`.

---

### Task 3: The commit in the patch DLL's first log line

**Risk: high** (the build system and CI).

**Files:**
- Create: `cmake/stamp.cmake` (a script run with `cmake -P`)
- Modify: `src/wing32/CMakeLists.txt` (line 4: the `HR_VERSION` definition), `src/wing32/runtime.cpp:63`, `tests/platform/proxy_init_test.cpp:22`
- Modify: `README.md` (one line: the log's first line shows the commit)

**Interfaces:**
- Produces: a generated header `${CMAKE_BINARY_DIR}/generated/hr_stamp.h` defining `HR_COMMIT` as a string: `git rev-parse --short=12 HEAD`, with `-dirty` appended when `git status --porcelain` is not empty, or `unknown` when git fails. The script rewrites the file only when its content changes. A custom target `hr_stamp` (`ALL`) runs it on every build; `wing32` depends on it and includes the folder.
- The first log line is `horned-rat <HR_VERSION> (<HR_COMMIT>) loaded`.

- [ ] **Step 1: Update the failing test** in `tests/platform/proxy_init_test.cpp`: replace the substring at line 22 with a regex check `horned-rat 0\.1\.0 \(([0-9a-f]{12}(-dirty)?|unknown)\) loaded` (Catch2 `Matches` on the log's first line).
- [ ] **Step 2: Build and run ctest; expected FAIL** (`cmake --build --preset <the one the README names> ; ctest --preset <same>`).
- [ ] **Step 3: Write `cmake/stamp.cmake` and wire it** as in Interfaces; change `runtime.cpp:63` to log the line above.
- [ ] **Step 4: Build, ctest, `clang-format --dry-run --Werror`** over the tracked sources; expected all pass. Then run the Linux core job's configure locally if WSL is available, or note that CI runs it.
- [ ] **Step 5: Check the staleness case by hand**: commit an empty change, rebuild without reconfiguring, and confirm the log line's commit changed (`unknown` is acceptable only without git).
- [ ] **Step 6: Commit** `feat(wing32): the first log line carries the commit`.

---

### After the three tasks

Run `Invoke-Pester -Path tests/tools -Output Detailed -CI`, the ctest preset, and the format check once more. The Decompilation half reads the journal format above and the golden file in `tests/tools/fixtures/`.
