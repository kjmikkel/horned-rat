# The patch's own game copy — design

_2026-12-19. Small change; approach chosen in chat. The decomp side is
`Decompilation/docs/superpowers/specs/2026-12-19-pinned-patch-design.md`._

## Why

Until now every patch build was installed into the GOG install. That folder is also the
decompilation's reference: `hr build` mirrors it into `build/game` (the rebuilt game) and
`build/game-original` (the comparison baseline). So the decomp's runs used whatever patch build
was installed last, and with defaults that differ between the two folders (zoom-out and the sharp
3D view switch on only on the original GAMEF.DLL). The GOG install must stay the untouched
reference, and the patch must be tested somewhere of its own.

## Goals

- `tools/run-game.ps1` plays the game from `Patch/build/game/`, a copy of the GOG install with the
  latest patch build in it. One command: mirror, install, run, clean up.
- The GOG install is never written by Patch tooling during development.
- The registry and fonts are as they were before the run, also when the game crashes or is
  killed.

## Non-goals

- `tools/install.ps1` stays as it is: it is the end-user installer for a real game folder.
- No launch check or log summary (the decomp's `hr` has those for its own runs).

## Constraints (from how the game runs; `hr` does the same)

- The game finds its folders through `HKCU\Software\Mindscape\WarHammerFB`: the default values
  of the subkeys `InstallDir` (the folder), `LocalDir` (`FILE`), `RemoteDir` (`REMOTE`),
  `SaveDir` (`SAVE`), `UpdateDir` (`Update`). For a run they point at the copy; afterwards each
  is restored, or deleted if it did not exist, and keys the run created are deleted.
- The game registers its `.FON` files with `AddFontResource` and, when killed, never removes them.
  After the run each `.FON` in the copy is removed with `RemoveFontResource` until that fails
  (at most 64 times).
- Never commit game files; `build/` is already ignored.

## Approaches

- **A. The Patch's own launcher — chosen.** Keeps the Patch usable without the decomp repo; costs
  about 60 lines of PowerShell that mirror what `hr` does in Python.
- B. A third run folder in `hr`. No duplication, but Patch development would depend on the decomp
  repo and its Python setup.

## Decided

- `tools/run-game.ps1 -GogDir <WARFB> [-SourceDll <dll>] [-GameArgs ...]`. `-SourceDll` defaults to
  `build/x86-release/bin/wing32.dll`. The copy is `build/game/`.
- **Mirror:** copy each GOG file that is missing in the copy or newer in GOG; skip `wing32.dll`,
  `wing32_orig.dll` and `horned-rat.*` at the top level. Files the game wrote in the copy (saves,
  the log, screenshots) are never overwritten by older GOG files.
- **Install:** GOG's `wing32.dll` becomes the copy's `wing32_orig.dll` (refused, with a message,
  if GOG's `wing32.dll` is not the original WinG hash `install.ps1` already knows); the source DLL
  becomes `wing32.dll`. The copy's `horned-rat.ini` is the user's and is never overwritten.
- **Run:** registry redirected, `WHSHR.EXE` started from the copy and waited for; registry and
  fonts restored in a `finally`.
- **Migration, once, by hand with the user's OK:** move `horned-rat.ini` into the copy, move
  GOG's `horned-rat.log`/`screenshots` aside, then `install.ps1 -Uninstall` on the GOG install.
- Docs: `docs/smoke-test.md` and `README.md` say to test with `run-game.ps1`, not by installing
  into GOG.
- Tests: Pester (`tests/tools/run-game.Tests.ps1`, run by CI) for the mirror rules, the install
  step and the registry save/restore. The registry tests use a throwaway key under
  `HKCU\Software\HornedRatTest\...`; the script takes the key as a parameter for that.

## Left to the builder

- How to structure the script so the pieces are testable (functions dot-sourced by the tests, or
  a small module).
