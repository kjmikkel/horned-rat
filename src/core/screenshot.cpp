#include "core/screenshot.h"

#include <cstdio>

namespace hr::core {

ShotKey screenshot_key_event(unsigned msg, std::uintptr_t wparam, std::intptr_t lparam, int key) {
    constexpr unsigned kKeyDown = 0x100, kKeyUp = 0x101, kSysKeyDown = 0x104, kSysKeyUp = 0x105;
    if (key == 0 || wparam != static_cast<std::uintptr_t>(key)) {
        return ShotKey::Pass;
    }
    switch (msg) {
    case kKeyDown:
    case kSysKeyDown: {
        // Bit 30 of lparam: the key was already down (auto-repeat).
        const auto bits = static_cast<std::uint32_t>(static_cast<std::uintptr_t>(lparam));
        return (bits & 0x40000000u) != 0 ? ShotKey::Swallow : ShotKey::Take;
    }
    case kKeyUp:
    case kSysKeyUp:
        return ShotKey::Swallow;
    default:
        return ShotKey::Pass;
    }
}

std::string shot_name(const ShotTime& t, int count, std::string_view kind) {
    char text[48];
    std::snprintf(text, sizeof text, "hr-%04d%02d%02d-%02d%02d%02d-%03d-", t.year, t.month, t.day,
                  t.hour, t.minute, t.second, count);
    return std::string(text).append(kind).append(".png");
}

std::string shot_line(const ShotInfo& i) {
    char text[256];
    std::snprintf(text, sizeof text, "; client %dx%d, game %dx%d, render x%d; ", i.client.width,
                  i.client.height, i.game.width, i.game.height, i.render_factor);
    std::string line = "shot: " + i.window_file + ", " + i.game_file + text;
    if (!i.camera) {
        return line + "camera none";
    }
    const CameraState& c = *i.camera;
    std::snprintf(text, sizeof text, "camera Z %.2f (min %.2f, max %.2f), height %.2f..%.2f",
                  static_cast<double>(c.z), static_cast<double>(c.min), static_cast<double>(c.max),
                  static_cast<double>(c.hmin), static_cast<double>(c.hmax));
    return line + text;
}

bool pixels_fit(std::size_t count, Size size) {
    return size.width > 0 && size.height > 0 &&
           count == static_cast<std::size_t>(size.width) * static_cast<std::size_t>(size.height);
}

} // namespace hr::core
