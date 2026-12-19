# Stage B2.1 Zoom-Out Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The battle camera can pull back up to `zoom_out` (default 3) times vanilla's furthest view, with vanilla's zoom and panning feel at vanilla distances.

**Architecture:**
- The `GAMEF.DLL` hash gate and the `Map3DClass` tracking move out of `rl_shadow` into a new `battle_view` unit. B1 (`rl_shadow`) and B2 (`zoom`) both hang off it.
- On the first 3D blit of each `Map3DClass` window, `zoom` reads the camera limits, checks them with `core::plausible`, writes `core::scaled(limits, F)` and posts `0x400`/wParam 3 to the window, so the game recomputes its far clip.
- Every decision that can be made without the game lives in `core` and is unit-tested on Windows and Linux CI. The memory access and messages live in `wing32` and are checked in game.

**Tech Stack:** C++20, MSVC x86, CMake presets, Catch2.

**Spec:** `docs/superpowers/specs/2026-10-12-stage-b2-zoom-out-design.md`. The B1 context is in `docs/superpowers/specs/2026-10-07-stage-b-battle-view-design.md`.

**Deviations from the spec (decided while planning):**
- **The log uses `->`, not `→`.** Every other log line is ASCII.
- **Two small pure helpers were added to `core`, so the gate logic is unit-tested:**
  - `core::ViewOnce`, the once-per-window rule;
  - `core::battle_view_wanted`, the "active when" rule from spec §4.1.

## Global Constraints

- Layering is `wing32 → platform → core`. `core` has no Windows headers and builds on Linux CI (g++ and clang++).
- Red/green TDD for everything testable outside the game.
- Never commit game binaries, logs, captures, dumps or decompiled code. Game knowledge goes in `Documentation\`, outside the repo.
- Format with clang-format 19.1.7: `clang-format --dry-run --Werror $(git ls-files '*.cpp' '*.h')`.
- Build and test on Windows (PowerShell): `. ./tools/vsenv.ps1; cmake --build --preset x86-debug; ctest --preset x86-debug`, and the same with `x86-release`.
- Only the GOG `GAMEF.DLL` (SHA-256 `e8afe836…2d6`) is supported. Any other build: battle view off, logged once.
- **Spec §5:** `zoom_out` takes any number from 1 to 3, decimals allowed; the default is 3. Invalid values warn and use the default.
- **Spec §3, scaled by F:** `max`, `hmax`, `step`, `scale` and `smax`. **Left unchanged:** `min`, `hmin` and `Z`.
- Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **A second battle in the same session**, possibly reusing the old window's HWND value: it must be multiplied exactly once. `ViewOnce` tests in Task 2 cover this.
2. **`zoom_out = 1`:** nothing is written and there are no `b2:` lines. With `render_scale = 1` as well, the battle view is off entirely and behaves exactly like B1's `render_scale = 1`. The `battle_view_wanted` tests in Task 2 cover this.
3. **Values typed into the ini the way people do:** `2,5` (comma), `3.0`, `1`, ` 3 `, `nan`, `inf`, `0.5`, `4`. Only the in-range numbers are accepted; the rest warn and give 3. Config tests in Task 1 cover this.
4. **A battle whose camera data is not what we saw** (zero, negative, NaN, inverted, huge): zoom-out stays off for that battle, and the values are logged. The `plausible` tests in Task 2 cover this.
5. **Low detail and the wide layout** (`WinGStretchBlt` instead of `WinGBitBlt`, and the layout switch re-posting `0x400/3`): the range must survive both. This can't be tested outside the game, so it's an in-game check in Task 5.

---

### Task 1: The `zoom_out` key

**Files:**
- Modify: `src/core/config.h` (`Config`), `src/core/config.cpp` (`kFields`, `default_config_ini`)
- Test: `tests/core/config_test.cpp`

**Interfaces:**
- Produces: `float Config::zoom_out = 3.0f;` (battle camera range factor, 1 = original, Stage B2).

- [ ] **Step 1: Write the failing tests** in `tests/core/config_test.cpp`:
  - In `"every key is read"`, add `zoom_out = 2.5\n` to `[display]` and `CHECK(r.config.zoom_out == 2.5f);`.
  - Add these new tests:

```cpp
TEST_CASE("zoom_out is 3 by default", "[config]") {
    CHECK(load_config("").config.zoom_out == 3.0f);
}

