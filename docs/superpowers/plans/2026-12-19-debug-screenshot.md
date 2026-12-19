# Debug Screenshot Hotkey Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One key press (default F11) saves the presented window and the game's own frame as PNGs and logs the camera state, so Claude can see in-game results without the user describing them.

**Architecture:** Pure logic (ini key, key-event decision, file names, log line) in `core`, tested on Windows and Linux. A WIC PNG writer in `platform`. `wing32/a2.cpp` swallows the key on the presenter thread and takes the shot inside the frame lambda before `present`; the camera is read from a battle-window data pointer that `battle_view` publishes.

**Tech Stack:** C++20, CMake/Ninja, MSVC x86, Catch2, Direct3D 11, Windows Imaging Component.

**Spec:** `docs/superpowers/specs/2026-12-19-debug-screenshot-design.md`

## Global Constraints

- Key setting: `[debug] screenshot_key`, values `F1`..`F12` (case-insensitive) or `none`; default `F11`.
- Files: `<WARFB>\screenshots\hr-YYYYMMDD-HHMMSS-NNN-window.png` and `...-game.png`; `NNN` is the 1-based shot count of this run, three digits.
- The configured key is never forwarded to the game (down, repeat and up).
- A failed shot is one log line and nothing else: no crash, no stall beyond the frame it runs in.
- Camera reads are SEH-guarded.
- Red/green TDD; CI (Windows + Linux core) stays green. Build with `. ./tools/vsenv.ps1; cmake --build --preset x86-release; ctest --preset x86-release`.

## Review Focus

- Holding F11 down (auto-repeat) must take exactly one shot. → Task 2 test `a held key takes one shot`.
- `screenshot_key = none` must forward F11 to the game as before. → Task 2 test `with no key nothing is swallowed`.
- A shot outside a battle (menus, the book screen) must still save both images and log `camera none`. → Task 2 test `a line without a camera says camera none`.
- The `screenshots` folder not existing yet, or not writable. → Task 3 test `writing into a missing folder fails with a message`; Task 4 creates the folder first.
- The game's frame is `0x00RRGGBB` (alpha byte 0): the PNG must come out opaque, not transparent. → Task 3 test `pixels with alpha 0 are written opaque`.

---

### Task 1: The `screenshot_key` setting

**Files:**
- Modify: `src/core/config.h` (field), `src/core/config.cpp` (`kFields` entry and the `[debug]` block of `default_config_ini()`)
- Test: `tests/core/config_test.cpp`

**Interfaces:**
- Produces: `int Config::screenshot_key` — a Windows virtual-key code, `0x70` (F1) .. `0x7B` (F12), or `0` for none. Default `0x7A` (F11). `core` must not include `<windows.h>`: use the numbers.

- [ ] **Step 1: Write the failing tests**

```cpp
TEST_CASE("screenshot_key is F11 by default", "[config]") {
    CHECK(load_config("").config.screenshot_key == 0x7A);
}
TEST_CASE("screenshot_key reads F1 to F12 and none", "[config]") {
    CHECK(load_config("[debug]\nscreenshot_key = F1\n").config.screenshot_key == 0x70);
    CHECK(load_config("[debug]\nscreenshot_key = f12\n").config.screenshot_key == 0x7B);
    CHECK(load_config("[debug]\nscreenshot_key = none\n").config.screenshot_key == 0);
    CHECK(load_config("[debug]\nscreenshot_key = F9\n").warnings.empty());
}
TEST_CASE("an invalid screenshot_key warns and stays F11", "[config]") {
    for (const char* bad : {"F0", "F13", "F", "PrtScn", "11", "", "F1x"}) {
        const auto r = load_config(std::string("[debug]\nscreenshot_key = ") + bad + "\n");
        CHECK(r.config.screenshot_key == 0x7A);
        CHECK(r.warnings.size() == 1);
    }
}
```

Also extend the existing all-keys test (around line 22) with `screenshot_key = F2` and `CHECK(r.config.screenshot_key == 0x71);`.

