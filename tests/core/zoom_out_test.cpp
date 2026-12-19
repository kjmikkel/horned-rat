#include "core/zoom_out.h"

#include "core/config.h"

#include <catch2/catch_test_macros.hpp>
#include <catch2/matchers/catch_matchers_floating_point.hpp>

#include <limits>

using namespace hr::core;
using Catch::Matchers::WithinRel;

namespace {
// Seen in GOG campaign battles (spec §2).
constexpr CameraLimits kVanilla{35.36f, 25.0f, 1.0f, 0.006756f, 1.0f, 18.03f, 12.75f};
} // namespace

TEST_CASE("vanilla camera values are plausible", "[zoom_out]") {
    CHECK(plausible(kVanilla));
    CHECK(plausible(scaled(kVanilla, 3.0f)));
}

TEST_CASE("each plausibility rule", "[zoom_out]") {
    constexpr float kNan = std::numeric_limits<float>::quiet_NaN();
    float CameraLimits::* const fields[] = {
        &CameraLimits::max,  &CameraLimits::hmax, &CameraLimits::step, &CameraLimits::scale,
        &CameraLimits::smax, &CameraLimits::min,  &CameraLimits::hmin};
    for (const auto field : fields) {
        CameraLimits nan = kVanilla;
        nan.*field = kNan;
        CHECK_FALSE(plausible(nan));
        CameraLimits zero = kVanilla;
        zero.*field = 0.0f;
        CHECK_FALSE(plausible(zero));
    }
    auto with = [](auto change) {
        CameraLimits l = kVanilla;
        change(l);
        return l;
    };
    CHECK_FALSE(
        plausible(with([](CameraLimits& l) { l.max = std::numeric_limits<float>::infinity(); })));
    CHECK_FALSE(plausible(with([](CameraLimits& l) { l.step = -1.0f; })));
    CHECK_FALSE(plausible(with([](CameraLimits& l) { l.min = l.max; })));
    CHECK_FALSE(plausible(with([](CameraLimits& l) { l.hmin = l.hmax; })));
    CHECK_FALSE(plausible(with([](CameraLimits& l) { l.max = 1000.5f; })));
    CHECK_FALSE(plausible(with([](CameraLimits& l) { l.hmax = 1000.5f; })));
}

TEST_CASE("scaled multiplies the range and speed fields only", "[zoom_out]") {
    const auto s = scaled(kVanilla, 3.0f);
    CHECK_THAT(s.max, WithinRel(106.08f, 1e-5f));
    CHECK(s.hmax == 75.0f);
    CHECK(s.step == 3.0f);
    CHECK_THAT(s.scale, WithinRel(0.020268f, 1e-5f));
    CHECK(s.smax == 3.0f);
    CHECK(s.min == kVanilla.min);
    CHECK(s.hmin == kVanilla.hmin);
}

TEST_CASE("scaled keeps vanilla's zoom ratio and panning speed", "[zoom_out]") {
    const auto& v = kVanilla;
    for (const float factor : {1.5f, 2.0f, 3.0f}) {
        const auto s = scaled(v, factor);
        // Each zoom step changes Z by Z / max · step: the same ratio at a given Z.
        CHECK_THAT(s.step / s.max, WithinRel(v.step / v.max, 1e-5f));
        // Panning speed is min(|offset · scale|, smax) · Z / max: the same at a given Z.
        CHECK_THAT(s.scale / s.max, WithinRel(v.scale / v.max, 1e-5f));
        CHECK_THAT(s.smax / s.max, WithinRel(v.smax / v.max, 1e-5f));
    }
}

TEST_CASE("scaled by 1 changes nothing", "[zoom_out]") {
    const auto s = scaled(kVanilla, 1.0f);
    CHECK(s.max == kVanilla.max);
    CHECK(s.hmax == kVanilla.hmax);
    CHECK(s.step == kVanilla.step);
    CHECK(s.scale == kVanilla.scale);
    CHECK(s.smax == kVanilla.smax);
    CHECK(s.min == kVanilla.min);
    CHECK(s.hmin == kVanilla.hmin);
}

TEST_CASE("zoom_line and describe", "[zoom_out]") {
    CHECK(zoom_line(kVanilla, scaled(kVanilla, 3.0f), 3.0f) ==
          "b2: zoom-out x3 (max 35.36->106.08, height 25->75)");
    CHECK(zoom_line(kVanilla, scaled(kVanilla, 1.5f), 1.5f) ==
          "b2: zoom-out x1.5 (max 35.36->53.04, height 25->37.5)");
    CHECK(describe(kVanilla) == "max 35.36, height 25, step 1, scale 0.006756, pan max 1, "
                                "min 18.03, height min 12.75");
}

TEST_CASE("the battle view is wanted unless both features are off", "[zoom_out]") {
    auto config = [](int render_scale, float zoom_out) {
        Config c;
        c.render_scale = render_scale;
        c.zoom_out = zoom_out;
        return c;
    };
    CHECK(battle_view_wanted(config(0, 3.0f)));
    CHECK(battle_view_wanted(config(0, 1.0f)));
    CHECK(battle_view_wanted(config(1, 3.0f)));
    CHECK_FALSE(battle_view_wanted(config(1, 1.0f)));
    CHECK(battle_view_wanted(config(1, 1.5f)));
}

TEST_CASE("ViewOnce fires once per window", "[zoom_out]") {
    ViewOnce once;
    CHECK(once.first(1));
    CHECK_FALSE(once.first(1));
    CHECK(once.first(2)); // a second window, though the first was never forgotten
    once.forget(1);
    CHECK(once.first(1)); // the next battle reuses the HWND value
    CHECK_FALSE(once.first(2));
}