TEST_CASE("zoom_out reads numbers from 1 to 3, decimals allowed", "[config]") {
    CHECK(load_config("[display]\nzoom_out = 1\n").config.zoom_out == 1.0f);
    CHECK(load_config("[display]\nzoom_out = 1.5\n").config.zoom_out == 1.5f);
    CHECK(load_config("[display]\nzoom_out = 3.0\n").config.zoom_out == 3.0f);
    CHECK(load_config("[display]\nzoom_out = 2\n").warnings.empty());
}

TEST_CASE("an invalid zoom_out warns and stays 3", "[config]") {
    for (const char* bad : {"0.5", "0", "3.01", "4", "-2", "2,5", "far", "nan", "inf", "2x", ""}) {
        const auto r = load_config(std::string("[display]\nzoom_out = ") + bad + "\n");
        CHECK(r.config.zoom_out == 3.0f);
        REQUIRE(r.warnings.size() == 1);
        CHECK_THAT(r.warnings[0], StartsWith("display.zoom_out: invalid value"));
    }
}
```

  If the ini parser already rejects an empty value with its own warning, drop `""` from the list. Check `ini_test.cpp` before deciding.

- [ ] **Step 2: Run the tests and confirm they fail.**
  - Run: `cmake --build --preset x86-debug; ctest --preset x86-debug -R config`
  - Expected: a compile error, because there is no member `zoom_out`.

- [ ] **Step 3: Implement the key.**
  - In `config.cpp`, add a `std::optional<float> parse_float_in(std::string_view v, float low, float high)` next to `parse_int_in`.
  - Use `std::from_chars` with `std::chars_format::fixed`, which rejects exponents. The whole string must be consumed.
  - The value must lie in `[low, high]`. Write the check as `!(value >= low && value <= high)`, so it also rejects the `nan` and `inf` that `from_chars` accepts.
  - Add the `"display.zoom_out"` field after `display.render_scale`, using `parse_float_in(v, 1.0f, 3.0f)`.
  - Add this line to `default_config_ini()` after `render_scale`:

```
zoom_out     = 3           ; battle camera range: 1 (original) .. 3
```

- [ ] **Step 4: Run the tests and confirm they pass.**
  - Run: `ctest --preset x86-debug`
  - Expected: all tests pass, including `"the default file parses back to the defaults"`.

- [ ] **Step 5: Commit**: `feat(config): [display] zoom_out`.

---

### Task 2: `core::zoom_out` (camera limits, plausibility, scaling, gates)

**Files:**
- Create: `src/core/zoom_out.h`, `src/core/zoom_out.cpp`, `tests/core/zoom_out_test.cpp`
- Modify: `src/core/gamef_layout.h` / `.cpp` (camera offsets, layout message), `tests/core/gamef_layout_test.cpp`, `src/core/CMakeLists.txt`, `tests/core/CMakeLists.txt`

**Interfaces:**
- Consumes: `Config::zoom_out` and `Config::render_scale` (Task 1).
- Produces, in `namespace hr::core`:

```cpp
struct CameraLimits { float max, hmax, step, scale, smax, min, hmin; };
bool plausible(const CameraLimits&);
CameraLimits scaled(const CameraLimits&, float factor);
// "max 35.36, height 25, step 1, scale 0.006756, pan max 1, min 18.03, height min 12.75" (%g)
std::string describe(const CameraLimits&);
// "b2: zoom-out x3 (max 35.36->106.08, height 25->75)" (%g)
std::string zoom_line(const CameraLimits& before, const CameraLimits& after, float factor);
// Battle view needed at all (spec §4.1): render_scale != 1 || zoom_out > 1.
bool battle_view_wanted(const Config&);