- [ ] **Step 2: Run to verify they fail**

Run: `ctest --preset x86-release -R config`
Expected: FAIL (no member `screenshot_key`).

- [ ] **Step 3: Implement**

Add the field after `message_census`, a `"debug.screenshot_key"` entry in `kFields`, and this line at the end of the default ini's `[debug]` block:
`screenshot_key = F11       ; saves the window and the game frame as PNGs: F1..F12 | none`

- [ ] **Step 4: Run to verify they pass**

Run: `ctest --preset x86-release -R config`
Expected: PASS, including the existing default-ini test.

- [ ] **Step 5: Commit** — `feat(config): [debug] screenshot_key`

---

### Task 2: `core::screenshot` — key decision, names, log line

**Files:**
- Create: `src/core/screenshot.h`, `src/core/screenshot.cpp` (add to `src/core/CMakeLists.txt`)
- Test: `tests/core/screenshot_test.cpp` (add to `tests/core/CMakeLists.txt`)

**Interfaces:**
- Consumes: `Config::screenshot_key` (Task 1); `core::Size` from `core/geometry.h`.
- Produces:

```cpp
namespace hr::core {
enum class ShotKey { Pass, Swallow, Take };
// msg: WM_KEYDOWN 0x100, WM_KEYUP 0x101, WM_SYSKEYDOWN 0x104, WM_SYSKEYUP 0x105.
// Take on the first key-down (lparam bit 30 clear); Swallow on repeats and key-ups of `key`;
// Pass for everything else and whenever key == 0.
ShotKey screenshot_key_event(unsigned msg, std::uintptr_t wparam, std::intptr_t lparam, int key);

struct ShotTime { int year, month, day, hour, minute, second; };
// "hr-20261219-143005-007-window.png"
std::string shot_name(const ShotTime& t, int count, std::string_view kind);

struct CameraState { float z, min, max, hmin, hmax; };
struct ShotInfo {
    std::string window_file, game_file;
    Size client, game;
    int render_factor;
    std::optional<CameraState> camera;
};
std::string shot_line(const ShotInfo& info);
}
```

- [ ] **Step 1: Write the failing tests**

