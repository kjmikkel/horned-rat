# Stage B2: Battle Zoom-Out — Design

- **Date:** 2026-10-12
- **Status:** Approved (design)
- **Builds on:** `2026-10-07-stage-b-battle-view-design.md`, which covers Stage B1 (the sharp 3D view) and its `GAMEF.DLL` hash gate.
- **Inputs:** the B2 zoom spike of 2026-10-12, on the throwaway branch `spike-b2-zoom`, results in §2. The camera notes derived from disassembly live outside the repository, in `Documentation/battle-3d-view.md` ("Camera and zoom"); this spec states only what the design needs.
- **Renumbering:** the bigger 3D view, formerly "B2" in the Stage B spec §9 and issue #12, becomes Stage B3. This spec is B2.

## 1. Goal

Let the battle camera pull back further than vanilla, so the player can follow the state of the battle in the 3D view and not only on the 2D minimap.

- **Default:** three times vanilla's furthest view. At the vanilla distances, zoom and mouse panning feel exactly as before; only the range grows.
- **Non-goals:**
  - a wider field of view;
  - a larger 3D area on screen (B3);
  - changing the minimum zoom or the starting view;
  - fixing the game's own Ctrl + zoom-in bug (§2);
  - other game builds.

## 2. Facts this design rests on

From `GAMEF.DLL` (GOG build). `W` is the battle window's data block, as in the Stage B spec.

- **Zoom value.** The orbit camera's distance and height above its target are both multiplied by the zoom value `Z` (`W+0x32730`).
- **Zoom input.** Each step (`FUN_10038D40`) changes `Z` by `Z / max · step · const`. The result is clamped to `[min, max]`:

  | Field | Offset |
  |---|---|
  | zoom `min` | `W+0x327D4` |
  | zoom `max` | `W+0x327CC` |
  | `step` | `W+0x327E8` |

- **Height clamp.** Every 100 ms tick the camera's height is clamped to `ground + [hmin, hmax]`, with `hmin` at `W+0x327D0` and `hmax` at `W+0x327C8`.
- **Mouse panning.** The camera's speed towards the cursor is `min(|offset · scale|, smax) · Z / max`, with `scale` at `W+0x327E0` and `smax` at `W+0x327DC`.
- **Far clip.** `FUN_1003B0A0` derives the far clip from `hmax` and applies it to the game's viewport. It runs at scene setup and in the `Map3DClass` layout handler (message `0x400`, wParam 3; the Widescreenbutton sends the same message).
- **How the limits arrive.** They come with per-battle camera data and are never written individually. Values seen in GOG campaign battles:

  | Field | Value |
  |---|---|
  | `min` | 18.03 |
  | `max` | 35.36 |
  | `hmin` | 12.75 |
  | `hmax` | 25 |
  | `step` | 1 |
  | `scale` | 0.0068 |
  | `smax` | 1 |

- **Vanilla bug, left alone.** Ctrl + zoom-in computes `(Z − min)·k` without adding `min`, so `Z` can go negative. The height clamp hides it.
- **The spike** multiplied `max` and `hmax` by F, then posted `0x400/3` to `Map3DClass`:
  - F = 2 and 3 work. The camera reached 2× / 3× the height, and the far clip followed (70.7 → 141.4 / 212.1).
  - Without the post, distant terrain is cut off at the old far clip.
  - At F = 3 units are small but the battlefield is readable, and beyond the map is a void. The user judged 3 the useful maximum.
  - The minimap's view marker stays correct. The game keeps its 10 frames per second, and B1's 3× render stays at 1.4–2.3 ms.
  - With only `max` raised, each zoom step was about 14% per tick against 32–47% in vanilla, as the formula predicts. Panning is scaled the same way.

## 3. Approach

**Once per battle, multiply the camera limits and speed fields in the game's memory, then ask the game to re-apply its layout.**

- **When:** at the first blit of the battle's 3D view, on the game thread.
- **What is multiplied by F:**
  - `max` and `hmax` give the range;
  - `step`, `scale` and `smax` keep the vanilla feel. With `step·F / max·F`, each step changes `Z` by the same ratio as in vanilla. With `scale·F`, `smax·F` and `Z / (max·F)`, the panning speed at a given `Z` is unchanged.
- **Then:** post `0x400`, wParam 3, to `Map3DClass`. The game's own handler recomputes and applies the far clip. B1's second render copies the game's viewport values every frame, so it follows.
- **Unchanged:** `min`, `hmin` and `Z` itself. The battle starts at vanilla's view.

Rejected:
- **Patching the game's code** (clamp constants and handlers): byte patches tied to one build, for the same effect.
- **Intercepting zoom messages and clamping ourselves:** duplicates the game's logic, and the height clamp and far clip would still need the memory change.

## 4. Architecture

Layering is unchanged: `wing32 → platform → core`.

