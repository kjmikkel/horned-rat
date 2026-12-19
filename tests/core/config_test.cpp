#include "core/config.h"

#include <catch2/catch_test_macros.hpp>
#include <catch2/matchers/catch_matchers_string.hpp>

#include <string>

using namespace hr::core;
using Catch::Matchers::ContainsSubstring;
using Catch::Matchers::StartsWith;

TEST_CASE("an empty file gives the defaults without warnings", "[config]") {
    const auto r = load_config("");
    CHECK(r.config == Config{});
    CHECK(r.warnings.empty());
}

TEST_CASE("every key is read", "[config]") {
    const auto r = load_config("[general]\nenabled = false\nbackground = pause\n"
                               "[display]\nmode = borderless\nwindow_size = 1920x1440\n"
                               "scale = integer\naspect = stretch\nvsync = no\ncursor = native\n"
                               "render_scale = 2\nzoom_out = 2.5\n"
                               "[debug]\nlog = off\ngame_debug = 0\nmessage_census = on\n"
                               "screenshot_key = F2\n");
    CHECK(r.warnings.empty());
    CHECK(r.config.screenshot_key == 0x71);
    CHECK_FALSE(r.config.enabled);
    CHECK(r.config.background == Background::Pause);
    CHECK(r.config.mode == DisplayMode::Borderless);
    CHECK(r.config.window_size == Size{1920, 1440});
    CHECK(r.config.scale == ScaleMode::Integer);
    CHECK(r.config.aspect == AspectMode::Stretch);
    CHECK_FALSE(r.config.vsync);
    CHECK_FALSE(r.config.log);
    CHECK_FALSE(r.config.game_debug);
    CHECK(r.config.message_census);
    CHECK(r.config.cursor == CursorMode::Native);
    CHECK(r.config.render_scale == 2);
    CHECK(r.config.zoom_out == 2.5f);
}

TEST_CASE("screenshot_key is F11 by default", "[config]") {
    CHECK(load_config("").config.screenshot_key == 0x7A);
}

TEST_CASE("screenshot_key reads F1 to F12 and none", "[config]") {
    CHECK(load_config("[debug]\nscreenshot_key = F1\n").config.screenshot_key == 0x70);
    CHECK(load_config("[debug]\nscreenshot_key = f12\n").config.screenshot_key == 0x7B);
    CHECK(load_config("[debug]\nscreenshot_key = none\n").config.screenshot_key == 0);
    CHECK(load_config("[debug]\nscreenshot_key = F9\n").warnings.empty());
}

TEST_CASE("an invalid screenshot_key warns and stays F11", "[config]") {
    for (const char* bad : {"F0", "F13", "F", "PrtScn", "11", "", "F1x"}) {
        const auto r = load_config(std::string("[debug]\nscreenshot_key = ") + bad + "\n");
        CHECK(r.config.screenshot_key == 0x7A);
        CHECK(r.warnings.size() == 1);
    }
}

TEST_CASE("an invalid cursor mode warns and keeps scaled", "[config]") {
    const auto r = load_config("[display]\ncursor = huge\n");
    CHECK(r.config.cursor == CursorMode::Scaled);
    REQUIRE(r.warnings.size() == 1);
    CHECK_THAT(r.warnings[0], ContainsSubstring("display.cursor") && ContainsSubstring("huge"));
}

TEST_CASE("an invalid background mode warns and keeps run", "[config]") {
    const auto r = load_config("[general]\nbackground = sleep\n");
    CHECK(r.config.background == Background::Run);
    REQUIRE(r.warnings.size() == 1);
    CHECK_THAT(r.warnings[0],
               ContainsSubstring("general.background") && ContainsSubstring("sleep"));
}

TEST_CASE("values are case-insensitive", "[config]") {
    const auto r =
        load_config("[display]\nscale = Nearest-Fit\nmode = WINDOWED\n[general]\nenabled = Yes\n");
    CHECK(r.warnings.empty());
    CHECK(r.config.scale == ScaleMode::NearestFit);
    CHECK(r.config.mode == DisplayMode::Windowed);
    CHECK(r.config.enabled);
}

