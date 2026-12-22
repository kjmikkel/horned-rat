#include "core/input_map.h"

#include <catch2/catch_test_macros.hpp>

#include <windows.h>

// background = pause holds the game in its own PeekMessageA / GetMessageA (#7). The presenter
// forwards Alt to the hidden game window, which is its thread's active window; an Alt tap there
// becomes SC_KEYMENU, and USER32's modal menu loop then fetches and dispatches the thread's
// messages itself: the game's timer animations run on and the hold never comes.

static_assert(hr::core::win::kWmSysCommand ==
              static_cast<decltype(hr::core::win::kWmSysCommand)>(WM_SYSCOMMAND));
static_assert(hr::core::win::kScKeyMenu == SC_KEYMENU);

namespace {

struct MenuRun {
    bool entered_menu_loop = false;
    int timers_in_menu_loop = 0;
    int own_fetches = 0;
};

MenuRun g_run;
bool g_block = false;
bool g_in_menu_loop = false;

LRESULT CALLBACK menu_proc(HWND window, UINT msg, WPARAM wparam, LPARAM lparam) {
    if (g_block && hr::core::blocks_menu_mode(true, msg, wparam)) {
        return 0;
    }
    switch (msg) {
    case WM_ENTERMENULOOP:
        g_run.entered_menu_loop = true;
        g_in_menu_loop = true;
        break;
    case WM_EXITMENULOOP:
        g_in_menu_loop = false;
        break;
    case WM_TIMER:
        if (g_in_menu_loop && ++g_run.timers_in_menu_loop == 10) {
            EndMenu(); // the menu loop would otherwise wait for Esc or a click
        }
        return 0;
    default:
        break;
    }
    return DefWindowProcA(window, msg, wparam, lparam);
}

// An active (not foreground) hidden window gets a forwarded Alt tap while a 10 ms timer runs.
// Returns false if the window could not be made its thread's active window.
bool run_alt_tap(bool block) {
    static const bool registered = [] {
        WNDCLASSA wc{};
        wc.lpfnWndProc = menu_proc;
        wc.hInstance = GetModuleHandleA(nullptr);
        wc.lpszClassName = "HrMenuModeTest";
        return RegisterClassA(&wc) != 0;
    }();
    REQUIRE(registered);
    g_run = {};
    g_block = block;
    g_in_menu_loop = false;
    const HWND window = CreateWindowExA(0, "HrMenuModeTest", "", WS_OVERLAPPEDWINDOW, 0, 0, 200,
                                        100, nullptr, nullptr, GetModuleHandleA(nullptr), nullptr);
    REQUIRE(window != nullptr);
    SetActiveWindow(window);
    if (GetActiveWindow() != window) {
        DestroyWindow(window);
        return false;
    }
    SetTimer(window, 1, 10, nullptr);
    // Alt down and up as PresenterWindow forwards them (scan code 0x38, bit 29 = Alt held).
    PostMessageA(window, WM_SYSKEYDOWN, VK_MENU, 0x20380001);
    PostMessageA(window, WM_SYSKEYUP, VK_MENU, static_cast<LPARAM>(0xE0380001u));
    int own_timers = 0;
    MSG msg;
    while (own_timers < 10 && GetMessageA(&msg, window, 0, 0) > 0) {
        ++g_run.own_fetches;
        if (msg.message == WM_TIMER) {
            ++own_timers;
        }
        TranslateMessage(&msg);
        DispatchMessageA(&msg);
    }
    KillTimer(window, 1);
    DestroyWindow(window);
    return true;
}

} // namespace

TEST_CASE("a forwarded Alt tap runs the window's thread in USER32's menu loop", "[menu_mode]") {
    if (!run_alt_tap(false)) {
        SKIP("no active window on this desktop");
    }
    CHECK(g_run.entered_menu_loop);
    CHECK(g_run.timers_in_menu_loop == 10); // dispatched without the thread's own GetMessage
}

TEST_CASE("blocking SC_KEYMENU keeps the thread in its own message loop (#7)", "[menu_mode]") {
    if (!run_alt_tap(true)) {
        SKIP("no active window on this desktop");
    }
    CHECK_FALSE(g_run.entered_menu_loop);
    CHECK(g_run.timers_in_menu_loop == 0);
}