```
core/
  zoom_out.{h,cpp}       the camera fields, plausibility, scaling (pure)
  config (extended)      [display] zoom_out
  gamef_layout (ext.)    offsets of the camera fields and the layout message
wing32/
  battle_view.{h,cpp}    NEW: hash gate + Map3DClass tracking + 3D-blit callback, shared by B1 and B2
  rl_shadow.{h,cpp}      B1: hangs off battle_view instead of owning the gate and the subclass
  zoom.{h,cpp}           B2: on the first 3D blit of a battle, reads, scales, writes, posts
```

### 4.1 `battle_view` (moved out of `rl_shadow`)

Today `rl_shadow` resolves the hash, subclasses `Map3DClass` and is skipped entirely when `render_scale = 1`. B2 must run without B1, so this moves into `battle_view`:
- `on_window_created`: on `Map3DClass`, resolve the hash once per session and remember the window;
- `before_blit(dest, src)`: when the destination is that window, call `zoom::on_view_blit` and then `rl_shadow::before_blit`;
- `WM_DESTROY`: tell `rl_shadow` to destroy its device, then forget the window.

It is active when the build is known and either `render_scale != 1` or `zoom_out > 1`. Each consumer checks its own setting.

The log lines move with the code:
- `b1: known GAMEF.DLL build…` becomes `battle view: known GAMEF.DLL build`;
- `b1: off, unknown GAMEF.DLL build` becomes `battle view: off, …`.

### 4.2 `core::zoom_out`

```cpp
struct CameraLimits { float max, hmax, step, scale, smax, min, hmin; };
// Values that the game's camera code can work with: finite, positive, min < max, hmin < hmax,
// max ≤ 1000, hmax ≤ 1000.
bool plausible(const CameraLimits&);
// max, hmax, step, scale, smax multiplied by factor; min, hmin unchanged.
CameraLimits scaled(const CameraLimits&, float factor);
```

### 4.3 `wing32::zoom`

On the first 3D blit of each `Map3DClass` window, and only when `zoom_out > 1`:
1. read the limits;
2. if not `plausible`, log once (`b2: zoom-out off for this battle, unexpected camera values …`) and stop;
3. write `scaled(limits, F)`;
4. `PostMessageA(map3d, 0x400, 3, 0)`;
5. log `b2: zoom-out xF (max A→B, height C→D)`.

All reads and writes run under SEH; an exception turns B2 off for the session. The once-per-window flag is cleared when the window is destroyed. A battle's camera data is loaded with its window, so every battle is multiplied exactly once.

## 5. Configuration

```ini
[display]
zoom_out = 3   ; battle camera range: 1 (original) .. 3
```

- Any number from 1 to 3, decimals allowed. The default is 3.
- Invalid values warn and use the default, like every other key.

## 6. Error handling ("never worse than vanilla")

| Failure | Response |
|---|---|
| `GAMEF.DLL` is not the GOG build | Battle view off for the session (B1 and B2); logged once |
| Camera values not plausible | Zoom-out off for that battle; logged with the values |
| Exception while reading or writing | Zoom-out off for the session; logged; the game's blit still runs |
| Posting the layout message fails | Logged; the range is raised, but the far clip may cut distant terrain until the next layout switch |

## 7. Testing

| Layer | Covers | Runs |
|---|---|---|
| `core` | `zoom_out` key (range, decimals, invalid, default); `plausible` (each rule); `scaled` (which fields change; the ratio per zoom step and the panning speed at a given `Z` equal vanilla's) | CI: Windows + Linux |
| `wing32` | builds; `battle_view` keeps B1 working (no behaviour change at `zoom_out = 1`) | CI: Windows x86 |
| In game | see below | exit run |

In-game checks:
- the range at `zoom_out` 1, 2 and 3;
- the zoom and panning speed at normal distances, compared with vanilla;
- no cut-off terrain;
- the Widescreenbutton while zoomed out;
- low detail;
- `render_scale = 1` together with `zoom_out = 3`;
- a second battle in the same session, multiplied once;
- B1 unchanged.

Red/green TDD for every behaviour (project rule).

## 8. Milestones

- **B2.0 — Spike:** done 2026-10-12 (§2), on the throwaway branch `spike-b2-zoom`.
- **B2.1 — Zoom-out:**
  - `battle_view` extracted;
  - `core::zoom_out`;
  - `wing32::zoom`;
  - the config key;
  - smoke-test items;
  - exit notes `docs/re-notes/b2-1-exit.md`.
- **B3 — Bigger 3D view (own spec):** issue #12. First investigation: unit picking, and where the 2D map and panels go.

## 9. Risks

| Risk | Mitigation |
|---|---|
| Other battles carry different camera data | Scale whatever values are there (relative factor); the plausibility check stops nonsense; the values are logged for every battle |
| The layout re-apply moves or redraws something visibly at battle start | Seen in the spike: nothing noticeable; checked again in B2.1's runs |
| A save or reload inside a battle reloads the camera block without a new window | The once-per-window flag means it is never multiplied twice; at worst that battle falls back to vanilla's range. Watch for it in B2.1's runs; if seen, detect a reload by comparing with the values written |
| Performance at 3× (more terrain and units on screen) | Measured in the spike: the game's frame rate is unchanged, and B1's render stays under 3 ms |