// Once per window (spec §4.3). Windows are identified by their handle value.
class ViewOnce {
public:
    bool first(std::uintptr_t window); // true only on the first call per window
    void forget(std::uintptr_t window); // the window was destroyed
};
```

- Also produces these new `GamefLayout` members, all `std::uint32_t` with GOG values:

  | Member | Value |
  |---|---|
  | `w_zoom_max` | `0x327CC` |
  | `w_height_max` | `0x327C8` |
  | `w_zoom_step` | `0x327E8` |
  | `w_pan_scale` | `0x327E0` |
  | `w_pan_max` | `0x327DC` |
  | `w_zoom_min` | `0x327D4` |
  | `w_height_min` | `0x327D0` |
  | `relayout_message` | `0x400` |
  | `relayout_wparam` | `3` |

  The camera fields are floats.

- [ ] **Step 1: Write the failing tests.**
  - In `gamef_layout_test.cpp`, the GOG test checks `w_zoom_max == 0x327CC`, `w_height_max == 0x327C8`, `w_zoom_step == 0x327E8`, `w_pan_scale == 0x327E0`, `w_pan_max == 0x327DC`, `w_zoom_min == 0x327D4`, `w_height_min == 0x327D0`, `relayout_message == 0x400` and `relayout_wparam == 3`.
  - `zoom_out_test.cpp` uses the observed vanilla values `kVanilla{35.36f, 25.0f, 1.0f, 0.006756f, 1.0f, 18.03f, 12.75f}`. Use `Catch::Approx` or `WithinRel` for float comparisons.
  - `"vanilla camera values are plausible"`: `plausible(kVanilla)`, and also `plausible(scaled(kVanilla, 3))`.
  - `"each plausibility rule"`: start from `kVanilla` and change one field per case; each case must be `CHECK_FALSE`:
    - NaN in each of the seven fields;
    - +inf in `max`;
    - 0 in each of the seven fields;
    - −1 in `step`;
    - `min = max` (35.36);
    - `hmin = hmax` (25);
    - `max = 1000.5`;
    - `hmax = 1000.5`.
  - `"scaled multiplies the range and speed fields only"`: at factor 3, `max ≈ 106.08`, `hmax == 75`, `step == 3`, `scale ≈ 0.020268`, `smax == 3`; `min` and `hmin` are unchanged.
  - `"scaled keeps vanilla's zoom ratio and panning speed"`: for factors 1.5, 2 and 3:
    - `s.step / s.max ≈ v.step / v.max` (the ratio per zoom step at a given `Z`);
    - `s.scale / s.max ≈ v.scale / v.max` and `s.smax / s.max ≈ v.smax / v.max` (panning speed at a given `Z`).
  - `"scaled by 1 changes nothing"`.
  - `"zoom_line and describe"`:
    - `zoom_line(kVanilla, scaled(kVanilla, 3), 3) == "b2: zoom-out x3 (max 35.36->106.08, height 25->75)"`;
    - at factor 1.5: `"b2: zoom-out x1.5 (max 35.36->53.04, height 25->37.5)"`;
    - `describe(kVanilla) == "max 35.36, height 25, step 1, scale 0.006756, pan max 1, min 18.03, height min 12.75"`.
  - `"the battle view is wanted unless both features are off"`: covers the four combinations of `render_scale` (1 / 0) × `zoom_out` (1 / 3); only `render_scale = 1` with `zoom_out = 1` gives false. Also, `zoom_out = 1.5` with `render_scale = 1` gives true.
  - `"ViewOnce fires once per window"`:
    - `first(1)` is true, then `first(1)` is false;
    - `first(2)` is true (a second window, even though the first was never forgotten);
    - after `forget(1)`, `first(1)` is true again (the HWND value is reused by the next battle).

- [ ] **Step 2: Run the tests and confirm they fail.**
  - Run: `cmake --build --preset x86-debug`
  - Expected: a compile error, because `core/zoom_out.h` does not exist yet.

- [ ] **Step 3: Implement.**
  - Add `zoom_out.cpp` to `hr_core` and `zoom_out_test.cpp` to `core_tests`.
  - The `plausible` rules are exactly spec §4.2: all finite, all > 0, `min < max`, `hmin < hmax`, `max ≤ 1000`, `hmax ≤ 1000`.
  - Format numbers with `std::snprintf("%g")`.
  - `ViewOnce` holds a `std::vector<std::uintptr_t>` of the windows already seen.

- [ ] **Step 4: Run the tests and confirm they pass.**
  - Run: `ctest --preset x86-debug`
  - Expected: all tests pass.

- [ ] **Step 5: Commit**: `feat(core): camera limits, scaling and once-per-window rule for zoom-out`.

---

### Task 3: Extract `battle_view` from `rl_shadow` (no behaviour change)

**Files:**
- Create: `src/wing32/battle_view.h`, `src/wing32/battle_view.cpp`, `src/wing32/seh.h`
- Modify: `src/wing32/rl_shadow.h`, `src/wing32/rl_shadow.cpp`, `src/wing32/hooks.cpp:721`, `src/wing32/exports.cpp:47,55`, `src/wing32/CMakeLists.txt`, `docs/smoke-test.md` (the B1 log lines)

**Interfaces:**
- Consumes: `core::battle_view_wanted` (Task 2).
- Produces:

```cpp
// wing32/seh.h — SEH boundary around calls into the game (moved from rl_shadow.cpp).
namespace hr::wing32 { template <typename F> bool seh(F&& body); }

