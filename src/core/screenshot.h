#pragma once

#include "core/geometry.h"

#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>

namespace hr::core {

enum class ShotKey { Pass, Swallow, Take };

// msg: WM_KEYDOWN 0x100, WM_KEYUP 0x101, WM_SYSKEYDOWN 0x104, WM_SYSKEYUP 0x105.
// Take on the first key-down (lparam bit 30 clear); Swallow on repeats and key-ups of `key`;
// Pass for everything else and whenever key == 0.
ShotKey screenshot_key_event(unsigned msg, std::uintptr_t wparam, std::intptr_t lparam, int key);

struct ShotTime {
    int year, month, day, hour, minute, second;
};

// "hr-20261219-143005-007-window.png"
std::string shot_name(const ShotTime& t, int count, std::string_view kind);

struct CameraState {
    float z, min, max, hmin, hmax;
};

struct ShotInfo {
    std::string window_file, game_file;
    Size client, game;
    int render_factor;
    std::optional<CameraState> camera;
};

// "shot: a-window.png, a-game.png; client 1280x960, game 640x480, render x2;
//  camera Z 50.00 (min 5.00, max 106.08), height 2.00..90.50" (or "camera none")
std::string shot_line(const ShotInfo& info);

// True when a read-back of `count` pixels is a non-empty image of exactly `size`.
bool pixels_fit(std::size_t count, Size size);

} // namespace hr::core
