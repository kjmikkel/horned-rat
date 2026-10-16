#pragma once

#include <windows.h>

#include <cstdint>

// Stage B2 (spec 2026-10-12 §4.3): on the first blit of each battle's 3D view, raises the
// camera's range by [display] zoom_out and asks the game to recompute its far clip.
namespace hr::wing32::zoom {

// Game thread, from battle_view before rl_shadow: the game blits its 3D view `view`; `w` is the
// battle window's data block.
void on_view_blit(HWND view, std::uintptr_t w);

// Game thread, from battle_view: the view's WM_DESTROY.
void on_view_destroyed(HWND view);

} // namespace hr::wing32::zoom
