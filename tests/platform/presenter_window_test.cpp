#include "platform/dpi_context.h"
#include "platform/presenter_window.h"
#include "platform/window_subclass.h"
#include "test_window.h"

#include <catch2/catch_test_macros.hpp>

#include <cstdlib>
#include <optional>
#include <vector>

namespace {

struct FakeInput final : hr::platform::PresenterInput {
    struct Mouse {
        UINT msg;
        POINT client;
    };
    std::vector<Mouse> mouse;
    std::vector<UINT> keys;
    bool closed = false;

    void on_mouse(UINT msg, WPARAM, POINT client) override { mouse.push_back({msg, client}); }
    WPARAM handled_key = 0; // on_key reports this virtual key as handled
    bool on_key(UINT msg, WPARAM wparam, LPARAM) override {
        keys.push_back(msg);
        return handled_key != 0 && wparam == handled_key;
    }
    void on_close() override { closed = true; }
    int ticks = 0;
    void on_tick() override { ++ticks; }
    HCURSOR shown = nullptr;
    HCURSOR cursor() override { return shown; }
    std::vector<bool> activations;
    void on_app_activation(bool active) override { activations.push_back(active); }
};

} // namespace

TEST_CASE("the presenter window has exactly the requested client size", "[presenter_window]") {
    FakeInput input;
    hr::platform::PresenterWindow window(input, {640, 480}, "test");
    REQUIRE(window.hwnd() != nullptr);
    RECT client{};
    GetClientRect(window.hwnd(), &client);
    CHECK(client.right == 640);
    CHECK(client.bottom == 480);
}

TEST_CASE("the presenter window reports mouse, keyboard and close", "[presenter_window]") {
    FakeInput input;
    hr::platform::PresenterWindow window(input, {640, 480}, "test");

    SendMessageA(window.hwnd(), WM_MOUSEMOVE, 0, MAKELPARAM(10, 20));
    SendMessageA(window.hwnd(), WM_LBUTTONDOWN, MK_LBUTTON, MAKELPARAM(11, 21));
    REQUIRE(input.mouse.size() == 2);
    CHECK(input.mouse[0].msg == WM_MOUSEMOVE);
    CHECK(input.mouse[0].client.x == 10);
    CHECK(input.mouse[0].client.y == 20);
    CHECK(input.mouse[1].msg == WM_LBUTTONDOWN);

    SendMessageA(window.hwnd(), WM_KEYDOWN, 'A', 0);
    SendMessageA(window.hwnd(), WM_CHAR, 'a', 0);
    CHECK(input.keys == std::vector<UINT>{WM_KEYDOWN, WM_CHAR});

    SendMessageA(window.hwnd(), WM_CLOSE, 0, 0);
    CHECK(input.closed);
    CHECK(IsWindow(window.hwnd()));
}

TEST_CASE("mouse wheel positions arrive in client coordinates", "[presenter_window]") {
    FakeInput input;
    hr::platform::PresenterWindow window(input, {640, 480}, "test");
    POINT screen{30, 40};
    ClientToScreen(window.hwnd(), &screen);
    SendMessageA(window.hwnd(), WM_MOUSEWHEEL, MAKEWPARAM(0, WHEEL_DELTA),
                 MAKELPARAM(static_cast<WORD>(screen.x), static_cast<WORD>(screen.y)));
    REQUIRE(input.mouse.size() == 1);
    CHECK(input.mouse[0].client.x == 30);
    CHECK(input.mouse[0].client.y == 40);
}

namespace {
RECT work_area_of(HWND window) {
    MONITORINFO monitor{};
    monitor.cbSize = sizeof monitor;
    GetMonitorInfoA(MonitorFromWindow(window, MONITOR_DEFAULTTOPRIMARY), &monitor);
    return monitor.rcWork;
}
} // namespace

