#include "core/zoom_out.h"

#include "core/config.h"

#include <algorithm>
#include <cmath>
#include <cstdio>

namespace hr::core {
namespace {

std::string num(float v) {
    char text[32];
    std::snprintf(text, sizeof text, "%g", static_cast<double>(v));
    return text;
}

} // namespace

bool plausible(const CameraLimits& l) {
    for (const float v : {l.max, l.hmax, l.step, l.scale, l.smax, l.min, l.hmin}) {
        if (!std::isfinite(v) || v <= 0.0f) {
            return false;
        }
    }
    return l.min < l.max && l.hmin < l.hmax && l.max <= 1000.0f && l.hmax <= 1000.0f;
}

CameraLimits scaled(const CameraLimits& l, float factor) {
    CameraLimits s = l;
    s.max *= factor;
    s.hmax *= factor;
    s.step *= factor;
    s.scale *= factor;
    s.smax *= factor;
    return s;
}

std::string describe(const CameraLimits& l) {
    return "max " + num(l.max) + ", height " + num(l.hmax) + ", step " + num(l.step) + ", scale " +
           num(l.scale) + ", pan max " + num(l.smax) + ", min " + num(l.min) + ", height min " +
           num(l.hmin);
}

std::string zoom_line(const CameraLimits& before, const CameraLimits& after, float factor) {
    return "b2: zoom-out x" + num(factor) + " (max " + num(before.max) + "->" + num(after.max) +
           ", height " + num(before.hmax) + "->" + num(after.hmax) + ")";
}

bool battle_view_wanted(const Config& config) {
    return config.render_scale != 1 || config.zoom_out > 1.0f;
}

bool ViewOnce::first(std::uintptr_t window) {
    if (std::find(seen_.begin(), seen_.end(), window) != seen_.end()) {
        return false;
    }
    seen_.push_back(window);
    return true;
}

void ViewOnce::forget(std::uintptr_t window) { std::erase(seen_, window); }

} // namespace hr::core
