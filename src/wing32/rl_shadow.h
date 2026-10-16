#pragma once

#include "core/shadow_frame.h"

#include <windows.h>

#include <cstdint>

// Stage B1 (spec 2026-10-07 §5.1): when the game blits its battle 3D view, renders the same scene
// a second time through our own Reality Lab device at the factor the presenter asks for, and
// publishes the frame for the presenter's overlay.
namespace hr::wing32::rl_shadow {

// Game thread, from battle_view: the game blits its 3D view `view`; `w` is the battle window's
// data block.
void on_view_blit(HWND view, std::uintptr_t w, HDC src);

// Game thread, from battle_view: the view's WM_DESTROY, before the game's own handler.
void on_view_destroyed();

// Presenter thread: the factor to render at (1 or less = do not render).
void set_factor(int factor);

// Presenter thread: copies the newest frame into `out` if newer than `seen`.
bool take_frame(std::uint64_t& seen, core::ShadowFrame& out);

// Presenter thread: render times since the last call (for the 10 s performance line).
struct Stats {
    int frames = 0;
    double total_ms = 0.0;
    double max_ms = 0.0;
    int factor = 0;
};
Stats take_stats();

// Steady clock in seconds; ShadowFrame::time_s uses it.
double now_s();

} // namespace hr::wing32::rl_shadow