TEST_CASE("the presenter window is resizable and reports its client size", "[presenter_window]") {
    FakeInput input;
    hr::platform::PresenterWindow window(input, {640, 480}, "test");
    const LONG_PTR style = GetWindowLongPtrA(window.hwnd(), GWL_STYLE);
    CHECK((style & WS_THICKFRAME) != 0);
    CHECK((style & WS_MAXIMIZEBOX) != 0);
    CHECK(window.client_size() == hr::core::Size{640, 480});

    RECT frame{0, 0, 700, 500};
    AdjustWindowRect(&frame, static_cast<DWORD>(style), FALSE);
    SetWindowPos(window.hwnd(), nullptr, 0, 0, frame.right - frame.left, frame.bottom - frame.top,
                 SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
    CHECK(window.client_size() == hr::core::Size{700, 500});
}

TEST_CASE("the presenter window is centred on the work area", "[presenter_window]") {
    FakeInput input;
    hr::platform::PresenterWindow window(input, {400, 300}, "test");
    RECT r{};
    GetWindowRect(window.hwnd(), &r);
    const RECT work = work_area_of(window.hwnd());
    CHECK(std::abs((r.left + r.right) - (work.left + work.right)) <= 1);
    CHECK(std::abs((r.top + r.bottom) - (work.top + work.bottom)) <= 1);
}

TEST_CASE("a client size larger than the work area is shrunk to fit, keeping its aspect",
          "[presenter_window]") {
    FakeInput input;
    hr::platform::PresenterWindow window(input, {40000, 30000}, "test");
    RECT r{};
    GetWindowRect(window.hwnd(), &r);
    const RECT work = work_area_of(window.hwnd());
    CHECK(r.left >= work.left);
    CHECK(r.top >= work.top);
    CHECK(r.right <= work.right);
    CHECK(r.bottom <= work.bottom);
    const hr::core::Size client = window.client_size();
    CHECK(std::abs(client.width * 3 - client.height * 4) <= 4);
}

TEST_CASE("the presenter window cannot be made smaller than the minimum client size",
          "[presenter_window]") {
    FakeInput input;
    hr::platform::PresenterWindow window(input, {640, 480}, "test");
    SetWindowPos(window.hwnd(), nullptr, 0, 0, 50, 50, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
    CHECK(window.client_size().width >= hr::platform::kMinClient.width);
    CHECK(window.client_size().height >= hr::platform::kMinClient.height);
}

TEST_CASE("the presenter window ticks while it is being moved or resized", "[presenter_window]") {
    FakeInput input;
    hr::platform::PresenterWindow window(input, {640, 480}, "test");
    SendMessageA(window.hwnd(), WM_ENTERSIZEMOVE, 0, 0);
    for (int i = 0; i < 200 && input.ticks == 0; ++i) {
        hr::test::pump();
        Sleep(5);
    }
    CHECK(input.ticks > 0);

    SendMessageA(window.hwnd(), WM_EXITSIZEMOVE, 0, 0);
    hr::test::pump();
    const int after_exit = input.ticks;
    for (int i = 0; i < 20; ++i) {
        hr::test::pump();
        Sleep(5);
    }
    CHECK(input.ticks == after_exit);
}
namespace {
RECT monitor_of(HWND window) {
    MONITORINFO monitor{};
    monitor.cbSize = sizeof monitor;
    GetMonitorInfoA(MonitorFromWindow(window, MONITOR_DEFAULTTOPRIMARY), &monitor);
    return monitor.rcMonitor;
}
bool same(const RECT& a, const RECT& b) {
    return a.left == b.left && a.top == b.top && a.right == b.right && a.bottom == b.bottom;
}
} // namespace

TEST_CASE("borderless covers the monitor and leaving it restores the window",
          "[presenter_window]") {
    FakeInput input;
    hr::platform::PresenterWindow window(input, {640, 480}, "test");
    window.show();
    RECT before{};
    GetWindowRect(window.hwnd(), &before);

    window.set_borderless(true);
    CHECK(window.borderless());
    RECT r{};
    GetWindowRect(window.hwnd(), &r);
    CHECK(same(r, monitor_of(window.hwnd())));
    CHECK((GetWindowLongPtrA(window.hwnd(), GWL_STYLE) & WS_CAPTION) == 0);

    window.set_borderless(false);
    CHECK_FALSE(window.borderless());
    GetWindowRect(window.hwnd(), &r);
    CHECK(same(r, before));
    CHECK((GetWindowLongPtrA(window.hwnd(), GWL_STYLE) & WS_CAPTION) == WS_CAPTION);
}

TEST_CASE("Alt+Enter toggles borderless and is not passed on as a key", "[presenter_window]") {
    FakeInput input;
    hr::platform::PresenterWindow window(input, {640, 480}, "test");
    window.show();
    const LPARAM alt = LPARAM{1} << 29;
    SendMessageA(window.hwnd(), WM_SYSKEYDOWN, VK_RETURN, alt);
    CHECK(window.borderless());
    SendMessageA(window.hwnd(), WM_SYSKEYDOWN, VK_RETURN, alt | (LPARAM{1} << 30));
    CHECK(window.borderless()); // auto-repeat does not toggle back
    SendMessageA(window.hwnd(), WM_SYSKEYDOWN, VK_RETURN, alt);
    CHECK_FALSE(window.borderless());
    CHECK(input.keys == std::vector<UINT>{WM_SYSKEYDOWN}); // only the auto-repeat, which a2 drops
}

namespace {
// The WM_SYSCOMMAND codes DefWindowProc sends (SC_KEYMENU) or posts (SC_CLOSE) for system keys.
// Recorded and not passed on, so no modal menu loop starts and the window does not close.
struct SysCommands {
    std::vector<WPARAM> seen;
    hr::platform::Subclass subclass;
    explicit SysCommands(HWND window)
        : subclass(window, [this](HWND w, UINT msg, WPARAM wparam, LPARAM lparam, WNDPROC next) {
              if (msg == WM_SYSCOMMAND) {
                  seen.push_back(wparam & 0xFFF0);
                  return LRESULT{0};
              }
              return CallWindowProcA(next, w, msg, wparam, lparam);
          }) {}
    const std::vector<WPARAM>& after_posted() {
        MSG msg;
        while (PeekMessageA(&msg, nullptr, 0, 0, PM_REMOVE)) {
            DispatchMessageA(&msg);
        }
        return seen;
    }
};
} // namespace

TEST_CASE("a system key the input handles does not reach DefWindowProc", "[presenter_window]") {
    FakeInput input;
    hr::platform::PresenterWindow window(input, {640, 480}, "test");
    window.show();
    SysCommands commands(window.hwnd());
    const LPARAM up = (LPARAM{1} << 30) | (LPARAM{1} << 31);

    SECTION("an F10 the input does not handle opens the menu (the check below can fail)") {
        SendMessageA(window.hwnd(), WM_SYSKEYDOWN, VK_F10, 0);
        SendMessageA(window.hwnd(), WM_SYSKEYUP, VK_F10, up);
        CHECK(commands.after_posted() == std::vector<WPARAM>{SC_KEYMENU});
    }
    SECTION("an F10 the input handles (screenshot_key = F10) does not") {
        input.handled_key = VK_F10;
        SendMessageA(window.hwnd(), WM_SYSKEYDOWN, VK_F10, 0);
        SendMessageA(window.hwnd(), WM_SYSKEYUP, VK_F10, up);
        CHECK(commands.after_posted().empty());
        CHECK(input.keys == std::vector<UINT>{WM_SYSKEYDOWN, WM_SYSKEYUP});
    }
    SECTION("Alt+F4 still closes the window while another key is handled") {
        input.handled_key = VK_F10;
        SendMessageA(window.hwnd(), WM_SYSKEYDOWN, VK_F4, LPARAM{1} << 29);
        CHECK(commands.after_posted() == std::vector<WPARAM>{SC_CLOSE});
    }
}

TEST_CASE("the presenter window is per-monitor DPI aware even from a DPI-unaware thread",
          "[presenter_window]") {
    hr::platform::ScopedDpiContext unaware(DPI_AWARENESS_CONTEXT_UNAWARE);
    FakeInput input;
    hr::platform::PresenterWindow window(input, {640, 480}, "test");
    CHECK(GetAwarenessFromDpiAwarenessContext(GetWindowDpiAwarenessContext(window.hwnd())) ==
          DPI_AWARENESS_PER_MONITOR_AWARE);
    CHECK(GetAwarenessFromDpiAwarenessContext(GetThreadDpiAwarenessContext()) ==
          DPI_AWARENESS_UNAWARE);
    CHECK(window.client_size() == hr::core::Size{640, 480});
}

namespace {
HCURSOR system_cursor(int id) { return LoadCursorA(nullptr, MAKEINTRESOURCEA(id)); }
constexpr int kArrow = 32512; // IDC_ARROW
constexpr int kCross = 32515; // IDC_CROSS
} // namespace

TEST_CASE("over the client area the window shows the input's cursor; nullptr shows none",
          "[presenter_window]") {
    FakeInput input;
    hr::platform::PresenterWindow window(input, {640, 480}, "test");
    const auto ask = [&] {
        SendMessageA(window.hwnd(), WM_SETCURSOR, reinterpret_cast<WPARAM>(window.hwnd()),
                     MAKELPARAM(HTCLIENT, WM_MOUSEMOVE));
    };
    input.shown = system_cursor(kCross);
    ask();
    CHECK(GetCursor() == system_cursor(kCross));
    input.shown = nullptr;
    ask();
    CHECK(GetCursor() == nullptr);
    SetCursor(system_cursor(kArrow));
}

namespace {
struct CursorSeen {
    bool in_client = false;
    HCURSOR shown = nullptr; // what refresh_cursor left, starting from the arrow
};

bool cursor_is_at(POINT at) {
    POINT now{};
    return GetCursorPos(&now) && now.x == at.x && now.y == at.y;
}

// Puts the real cursor at `at` and asks the window about it. The real cursor, and the windows
// under it, are shared with the user and every other program, another test run's topmost window
// included, so an attempt counts only when the cursor stayed at `at` and the window under it
// stayed `under` (any window, when nullptr) while it ran. Empty when no attempt counted.
std::optional<CursorSeen> seen_at(hr::platform::PresenterWindow& window, POINT at, HWND under) {
    for (int attempt = 0; attempt < 20; ++attempt) {
        if (attempt > 0) {
            Sleep(50);
        }
        if (!SetCursorPos(at.x, at.y) || !cursor_is_at(at)) {
            continue;
        }
        const HWND before = WindowFromPoint(at);
        if (under != nullptr && before != under) {
            continue;
        }
        CursorSeen seen;
        seen.in_client = hr::platform::cursor_in_client(window.hwnd());
        SetCursor(system_cursor(kArrow));
        window.refresh_cursor();
        seen.shown = GetCursor();
        if (cursor_is_at(at) && WindowFromPoint(at) == before) {
            return seen;
        }
    }
    return std::nullopt;
}
} // namespace

TEST_CASE("cursor_in_client and refresh_cursor follow the real cursor", "[presenter_window]") {
    FakeInput input;
    input.shown = system_cursor(kCross);
    hr::platform::PresenterWindow window(input, {320, 240}, "test");
    window.show();
    SetWindowPos(window.hwnd(), HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    POINT saved{};
    GetCursorPos(&saved);
    POINT inside{160, 120};
    ClientToScreen(window.hwnd(), &inside);
    RECT frame{};
    GetWindowRect(window.hwnd(), &frame);
    const POINT outside{frame.left - 10, frame.top - 10};

    const auto in = seen_at(window, inside, window.hwnd());
    const auto out = seen_at(window, outside, nullptr);
    SetCursorPos(saved.x, saved.y);
    if (!in || !out) {
        SKIP("the real cursor cannot be moved, or would not stay put, on this desktop");
    }
    CHECK(in->in_client);
    CHECK(in->shown == system_cursor(kCross));
    CHECK_FALSE(out->in_client);
    CHECK(out->shown == system_cursor(kArrow));
}

TEST_CASE("thread_in_this_process tells our threads from others", "[presenter_window]") {
    CHECK(hr::platform::thread_in_this_process(GetCurrentThreadId()));
    CHECK_FALSE(hr::platform::thread_in_this_process(0));

    STARTUPINFOA startup{};
    startup.cb = sizeof startup;
    PROCESS_INFORMATION child{};
    char command[] = "cmd.exe /c exit";
    REQUIRE(CreateProcessA(nullptr, command, nullptr, nullptr, FALSE,
                           CREATE_SUSPENDED | CREATE_NO_WINDOW, nullptr, nullptr, &startup,
                           &child));
    CHECK_FALSE(hr::platform::thread_in_this_process(child.dwThreadId));
    TerminateProcess(child.hProcess, 0);
    CloseHandle(child.hThread);
    CloseHandle(child.hProcess);
}

TEST_CASE("the presenter window reports the application's activation", "[presenter_window]") {
    FakeInput input;
    hr::platform::PresenterWindow window(input, {640, 480}, "test");
    SendMessageA(window.hwnd(), WM_ACTIVATEAPP, TRUE, 0);
    // Focus moved to a window of our own process (a game dialog): still active.
    SendMessageA(window.hwnd(), WM_ACTIVATEAPP, FALSE, static_cast<LPARAM>(GetCurrentThreadId()));
    // Focus moved to another application (thread id 0 = none of ours).
    SendMessageA(window.hwnd(), WM_ACTIVATEAPP, FALSE, 0);
    CHECK(input.activations == std::vector<bool>{true, true, false});
}
