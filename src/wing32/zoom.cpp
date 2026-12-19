#include "wing32/zoom.h"

#include "core/gamef_layout.h"
#include "core/zoom_out.h"
#include "platform/log.h"
#include "wing32/battle_view.h"
#include "wing32/runtime.h"
#include "wing32/seh.h"

#include <cstring>

namespace hr::wing32::zoom {
namespace {

// Game thread only.
bool g_off = false;
core::ViewOnce g_once;

float read_float(std::uintptr_t at) {
    float value;
    std::memcpy(&value, reinterpret_cast<const void*>(at), sizeof value);
    return value;
}

void write_float(std::uintptr_t at, float value) {
    std::memcpy(reinterpret_cast<void*>(at), &value, sizeof value);
}

core::CameraLimits read_limits(const core::GamefLayout& l, std::uintptr_t w) {
    return {read_float(w + l.w_zoom_max),  read_float(w + l.w_height_max),
            read_float(w + l.w_zoom_step), read_float(w + l.w_pan_scale),
            read_float(w + l.w_pan_max),   read_float(w + l.w_zoom_min),
            read_float(w + l.w_height_min)};
}

// min and hmin stay as they are (spec §3).
void write_limits(const core::GamefLayout& l, std::uintptr_t w, const core::CameraLimits& c) {
    write_float(w + l.w_zoom_max, c.max);
    write_float(w + l.w_height_max, c.hmax);
    write_float(w + l.w_zoom_step, c.step);
    write_float(w + l.w_pan_scale, c.scale);
    write_float(w + l.w_pan_max, c.smax);
}

} // namespace

void on_view_blit(HWND view, std::uintptr_t w) {
    const float factor = settings().config.zoom_out;
    if (factor <= 1.0f || g_off || !g_once.first(reinterpret_cast<std::uintptr_t>(view))) {
        return;
    }
    const auto& l = battle_view::layout();
    core::CameraLimits before{};
    core::CameraLimits after{};
    bool written = false;
    const bool ok = seh([&] {
        before = read_limits(l, w);
        if (!core::plausible(before)) {
            return;
        }
        after = core::scaled(before, factor);
        write_limits(l, w, after);
        written = true;
    });
    if (!ok) {
        g_off = true;
        platform::log("b2: off, exception while reading or writing the camera");
        return;
    }
    if (!written) {
        platform::log("b2: zoom-out off for this battle, unexpected camera values (" +
                      core::describe(before) + ")");
        return;
    }
    // The game's layout handler recomputes the far clip from the new maximum height.
    if (PostMessageA(view, l.relayout_message, l.relayout_wparam, 0) == FALSE) {
        platform::log(
            "b2: layout message failed, distant terrain may be cut off until the next layout "
            "switch");
    }
    platform::log(core::zoom_line(before, after, factor));
}

void on_view_destroyed(HWND view) { g_once.forget(reinterpret_cast<std::uintptr_t>(view)); }

} // namespace hr::wing32::zoom
