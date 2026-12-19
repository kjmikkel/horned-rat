#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace hr::core {

struct Config;

// The battle camera's limits and speeds in GAMEF.DLL (Stage B2 spec §2).
struct CameraLimits {
    float max;   // zoom value maximum
    float hmax;  // camera height above ground, maximum
    float step;  // zoom step
    float scale; // mouse panning scale
    float smax;  // mouse panning maximum
    float min;   // zoom value minimum
    float hmin;  // camera height above ground, minimum
};

// Values the game's camera code can work with: all finite and positive, min < max, hmin < hmax,
// max ≤ 1000, hmax ≤ 1000 (spec §4.2).
bool plausible(const CameraLimits& limits);

// max, hmax, step, scale and smax multiplied by factor; min and hmin unchanged (spec §3).
CameraLimits scaled(const CameraLimits& limits, float factor);

// "max 35.36, height 25, step 1, scale 0.006756, pan max 1, min 18.03, height min 12.75"
std::string describe(const CameraLimits& limits);

// "b2: zoom-out x3 (max 35.36->106.08, height 25->75)"
std::string zoom_line(const CameraLimits& before, const CameraLimits& after, float factor);

// The battle view is needed by B1 (render_scale != 1) or B2 (zoom_out > 1) (spec §4.1).
bool battle_view_wanted(const Config& config);

// True only on the first call per window, until the window is forgotten (spec §4.3).
class ViewOnce {
  public:
    bool first(std::uintptr_t window);
    void forget(std::uintptr_t window);

  private:
    std::vector<std::uintptr_t> seen_;
};

} // namespace hr::core
