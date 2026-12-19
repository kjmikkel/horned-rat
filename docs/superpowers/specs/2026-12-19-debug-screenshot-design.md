# Debug screenshot hotkey — design

_2026-12-19. Small change; approved in chat._

## Why

In-game checks are the slowest step of every stage: Claude only learns what the game showed
through the user's description. With a hotkey that saves the picture and the camera state to
files Claude can open, the user's part of a check shrinks to "press F11 when it matters".

## Goals

- One key press saves two PNGs and one log line:
  - **window**: the presenter's back buffer just before `present`, exactly what the user sees
    (scaling, B1's sharp 3D view, the cursor sprite);
  - **game**: the game's own frame as captured (`capture.pixels()`, the 1× content);
  - **log line**: both file names, the client size, the render factor and, while a battle view
    is known, the camera: zoom value `Z` (`W+0x32730`), zoom `min`/`max`, height `hmin`/`hmax`.
- The key is `[debug] screenshot_key`: `F1`..`F12`, or `none`. Default `F11`.
- The game never sees the key (it is not forwarded).

## Non-goals

- No video, no automatic shots, no in-game indicator.
- No shot while the proxy is disabled or the presenter is not running.

## Anti-goals

- A shot must never stall or crash the game: failures are one log line, and reading the
  camera is guarded (SEH) because the battle may be torn down at the same moment.

## Constraints

- F12 is avoided (Windows reserves it for debugger breaks); PrtScn is avoided (Windows 11
  gives it to the Snipping Tool and the app gets no key-down).
- Files go to `<WARFB>\screenshots\` (created on demand), named
  `hr-YYYYMMDD-HHMMSS-NNN-window.png` / `-game.png`; `NNN` counts shots in this run, so two
  shots in one second never collide.
- Red/green TDD for every behaviour; CI stays green.

## Approaches

- **A. Windows Imaging Component (WIC) PNG encoder — chosen.** Built into Windows, compressed
  output, no new dependency, about 30 lines in `platform`. Tested on Windows CI.
- B. Own minimal PNG writer in `core` (stored deflate). Portable and testable on Linux, but
  ~4 MB per uncompressed shot and more code to own.
- C. BMP. Trivial, but Claude cannot view BMP files; ruled out.

## Decided

- `core`: the `screenshot_key` config entry (parse, default, invalid → warning, `none`); a
  key-name → virtual-key mapping; the file-name builder; the log-line formatter.
- `platform`: `write_png(path, bgra, size)` with WIC.
- `wing32`: `Input::on_key` swallows the configured key's `WM_KEYDOWN` (not auto-repeat) and
  `WM_KEYUP`, and sets a request flag; the frame lambda in `a2.cpp` takes the shot after
  drawing and before `present`, using `D3DPresenter::read_back()` and `capture.pixels()`.
- The camera is read on the presenter thread from a battle-window data pointer that
  `battle_view` publishes atomically (set while a `Map3DClass` view is known, cleared when it
  is destroyed). `GamefLayout` gains `w_zoom` (`0x32730`).
- The default ini (the commented first-run file) and `docs/smoke-test.md` describe the key;
  `README.md` lists no ini keys, so it stays as it is.

## Left to the builder

- Exact log wording (keep it in the style of the `b2:` lines, prefix `shot:`).
- Whether the PNG write runs on the presenter thread or a worker; a frame drop on a key
  press is acceptable.
