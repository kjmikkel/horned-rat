# The Patch's Own Game Copy Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `tools/run-game.ps1` plays the game from `Patch/build/game/`, a mirror of the GOG install with the latest patch build installed, so development never writes to the GOG install.

**Architecture:** A PowerShell module `tools/GameCopy.psm1` holds the four testable steps (mirror, install, registry redirection, font release); `tools/run-game.ps1` is a thin script that chains them. Pester tests in `tests/tools/` cover the module and run in CI.

**Tech Stack:** PowerShell 7, Pester 5.

**Spec:** `docs/superpowers/specs/2026-12-19-patch-game-copy-design.md`

## Global Constraints

- The copy is `build/game/` under the repository root; never commit anything in it (`build/` is ignored).
- Never write to the GOG folder passed as `-GogDir`.
- Registry: `HKCU\Software\Mindscape\WarHammerFB`; subkeys and their folders inside the copy: `InstallDir` → the copy itself, `LocalDir` → `FILE`, `RemoteDir` → `REMOTE`, `SaveDir` → `SAVE`, `UpdateDir` → `Update`. The value set is each subkey's default value (REG_SZ).
- The original WinG's SHA-256 (from `tools/install.ps1`): `dfc3a949141dad973ad2eb4b66e3c8dc8dc7851fe8f360cd42697aab439d70c0`.
- Mirror skips, at the top level only and case-insensitively: `wing32.dll`, `wing32_orig.dll`, `horned-rat.*`.
- Verify: `Invoke-Pester -Path tests/tools -Output Detailed` passes, and `clang-format` is untouched (no C++ changes).

## Review Focus

