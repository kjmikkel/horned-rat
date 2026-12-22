# Issue #9: first-chance access violations in USER32 on the presenter thread

Investigated 2026-12-21. **Cause: ours.** The presenter thread read the class cursor of a game
window (`GetClassLongPtrA(GCLP_HCURSOR)`) while the game thread could be destroying that window.
USER32 reads class data from the desktop heap without a lock, faults when the class is gone,
handles its own fault and returns 0. Fixed by reading the class cursor on the game thread.

## 1. Evidence

Samples from `horned-rat.log` files in the decompilation checkout's `build/` (three Windows
builds of USER32, so three offsets for the same instruction):

| Log | Fault | Thread |
| --- | --- | --- |
| `smoke-7` (2026-11-23), 5 in 270 s (the log stops at 5) | `reading 0x00000000 at USER32.dll+0x26E2F` | 2nd thread |
| `game/horned-rat.prev.log` (2026-12-19), 3 in 222 s | `reading 0x00000000 at USER32.dll+0x2739F` | 2nd thread |
| `game/horned-rat.log` (2026-12-19) | `reading 0x00000000 at USER32.dll+0x2739F` | 2nd thread |

- **Thread.** The faulting thread id is the GAMEF "Thread attaching(2)" logged 1 ms after
  `presenter: starting`, that is the thread `std::thread(presenter_main)` starts.
- **Symbols** (Microsoft public `wuser32.pdb` and `dxgi.pdb` for the current SysWOW64 builds):
  `USER32+0x2739F` is `_GetClassData+0x6F`, called from `_GetClassLong+0x54` (`+0x40E6F`), called
  from `GetClassLongA+0x2B` (`+0xD08BB`); `+0x3D480` is `_except_handler4`, the SEH handler of
  `GetClassLongA`'s `__try`. The `dxgi.dll` values deeper down are stale (`SPresentArgsCore`,
  from the last `Present`). The `WING32.dll+0x47630` / `+0x47679` values fall mid-instruction, so
  they are not return addresses either: the access-violation log's stack is a heuristic scan for
  values that point into modules.
- **The instruction.** `_GetClassData` looks the index up in two byte tables (field size, field
  offset). `GCL_HCURSOR` (-12) has size 0 there, so it takes the 2-byte path at offset 0:
  `movzx eax, word ptr [eax+ebx]` with `ebx` = the class pointer that `_GetClassLong` took from
  the window. In the game that pointer was already cleared (`reading 0x00000000`); in the
  reproduction below it still pointed at freed memory. Either way the class is gone mid-read.
  The issue's first sample, `USER32.dll+0x263FC`, came from an older USER32 build that was not
  symbolized.
- **The caller.** Of the modules on the presenter thread, only `wing32.dll` imports
  `GetClassLongA` statically (`dxgi`, `d3d11`, `d3d10warp`, `gdi32full` and NVIDIA's 32-bit
  `nvwgf2um` do not). Its single call site was `on_set_cursor_done` in `src/wing32/a2.cpp`, the completion of
  the `WM_SETCURSOR` the presenter forwards before each mouse message (A2.3).
- **Timing.** In the 2026-12-19 log the fault comes 1 ms after the game created a new
  `TroopWindow` and its buttons: a click had closed the old screen. The presenter sends
  `WM_SETCURSOR`, then posts the click. The game answers `WM_SETCURSOR`, then handles the click
  and destroys the window, while the presenter wakes for the completion and reads the class.

## 2. Reproduction outside the game

A scratch program (not committed) with one thread creating and destroying a `Button` child in a
loop and another calling `GetClassLongPtrA(button, GCL_HCURSOR)`:

- 3 first-chance access violations in ~800 M calls, all at `USER32+0x2739F`, the same instruction
  as in the game.
- With `IsWindow` checked first: still 7, at the same place. A check before the read cannot close
  the race.
- A window destroyed and *freed* before the read is harmless: `GetClassLongA` fails cleanly
  (`ERROR_INVALID_WINDOW_HANDLE`, no fault). Only a read that overlaps the destruction faults.

`GetClassNameA` reads the class the same way (client side, from the window's class pointer), so
the class name in the `diag: cursor` line had the same race.

## 3. Fix

The thread that owns a window cannot race its own `DestroyWindow`, so the class is now read
there:

- `platform::send_set_cursor` no longer sends `WM_SETCURSOR` to the child itself. It sends a
  registered message (`set_cursor_message()`) to `Glue` with `SendNotifyMessageA`, so the
  presenter still never waits on the game thread, and a sent message still comes before the
  posted mouse message.
- The `Glue` subclass passes it to `platform::answer_set_cursor`, which sends `WM_SETCURSOR` to
  the child and then reads its class cursor, both on the game thread. `take_set_cursor` chooses
  the cursor there (`core::cursor_after_set_cursor`) and logs its class name.
- A child of another thread (not seen in the game) still gets `WM_SETCURSOR`, asynchronously, and
  no class cursor is read for it.

Tests: `tests/platform/child_input_test.cpp`, including the issue's scenario across two threads
(the game thread closes the screen on the click that follows `WM_SETCURSOR`).

In the game (2026-12-21, release build, `WM_MOUSEMOVE` posted to the presenter window): with a
temporary log line, every answer ran on the game thread and read the class cursor of the child
under the point (`BitmapScrn`, `ATGMovie`). No access violation in two runs (8.5 and 1 minutes).
The original fault was rare and needed a click that closes a screen, so short runs alone do not
prove it gone; the reproduction in §2 and the design do.

## 4. Effect before the fix

None visible: `GetClassLongA` returned 0 and `cursor_after_set_cursor` kept the current cursor.
But each fault used one of the access-violation log's 5 entries, which could hide a real crash.