```cpp
TEST_CASE("the first key-down takes a shot", "[screenshot]") {
    CHECK(screenshot_key_event(0x100, 0x7A, 0x00570001, 0x7A) == ShotKey::Take);
}
TEST_CASE("a held key takes one shot", "[screenshot]") {
    CHECK(screenshot_key_event(0x100, 0x7A, 0x40570001, 0x7A) == ShotKey::Swallow);
    CHECK(screenshot_key_event(0x101, 0x7A, 0xC0570001, 0x7A) == ShotKey::Swallow);
}
TEST_CASE("F10 arrives as a system key and works too", "[screenshot]") {
    CHECK(screenshot_key_event(0x104, 0x79, 0x00440001, 0x79) == ShotKey::Take);
    CHECK(screenshot_key_event(0x105, 0x79, 0xC0440001, 0x79) == ShotKey::Swallow);
}
TEST_CASE("other keys and characters pass", "[screenshot]") {
    CHECK(screenshot_key_event(0x100, 0x7B, 0, 0x7A) == ShotKey::Pass);
    CHECK(screenshot_key_event(0x102, 0x7A, 0, 0x7A) == ShotKey::Pass); // WM_CHAR
}
TEST_CASE("with no key nothing is swallowed", "[screenshot]") {
    CHECK(screenshot_key_event(0x100, 0x7A, 0, 0) == ShotKey::Pass);
}
TEST_CASE("shot names sort by time and never collide", "[screenshot]") {
    CHECK(shot_name({2026, 12, 19, 14, 30, 5}, 7, "window") == "hr-20261219-143005-007-window.png");
    CHECK(shot_name({2026, 1, 2, 3, 4, 5}, 1, "game") == "hr-20260102-030405-001-game.png");
}
TEST_CASE("a line with a camera names files, sizes and camera", "[screenshot]") {
    ShotInfo i{"a-window.png", "a-game.png", {1280, 960}, {640, 480}, 2,
               CameraState{50.0f, 5.0f, 106.08f, 2.0f, 90.5f}};
    CHECK(shot_line(i) == "shot: a-window.png, a-game.png; client 1280x960, game 640x480, "
                          "render x2; camera Z 50.00 (min 5.00, max 106.08), height 2.00..90.50");
}
TEST_CASE("a line without a camera says camera none", "[screenshot]") {
    ShotInfo i{"a-window.png", "a-game.png", {1280, 960}, {640, 480}, 1, std::nullopt};
    CHECK(shot_line(i) == "shot: a-window.png, a-game.png; client 1280x960, game 640x480, "
                          "render x1; camera none");
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `cmake --build --preset x86-release; ctest --preset x86-release -R screenshot`
Expected: build fails (no `core/screenshot.h`).

- [ ] **Step 3: Implement** `src/core/screenshot.{h,cpp}` with the signatures above. Floats print with two decimals (`%.2f`).

- [ ] **Step 4: Run to verify they pass**

Run: `ctest --preset x86-release -R screenshot`
Expected: PASS.

- [ ] **Step 5: Commit** — `feat(core): screenshot key decision, file names and log line`

---

### Task 3: `platform::write_png` with WIC

**Files:**
- Create: `src/platform/png_writer.h`, `src/platform/png_writer.cpp` (add to `src/platform/CMakeLists.txt`; link `windowscodecs` and `ole32`)
- Test: `tests/platform/png_writer_test.cpp` (add to `tests/platform/CMakeLists.txt`)

**Interfaces:**
- Produces: `bool hr::platform::write_png(const std::filesystem::path& path, const std::uint32_t* bgra, core::Size size, std::string& error);` — pixels are `0x??RRGGBB`, rows top-down, `size.width` per row; the alpha byte is ignored and the PNG is opaque 24-bit. Works on any thread: it calls `CoInitializeEx(nullptr, COINIT_MULTITHREADED)` and balances it with `CoUninitialize` only when that call succeeded (`S_OK`/`S_FALSE`); `RPC_E_CHANGED_MODE` means COM is already up, carry on. On failure `error` names the step and the HRESULT in hex.

- [ ] **Step 1: Write the failing tests** (decode with WIC in the test to read the pixels back; a small helper in the test file)

```cpp
TEST_CASE("a written png reads back with the same pixels", "[png]") {
    const std::uint32_t px[6] = {0x00FF0000, 0x0000FF00, 0x000000FF,
                                 0x00FFFFFF, 0x00000000, 0x00123456};
    const auto path = temp_dir() / "rgb.png";
    std::string error;
    REQUIRE(write_png(path, px, {3, 2}, error));
    const auto back = read_png_bgra(path); // test helper: {size, std::vector<uint32_t> 0xAARRGGBB}
    CHECK(back.size == core::Size{3, 2});
    for (int i = 0; i < 6; ++i) CHECK((back.pixels[i] & 0x00FFFFFF) == px[i]);
}
TEST_CASE("pixels with alpha 0 are written opaque", "[png]") {
    // read back as 32bppBGRA: every alpha byte is 0xFF
}
TEST_CASE("writing into a missing folder fails with a message", "[png]") {
    std::string error;
    const std::uint32_t px = 0;
    CHECK_FALSE(write_png(temp_dir() / "no-such-dir" / "x.png", &px, {1, 1}, error));
    CHECK_FALSE(error.empty());
}
```

Use the temp-folder helper the other platform tests use (`tests/platform/test_paths.h`), or add one there.

- [ ] **Step 2: Run to verify they fail**

Run: `cmake --build --preset x86-release; ctest --preset x86-release -R png`
Expected: build fails (no `platform/png_writer.h`).

- [ ] **Step 3: Implement** with `IWICImagingFactory` → `IWICStream::InitializeFromFilename` → PNG `IWICBitmapEncoder` → frame with `GUID_WICPixelFormat24bppBGR`; convert the rows to 24-bit BGR yourself before `WritePixels`.

- [ ] **Step 4: Run to verify they pass**

Run: `ctest --preset x86-release -R png`
Expected: PASS.

- [ ] **Step 5: Commit** — `feat(platform): write_png with the Windows Imaging Component`

---

### Task 4: Wire the hotkey into the presenter

**Files:**
- Modify: `src/core/gamef_layout.h` / `.cpp` (`w_zoom = 0x32730`), `tests/core/gamef_layout_test.cpp`
- Modify: `src/wing32/battle_view.h` / `.cpp` (publish the data pointer)
- Modify: `src/wing32/a2.cpp` (`Input::on_key`, the frame lambda)
- Modify: `docs/smoke-test.md` (a "Debug screenshot" section)

**Interfaces:**
- Consumes: Tasks 1–3; `D3DPresenter::read_back()` (back buffer as `std::vector<std::uint32_t>`, client size); `capture.pixels()` / `capture.size()`; `module_dir()` in `wing32/runtime.cpp` (expose it in `runtime.h` if it is not already); `platform::log`; `seh(...)` from `wing32/seh.h`.
- Produces: `std::uintptr_t battle_view::data()` — the current `Map3DClass` window's data block (`GetWindowLongA(view, 4)`), or 0 when no view is known. Stored in a `std::atomic<std::uintptr_t>`: set where `battle_view` learns the block, cleared when that view is destroyed. Safe to call from any thread; the memory behind it is not, hence SEH.

- [ ] **Step 1: Write the failing test** — in `gamef_layout_test.cpp`, `CHECK(layout.w_zoom == 0x32730);` beside the existing `w_zoom_max` check.

- [ ] **Step 2: Run to verify it fails**

Run: `cmake --build --preset x86-release`
Expected: build fails (no member `w_zoom`).

- [ ] **Step 3: Add `w_zoom`**, then `battle_view::data()`.

- [ ] **Step 4: Wire `a2.cpp`.**
  - `Input::on_key`: call `core::screenshot_key_event(msg, wparam, lparam, config.screenshot_key)` first. `Take` sets an atomic request flag and returns; `Swallow` returns; `Pass` falls through to the existing forwarding.
  - Frame lambda, after the cursor sprite is drawn and before `d3d->present`: if the flag is set, clear it and take the shot:
    1. `GetLocalTime` → `core::ShotTime`; bump a run-wide shot counter.
    2. `create_directories(module_dir() / "screenshots")`.
    3. `write_png` the `read_back()` pixels (client size) as `window`, and `capture.pixels()` (`capture.size()`) as `game`.
    4. Camera: if `battle_view::data()` is non-zero, read `w_zoom`, `w_zoom_min`, `w_zoom_max`, `w_height_min`, `w_height_max` under `seh`; on exception or zero pointer, `std::nullopt`.
    5. Log `core::shot_line(...)`; on any write failure log `shot: failed, <error>` instead.
  - Log once at presenter start: `presenter: screenshot key F11` (or `none`).

- [ ] **Step 5: Run the whole suite**

Run: `cmake --build --preset x86-release; ctest --preset x86-release`
Expected: all pass (the real-WinG export test stays skipped).

- [ ] **Step 6: Write the smoke-test section** in `docs/smoke-test.md`, in the style of the B sections: one `- [ ]` item each for: F11 in the menus (two PNGs, `camera none`); F11 in a battle (camera values); holding F11 (one shot); `screenshot_key = none` (F11 reaches the game, no `shot:` line).

- [ ] **Step 7: Commit** — `feat(wing32): F11 saves the window and the game frame, with the camera`

- [ ] **Step 8: In game** (orchestrator, with the user): build, `tools/install.ps1`, press F11 in a menu and in a battle; Claude opens both PNGs and reads the `shot:` lines.
