#include "core/screenshot.h"

#include <catch2/catch_test_macros.hpp>

#include <cstdint>
#include <optional>

using namespace hr::core;

namespace {
// lparam values with bit 31 set do not fit a 32-bit intptr_t as plain literals.
constexpr std::intptr_t lp(std::uint32_t v) { return static_cast<std::intptr_t>(v); }
} // namespace

TEST_CASE("the first key-down takes a shot", "[screenshot]") {
    CHECK(screenshot_key_event(0x100, 0x7A, lp(0x00570001u), 0x7A) == ShotKey::Take);
}
TEST_CASE("a held key takes one shot", "[screenshot]") {
    CHECK(screenshot_key_event(0x100, 0x7A, lp(0x40570001u), 0x7A) == ShotKey::Swallow);
    CHECK(screenshot_key_event(0x101, 0x7A, lp(0xC0570001u), 0x7A) == ShotKey::Swallow);
}
TEST_CASE("F10 arrives as a system key and works too", "[screenshot]") {
    CHECK(screenshot_key_event(0x104, 0x79, lp(0x00440001u), 0x79) == ShotKey::Take);
    CHECK(screenshot_key_event(0x105, 0x79, lp(0xC0440001u), 0x79) == ShotKey::Swallow);
}
TEST_CASE("other keys and characters pass", "[screenshot]") {
    CHECK(screenshot_key_event(0x100, 0x7B, 0, 0x7A) == ShotKey::Pass);
    CHECK(screenshot_key_event(0x102, 0x7A, 0, 0x7A) == ShotKey::Pass); // WM_CHAR
}
TEST_CASE("with no key nothing is swallowed", "[screenshot]") {
    CHECK(screenshot_key_event(0x100, 0x7A, 0, 0) == ShotKey::Pass);
}
TEST_CASE("shot names sort by time and never collide", "[screenshot]") {
    CHECK(shot_name({2026, 12, 19, 14, 30, 5}, 7, "window") == "hr-20261219-143005-007-window.png");
    CHECK(shot_name({2026, 1, 2, 3, 4, 5}, 1, "game") == "hr-20260102-030405-001-game.png");
}
TEST_CASE("a line with a camera names files, sizes and camera", "[screenshot]") {
    ShotInfo i{"a-window.png",
               "a-game.png",
               {1280, 960},
               {640, 480},
               2,
               CameraState{50.0f, 5.0f, 106.08f, 2.0f, 90.5f}};
    CHECK(shot_line(i) == "shot: a-window.png, a-game.png; client 1280x960, game 640x480, "
                          "render x2; camera Z 50.00 (min 5.00, max 106.08), height 2.00..90.50");
}
TEST_CASE("a line without a camera says camera none", "[screenshot]") {
    ShotInfo i{"a-window.png", "a-game.png", {1280, 960}, {640, 480}, 1, std::nullopt};
    CHECK(shot_line(i) == "shot: a-window.png, a-game.png; client 1280x960, game 640x480, "
                          "render x1; camera none");
}

TEST_CASE("a read-back holds exactly one pixel per client pixel", "[screenshot]") {
    CHECK(pixels_fit(1280 * 960, {1280, 960}));
    CHECK_FALSE(pixels_fit(0, {1280, 960}));
    CHECK_FALSE(pixels_fit(1280 * 960 - 1, {1280, 960}));
    CHECK_FALSE(pixels_fit(1280 * 960 + 1, {1280, 960}));
    CHECK_FALSE(pixels_fit(0, {0, 0}));
}
