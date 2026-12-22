#include "core/input_map.h"

#include <catch2/catch_test_macros.hpp>

using namespace hr::core;
using namespace hr::core::win;

TEST_CASE("mouse messages are forwarded as mouse input", "[input_map]") {
    for (unsigned m = kWmMouseMove; m <= kWmXButtonDblClk; ++m) {
        INFO(m);
        CHECK(classify(m, 0) == Forward::Mouse);
    }
}

TEST_CASE("keyboard messages are forwarded, except our Alt+Enter", "[input_map]") {
    CHECK(classify(kWmKeyDown, 'A') == Forward::Keyboard);
    CHECK(classify(kWmKeyUp, 'A') == Forward::Keyboard);
    CHECK(classify(kWmChar, 'a') == Forward::Keyboard);
    CHECK(classify(kWmSysKeyDown, 'A') == Forward::Keyboard);
    CHECK(classify(kWmSysKeyUp, 'A') == Forward::Keyboard);
    CHECK(classify(kWmSysChar, 'a') == Forward::Keyboard);
    CHECK(classify(kWmSysKeyDown, kVkReturn) == Forward::None);
    CHECK(classify(kWmSysKeyUp, kVkReturn) == Forward::None);
    CHECK(classify(kWmSysChar, '\r') == Forward::None);
}

TEST_CASE("other messages are not forwarded", "[input_map]") {
    CHECK(classify(0x000F /* WM_PAINT */, 0) == Forward::None);
    CHECK(classify(kWmActivate, 0) == Forward::None);
}

TEST_CASE("mouse buttons are recognised by virtual-key code", "[input_map]") {
    for (int vk : {kVkLButton, kVkRButton, kVkMButton, kVkXButton1, kVkXButton2}) {
        CHECK(is_mouse_button(vk));
    }
    CHECK_FALSE(is_mouse_button(0x03)); // VK_CANCEL
    CHECK_FALSE(is_mouse_button('A'));
}

TEST_CASE("physical mouse buttons are reported only over the focused presenter", "[input_map]") {
    CHECK(report_button(true, true));
    CHECK_FALSE(report_button(true, false));
    CHECK_FALSE(report_button(false, true));
    CHECK_FALSE(report_button(false, false));
}

TEST_CASE("deactivation is reported to the game as activation", "[input_map]") {
    CHECK(filter_activation(kWmActivate, kWaInactive) == kWaActive);
    CHECK(filter_activation(kWmActivate, 0x00010000u) == 0x00010001u); // inactive + minimised
    CHECK(filter_activation(kWmActivate, 2) == 2u);                    // WA_CLICKACTIVE
    CHECK(filter_activation(kWmActivateApp, 0) == 1u);
    CHECK(filter_activation(kWmActivateApp, 1) == 1u);
    CHECK(filter_activation(kWmKeyDown, 0) == 0u);
}

TEST_CASE("only a fresh Alt+Enter press toggles borderless", "[input_map]") {
    using namespace hr::core::win;
    const std::intptr_t alt = std::intptr_t{1} << 29;
    const std::intptr_t repeat = std::intptr_t{1} << 30;
    CHECK(hr::core::toggles_borderless(kWmSysKeyDown, kVkReturn, alt));
    CHECK_FALSE(hr::core::toggles_borderless(kWmSysKeyDown, kVkReturn, alt | repeat));
    CHECK_FALSE(hr::core::toggles_borderless(kWmSysKeyUp, kVkReturn, alt));
    CHECK_FALSE(hr::core::toggles_borderless(kWmKeyDown, kVkReturn, 0));
    CHECK_FALSE(hr::core::toggles_borderless(kWmSysKeyDown, 'A', alt));
    CHECK_FALSE(hr::core::toggles_borderless(kWmSysKeyDown, kVkReturn, 0));
}

TEST_CASE("the game does not translate forwarded key presses while the presenter runs",
          "[input_map]") {
    // The presenter already forwards the WM_CHAR/WM_SYSCHAR it made from the real keyboard
    // state; a second translation in the game doubled every typed character (A2.3 smoke test).
    CHECK(skip_translate(true, kWmKeyDown));
    CHECK(skip_translate(true, kWmSysKeyDown));
    CHECK_FALSE(skip_translate(true, kWmKeyUp));
    CHECK_FALSE(skip_translate(true, kWmMouseMove));
    CHECK_FALSE(skip_translate(false, kWmKeyDown));
    CHECK_FALSE(skip_translate(false, kWmSysKeyDown));
}