TEST_CASE("invalid values keep the default and warn", "[config]") {
    const auto r = load_config(
        "[display]\nscale = blurry\nwindow_size = 100x50\n[general]\nenabled = maybe\n");
    CHECK(r.config == Config{});
    REQUIRE(r.warnings.size() == 3);
    CHECK_THAT(r.warnings[0], ContainsSubstring("display.scale") && ContainsSubstring("blurry"));
    CHECK_THAT(r.warnings[1],
               ContainsSubstring("display.window_size") && ContainsSubstring("100x50"));
    CHECK_THAT(r.warnings[2], ContainsSubstring("general.enabled") && ContainsSubstring("maybe"));
}

TEST_CASE("unknown keys and sections warn", "[config]") {
    const auto r = load_config("top = 1\n[display]\nzoom = 2\n[extra]\nx = 3\n");
    REQUIRE(r.warnings.size() == 3);
    CHECK_THAT(r.warnings[0], ContainsSubstring("unknown key 'top'"));
    CHECK_THAT(r.warnings[1], ContainsSubstring("unknown key 'display.zoom'"));
    CHECK_THAT(r.warnings[2], ContainsSubstring("unknown key 'extra.x'"));
}

TEST_CASE("INI syntax warnings are passed on with their line number", "[config]") {
    const auto r = load_config("[display]\nnonsense\n");
    REQUIRE(r.warnings.size() == 1);
    CHECK_THAT(r.warnings[0], StartsWith("line 2: "));
}

TEST_CASE("window_size accepts an upper-case X and rejects malformed sizes", "[config]") {
    CHECK(load_config("[display]\nwindow_size = 800X600\n").config.window_size == Size{800, 600});
    for (const char* bad :
         {"800", "x600", "800x", "800x600x2", "-800x600", "abcxdef", "800 x 600", "99999x600"}) {
        INFO(bad);
        CHECK(load_config(std::string("[display]\nwindow_size = ") + bad + "\n").warnings.size() ==
              1);
    }
}

TEST_CASE("the default file parses back to the defaults", "[config]") {
    const auto r = load_config(default_config_ini());
    CHECK(r.warnings.empty());
    CHECK(r.config == Config{});
}

TEST_CASE("render_scale is auto by default", "[config]") {
    CHECK(load_config("").config.render_scale == 0);
}

TEST_CASE("render_scale reads auto and 1 to 4", "[config]") {
    CHECK(load_config("[display]\nrender_scale = 3\n").config.render_scale == 3);
    CHECK(load_config("[display]\nrender_scale = 1\n").config.render_scale == 1);
    const auto r = load_config("[display]\nrender_scale = AUTO\n");
    CHECK(r.warnings.empty());
    CHECK(r.config.render_scale == 0);
}

TEST_CASE("an invalid render_scale warns and stays auto", "[config]") {
    for (const char* bad : {"0", "5", "sharp"}) {
        const auto r = load_config(std::string("[display]\nrender_scale = ") + bad + "\n");
        CHECK(r.config.render_scale == 0);
        CHECK(r.warnings.size() == 1);
    }
}

TEST_CASE("zoom_out is 3 by default", "[config]") {
    CHECK(load_config("").config.zoom_out == 3.0f);
}

TEST_CASE("zoom_out reads numbers from 1 to 3, decimals allowed", "[config]") {
    CHECK(load_config("[display]\nzoom_out = 1\n").config.zoom_out == 1.0f);
    CHECK(load_config("[display]\nzoom_out = 1.5\n").config.zoom_out == 1.5f);
    CHECK(load_config("[display]\nzoom_out = 3.0\n").config.zoom_out == 3.0f);
    CHECK(load_config("[display]\nzoom_out = 2\n").warnings.empty());
}

TEST_CASE("an invalid zoom_out warns and stays 3", "[config]") {
    for (const char* bad : {"0.5", "0", "3.01", "4", "-2", "2,5", "far", "nan", "inf", "2x", ""}) {
        const auto r = load_config(std::string("[display]\nzoom_out = ") + bad + "\n");
        CHECK(r.config.zoom_out == 3.0f);
        REQUIRE(r.warnings.size() == 1);
        CHECK_THAT(r.warnings[0], StartsWith("display.zoom_out: invalid value"));
    }
}