// wing32/battle_view.h — game thread only.
namespace hr::wing32::battle_view {
void on_window_created(HWND window, const std::string& class_name); // from hook_CreateWindowExA
void before_blit(HDC dest, HDC src);                                 // from WinGBitBlt/StretchBlt
const core::GamefLayout& layout(); // valid once a view was seen
std::uintptr_t base();             // GAMEF.DLL image base
}

// wing32/rl_shadow.h — on_window_created and before_blit are removed; instead:
namespace hr::wing32::rl_shadow {
void on_view_blit(HWND view, std::uintptr_t w, HDC src); // battle_view, the view's blit
void on_view_destroyed();                                // battle_view, the view's WM_DESTROY
}
```

**Behaviour of `battle_view`:**
- `resolve()` and the subclass move here unchanged.
- **Log lines:**
  - on success: `battle view: known GAMEF.DLL build`;
  - on failure: `battle view: off, <reason>` (the reasons are unchanged).
- **`on_window_created`:**
  - returns early unless `class_name == "Map3DClass"` and `core::battle_view_wanted(settings().config)`;
  - otherwise it resolves the hash once, remembers the window and subclasses it.
  - On the window's `WM_DESTROY`, it calls `rl_shadow::on_view_destroyed()` (and `zoom::on_view_destroyed` from Task 4), then forgets the window.
- **`before_blit`:** when the view is known and `WindowFromDC(dest) == view`:
  - compute `w = GetWindowLongA(GetParent(view), 4)`;
  - return if `w == 0`;
  - then call `rl_shadow::on_view_blit(view, w, src)`.

**Behaviour of `rl_shadow`:**
- `on_view_blit` keeps its own checks:
  - `settings().config.render_scale != 1`;
  - `a2::active()`;
  - its own failure flag (`b1: off, exception while …` stays B1's own).
- `g_layout` and `g_base` are replaced by `battle_view::layout()` / `base()`.
- The `exports.cpp` `guarded` label becomes `"battle_view"`.

- [ ] **Step 1: Refactor as above.** No new tests: `wing32` has no unit tests (spec §7), and `battle_view_wanted` is already covered by Task 2.

- [ ] **Step 2: Build and run the existing tests in both configurations.**
  - Run: `cmake --build --preset x86-debug; ctest --preset x86-debug; cmake --build --preset x86-release; ctest --preset x86-release`
  - Expected: both build without warnings, and all tests pass.

- [ ] **Step 3: Update `docs/smoke-test.md`.**
  - In "Stage B1 sharp 3D view", change the `horned-rat.log` item to `battle view: known GAMEF.DLL build`, `b1: device …`, no `off` line.
  - The `render_scale = 1` item must say: no `b1:` lines; with `zoom_out = 1` as well, no `battle view:` line either.

- [ ] **Step 4: Format check, then commit**: `refactor(wing32): battle_view owns the GAMEF.DLL gate and Map3DClass tracking`.

---

### Task 4: `wing32::zoom`

**Files:**
- Create: `src/wing32/zoom.h`, `src/wing32/zoom.cpp`
- Modify: `src/wing32/battle_view.cpp`, `src/wing32/CMakeLists.txt`

**Interfaces:**
- Consumes:
  - `core::CameraLimits`, `plausible`, `scaled`, `describe`, `zoom_line` and `ViewOnce` (Task 2);
  - the `GamefLayout` camera members and `relayout_message` / `relayout_wparam` (Task 2);
  - `battle_view::layout()` (Task 3);
  - `seh` (Task 3).
- Produces:

```cpp
namespace hr::wing32::zoom {
void on_view_blit(HWND view, std::uintptr_t w); // game thread, before rl_shadow::on_view_blit
void on_view_destroyed(HWND view);              // game thread, the view's WM_DESTROY
}
```

**Behaviour (spec §4.3, §6):**
- `on_view_blit` returns at once if any of these is true:
  - `settings().config.zoom_out <= 1`;
  - the session flag is off;
  - `!g_once.first(view)`.
- Otherwise, inside `seh`:
  - read the seven floats at `w + layout().w_*` into a `CameraLimits`, using `memcpy` as in `rl_shadow`'s `read<T>`;
  - if they are not `plausible`, log `b2: zoom-out off for this battle, unexpected camera values (` + `describe(limits)` + `)` and stop;
  - otherwise write `scaled(limits, F)` back field by field (`min` and `hmin` are written unchanged, so they can be skipped).
- After the `seh` block, and only if the limits were written:
  - call `PostMessageA(view, relayout_message, relayout_wparam, 0)`. If it returns FALSE, log `b2: layout message failed, distant terrain may be cut off until the next layout switch`;
  - log `zoom_line(before, after, F)`.
- An exception: log `b2: off, exception while reading or writing the camera` and switch the session flag off.
- `on_view_destroyed` calls `g_once.forget(view)`.
- `battle_view::before_blit` calls `zoom::on_view_blit(view, w)` before `rl_shadow::on_view_blit`. Its `WM_DESTROY` handler calls `zoom::on_view_destroyed(view)`.
- Zoom does **not** check `a2::active()`. It doesn't need the presenter, and the window hook is installed only when `enabled = true`.

- [ ] **Step 1: Implement as above.**

- [ ] **Step 2: Build both configurations and run the tests** (the same command as Task 3, Step 2).
  - Expected: no warnings, and all tests pass.

- [ ] **Step 3: Format check, then commit**: `feat(wing32): B2 zoom-out of the battle camera`.

---

### Task 5: In-game run, smoke test, exit notes

**Files:**
- Modify: `docs/smoke-test.md` (a new section, "Stage B2 zoom-out (from B2.1)")
- Create: `docs/re-notes/b2-1-exit.md`
- Modify: `docs/superpowers/specs/2026-10-07-stage-b-battle-view-design.md` §9: rename the bigger view to B3 and point to the B2 spec.
- Modify: `docs/superpowers/specs/2026-10-12-stage-b2-zoom-out-design.md` §8: add the result lines.

- [ ] **Step 1: Install the release build.** This is pre-approved and replaces the spike DLL.
  - Run: `./tools/install.ps1 -GameDir 'D:\Program Files (x86)\GOG Galaxy\Games\Warhammer - Shadow of the Horned Rat' -SourceDll build/x86-release/bin/wing32.dll`

- [ ] **Step 2: The user plays the in-game checks of spec §7.** Ask before every ini change, and restore the ini afterwards.
  - The range at `zoom_out` 1, 2 and 3 (the absent key means 3).
  - Zoom steps and mouse panning at normal distances feel like vanilla.
  - No cut-off terrain at the furthest view.
  - The Widescreenbutton, both ways, while zoomed out: the range and far clip stay.
  - Low detail: the range stays (this is the `WinGStretchBlt` path).
  - `render_scale = 1` with `zoom_out = 3`: zoom-out works, and there are no `b1:` lines.
  - A second battle in the same session: one `b2: zoom-out x3` line per battle, and the second line shows `max 35.36->106.08`, not `106.08->318.24`.
  - If the user does it anyway: a save and reload inside a battle (spec §9 risk). Note the range afterwards.
  - B1 is unchanged: sharp in high detail, pixelated in low.
  - From `horned-rat.log`: the `battle view:` and `b2:` lines, and each battle's camera values.

- [ ] **Step 3: Write the smoke-test section** from what was checked, in the style of the B1 sections: one `- [ ]` item per check, each naming the log line to look for.

- [ ] **Step 4: Write `docs/re-notes/b2-1-exit.md`** in the style of `b1-2-exit.md`:
  - what was verified;
  - the camera values seen per battle;
  - any open items.

  File each open item as a GitHub issue on `kjmikkel/horned-rat`.

- [ ] **Step 5: Update the specs and issue #12.**
  - Update the spec text from the Files list.
  - Run `gh issue edit 12 --repo kjmikkel/horned-rat` to retitle issue #12 to Stage B3 and note the renumbering.

- [ ] **Step 6: Commit**: `docs: B2.1 results and smoke-test items`. Then push `stage-b2`, open the PR, and enable Auto-fix. Check that the PR is still open before every later push.