TEST_CASE("background = run: the game is always told it is active", "[input_map]") {
    for (bool app_active : {true, false}) {
        INFO(app_active);
        CHECK(game_activation(Background::Run, kWmActivate, kWaInactive, app_active) == kWaActive);
        CHECK(game_activation(Background::Run, kWmActivateApp, 0, app_active) == 1u);
        CHECK(game_activation(Background::Run, kWmActivate, 2, app_active) == 2u);
    }
}

TEST_CASE("background = pause: the game follows the application's activation", "[input_map]") {
    // Active: deactivations caused inside our process (a game dialog) are hidden from the game.
    CHECK(game_activation(Background::Pause, kWmActivate, kWaInactive, true) == kWaActive);
    CHECK(game_activation(Background::Pause, kWmActivateApp, 0, true) == 1u);
    CHECK(game_activation(Background::Pause, kWmActivate, 2, true) == 2u); // WA_CLICKACTIVE
    // Inactive: every activation message says inactive; the minimised flag (high word) stays.
    CHECK(game_activation(Background::Pause, kWmActivate, kWaActive, false) == kWaInactive);
    CHECK(game_activation(Background::Pause, kWmActivate, 0x00010002u, false) == 0x00010000u);
    CHECK(game_activation(Background::Pause, kWmActivateApp, 1, false) == 0u);
}

TEST_CASE("other messages pass through game_activation unchanged", "[input_map]") {
    for (auto background : {Background::Run, Background::Pause}) {
        CHECK(game_activation(background, kWmKeyDown, 7, false) == 7u);
        CHECK(game_activation(background, kWmKeyDown, 7, true) == 7u);
    }
}

TEST_CASE("the game is held only when paused, unfocused and told so", "[input_map]") {
    CHECK(hold_game(Background::Pause, true, false, true, false));
    CHECK_FALSE(hold_game(Background::Run, true, false, true, false));    // run mode
    CHECK_FALSE(hold_game(Background::Pause, false, false, true, false)); // presenter gone
    CHECK_FALSE(hold_game(Background::Pause, true, true, true, false));   // focused again
    CHECK_FALSE(hold_game(Background::Pause, true, false, false, false)); // not yet told
    CHECK_FALSE(hold_game(Background::Pause, true, false, true, true));   // closing
}

TEST_CASE("the game is told inactive once its WM_ACTIVATEAPP handler has returned", "[input_map]") {
    ActivationTold told;
    CHECK_FALSE(told.inactive());
    told.begin(true);
    CHECK_FALSE(told.inactive()); // still in the game's handler: its music may still play
    told.end();
    CHECK(told.inactive());
    told.begin(false);
    CHECK(told.inactive());
    told.end();
    CHECK_FALSE(told.inactive());
}

TEST_CASE("a nested WM_ACTIVATEAPP does not change what the game was told (#10)", "[input_map]") {
    ActivationTold told;
    // Inactive inside an active handler: the outer handler resumes the music after the inner one.
    told.begin(false);
    told.begin(true);
    told.end();
    CHECK_FALSE(told.inactive()); // not one message too early
    told.end();
    CHECK_FALSE(told.inactive());

    // Active inside an inactive handler: the outer handler pauses the music after the inner one.
    told.begin(true);
    told.begin(false);
    told.end();
    CHECK_FALSE(told.inactive()); // the outer handler has not returned yet
    told.end();
    CHECK(told.inactive());

    // Two deep, then back out.
    told.begin(false);
    told.begin(true);
    told.begin(false);
    told.end();
    told.end();
    CHECK(told.inactive()); // unchanged until the outermost handler returns
    told.end();
    CHECK_FALSE(told.inactive());
}

TEST_CASE("the hidden game window never enters keyboard menu mode (#7)", "[input_map]") {
    CHECK(blocks_menu_mode(true, kWmSysCommand, kScKeyMenu));
    CHECK(blocks_menu_mode(true, kWmSysCommand, kScKeyMenu | 0x0002)); // low four bits are Windows'
    CHECK_FALSE(blocks_menu_mode(false, kWmSysCommand, kScKeyMenu));   // vanilla: its menu works
    CHECK_FALSE(blocks_menu_mode(true, kWmSysCommand, 0xF060u));       // SC_CLOSE still closes
    CHECK_FALSE(blocks_menu_mode(true, kWmKeyDown, kScKeyMenu));
}

TEST_CASE("an unmatched end of a WM_ACTIVATEAPP handler changes nothing", "[input_map]") {
    ActivationTold told;
    told.end();
    CHECK_FALSE(told.inactive());
    told.begin(true);
    told.end();
    CHECK(told.inactive()); // the stray end did not leave the depth below zero
}
