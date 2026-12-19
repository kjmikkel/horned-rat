#pragma once

#include "core/gamef_layout.h"

#include <windows.h>

#include <cstdint>
#include <string>

// The battle 3D view (Stage B2 spec §4.1): checks the GAMEF.DLL build, tracks the Map3DClass
// window and hands its blits to B1 (rl_shadow) and B2 (zoom). Game thread only, except data(),
// which may be called from any thread.
namespace hr::wing32::battle_view {

// After every successful CreateWindowExA in a game module.
void on_window_created(HWND window, const std::string& class_name);

// From WinGBitBlt / WinGStretchBlt before the original.
void before_blit(HDC dest, HDC src);

// The known build's layout and GAMEF.DLL's image base; valid once a view was seen.
const core::GamefLayout& layout();
std::uintptr_t base();

// The Map3DClass window's data block (GetWindowLongA(parent, 4)) as last seen by before_blit, or 0
// when there is no view. Any thread; the memory behind it is the game's, so read it under seh.
std::uintptr_t data();

} // namespace hr::wing32::battle_view