- A GOG file the game also writes (a save in `SAVE\`) must not overwrite the copy's newer one. → Task 1 test `a file the game changed in the copy is kept`.
- The registry must be restored when the game run throws. → Task 1 test `the registry is restored when the run throws`.
- A key path that did not exist before the run must be gone afterwards, but a pre-existing parent must stay. → Task 1 test `keys the run created are removed, older ones stay`.
- GOG's `wing32.dll` is already the patch (the state before migration): install must refuse with a clear message, not copy the patch as `wing32_orig.dll`. → Task 1 test `a patched GOG install is refused`.
- The user's `horned-rat.ini` in the copy survives every run. → Task 1 test `the copy's own ini is never overwritten`.

---

### Task 1: `tools/GameCopy.psm1` and its tests

**Files:**
- Create: `tools/GameCopy.psm1`
- Test: `tests/tools/GameCopy.Tests.ps1` (follow the style of `tests/tools/install.Tests.ps1`: fake game folders under `$TestDrive`)

**Interfaces:**
- Produces (exported functions):
  - `Sync-GameCopy -GogDir <string> -CopyDir <string>` → `string[]` of relative paths copied (forward slashes). Copies a file when it is missing in the copy or GOG's `LastWriteTimeUtc` is newer; skips the top-level names in Global Constraints. Creates folders as needed; preserves timestamps.
  - `Install-PatchIntoCopy -GogDir <string> -CopyDir <string> -SourceDll <string> [-OriginalWingHash <string>]` → nothing. Throws `"GOG's wing32.dll is not the original WinG (sha256 <hash>); restore it with tools/install.ps1 -Uninstall first."` when the hash differs. Otherwise copies GOG `wing32.dll` → copy `wing32_orig.dll` and `SourceDll` → copy `wing32.dll`.
  - `Invoke-WithGameRegistry -CopyDir <string> -ScriptBlock <scriptblock> [-Key <string>]` → the script block's output. Default `-Key 'Software\Mindscape\WarHammerFB'` (relative to HKCU). Saves each subkey's default value (or "absent"), sets them to the copy's folders, runs the block, and in `finally` restores or deletes each, then deletes the keys on the path that the call created (deepest first; stop at the first that cannot be deleted).
  - `Remove-GameFonts -CopyDir <string> [-Remover <scriptblock>]` → `int` registrations removed. For each `*.FON` under the copy (recursive, case-insensitive), call the remover with the full path until it returns false, at most 64 times. The default remover calls gdi32 `RemoveFontResourceW` (via `Add-Type`).

- [ ] **Step 1: Write the failing tests**

```powershell
Describe 'Sync-GameCopy' {
    It 'copies a new game and skips the patch files and logs' {
        # GOG: WHSHR.EXE, FILE\a.dat, wing32.dll, wing32_orig.dll, horned-rat.ini, horned-rat.log
        (Sync-GameCopy -GogDir $gog -CopyDir $copy | Sort-Object) | Should -Be @('FILE/a.dat', 'WHSHR.EXE')
    }
    It 'copies nothing the second time' { ...; Sync-GameCopy ... | Should -BeNullOrEmpty }
    It 'a file the game changed in the copy is kept' {
        # copy's SAVE\s1.sav newer than GOG's: content stays the copy's
    }
    It 'a newer GOG file is copied again' { ... }
    It 'the copy''s own ini is never overwritten' { ... }
}
Describe 'Install-PatchIntoCopy' {
    It 'puts the original WinG aside and the patch in place' {
        # GOG wing32.dll content 'original wing', -OriginalWingHash = its hash
        # copy\wing32_orig.dll == 'original wing'; copy\wing32.dll == SourceDll content
    }
    It 'a patched GOG install is refused' {
        { Install-PatchIntoCopy ... -OriginalWingHash ('0' * 64) } | Should -Throw '*not the original WinG*'
    }
}
Describe 'Invoke-WithGameRegistry' {
    # -Key "Software\HornedRatTest\$([guid]::NewGuid())\WarHammFB"; AfterEach removes HKCU:\Software\HornedRatTest
    It 'points the path subkeys at the copy during the run' {
        # inside the block: (Get-ItemProperty "HKCU:\$key\SaveDir").'(default)' | Should -Be (Join-Path $copy 'SAVE')
        # and InstallDir is the copy itself
    }
    It 'the registry is restored when the run throws' {
        # pre-set SaveDir to 'C:\old'; block throws; afterwards SaveDir is 'C:\old' and LocalDir absent
    }
    It 'keys the run created are removed, older ones stay' {
        # pre-create HKCU:\Software\HornedRatTest\<guid> only; afterwards <guid> exists, <guid>\WarHammFB does not
    }
}
Describe 'Remove-GameFonts' {
    It 'removes every registration of every font' {
        # copy has A.FON and sub\b.fon; remover returns true twice per path then false → 4
    }
}
```

The `...` bodies are the fixture lines the comment above each one names; every `It` must assert.

- [ ] **Step 2: Run to verify they fail**

Run: `Invoke-Pester -Path tests/tools/GameCopy.Tests.ps1 -Output Detailed`
Expected: FAIL (module not found).

- [ ] **Step 3: Implement `tools/GameCopy.psm1`** with the signatures above. Registry access through the `HKCU:` provider (`New-Item`, `Set-Item` for the default value, `Get-Item`/`GetValue('')`, `Remove-Item`).

- [ ] **Step 4: Run to verify they pass**

Run: `Invoke-Pester -Path tests/tools -Output Detailed`
Expected: all pass, including the existing install tests; no `HKCU:\Software\HornedRatTest` left behind.

- [ ] **Step 5: Commit** — `feat(tools): GameCopy module: mirror, install, registry, fonts`

---

### Task 2: `tools/run-game.ps1` and the docs

**Files:**
- Create: `tools/run-game.ps1`
- Test: `tests/tools/run-game.Tests.ps1`
- Modify: `docs/smoke-test.md`, `README.md` (wherever a developer is told to install a build into the GOG folder)

**Interfaces:**
- Consumes: the four functions of Task 1.
- Produces: `tools/run-game.ps1 -GogDir <WARFB or its parent> [-SourceDll <path>] [-GameArgs <string[]>] [-CopyDir <path>] [-NoStart]`. Defaults: `-SourceDll` = `<repo>/build/x86-release/bin/wing32.dll`, `-CopyDir` = `<repo>/build/game`. Accepts the game folder or its `WARFB` subfolder, as `install.ps1` does. `-NoStart` stops after mirror + install (for tests and for preparing the copy). Otherwise: start `WHSHR.EXE` from the copy inside `Invoke-WithGameRegistry`, wait for it, and call `Remove-GameFonts` in a `finally`. Prints one line per step: files copied, patch installed (with the DLL's sha256 first 12 hex), exit code, fonts released.

- [ ] **Step 1: Write the failing test**

```powershell
It 'prepares a copy without starting the game' {
    & $RunGame -GogDir $fakeGameRoot -SourceDll $proxy -CopyDir $copy -NoStart
    Test-Path (Join-Path $copy 'WHSHR.EXE') | Should -BeTrue
    Get-Content (Join-Path $copy 'wing32.dll') -Raw | Should -Be 'proxy wing'
    Get-Content (Join-Path $copy 'wing32_orig.dll') -Raw | Should -Be 'original wing'
}
It 'refuses a missing source DLL before touching anything' {
    { & $RunGame -GogDir $fakeGameRoot -SourceDll 'nope.dll' -CopyDir $copy -NoStart } | Should -Throw
    Test-Path $copy | Should -BeFalse
}
```

The fake game's `wing32.dll` hash is not the real original's: give the script an `-OriginalWingHash` parameter (default: the Global Constraints value) and pass the fake's hash in tests.

- [ ] **Step 2: Run to verify it fails** — `Invoke-Pester -Path tests/tools/run-game.Tests.ps1 -Output Detailed` → FAIL (script missing).

- [ ] **Step 3: Implement `tools/run-game.ps1`.**

- [ ] **Step 4: Run all tool tests** — `Invoke-Pester -Path tests/tools -Output Detailed` → all pass.

- [ ] **Step 5: Docs.** `docs/smoke-test.md`: the install step becomes `./tools/run-game.ps1 -GogDir '<GOG game folder>'` and a note that the copy's `horned-rat.ini` and `horned-rat.log` are in `build/game/`. `README.md`: a short "Testing a build" paragraph with the same command; `install.ps1` stays described as the installer for players.

- [ ] **Step 6: Commit** — `feat(tools): run-game.ps1 plays the patch from its own game copy`

- [ ] **Step 7 (controller, with the user's OK): migration.** Move GOG's `horned-rat.ini` into `build/game/`, move GOG's `horned-rat.log` and any `screenshots/` aside, run `tools/install.ps1 -Uninstall` on the GOG install, check GOG's `wing32.dll` hash equals the original, then run `run-game.ps1` once with the user.
