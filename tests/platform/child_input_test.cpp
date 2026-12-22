#include "platform/child_input.h"
#include "platform/hidden_window.h"
#include "test_window.h"

#include <catch2/catch_test_macros.hpp>
#include <thread>

using namespace hr::platform;

namespace {

struct Tree {
    HWND root = hr::test::make_window(100, 100, 300, 200);
    HWND a = hr::test::make_window(50, 40, 100, 80, root);
    HWND b = hr::test::make_window(10, 10, 30, 30, a);
    Tree() { hr::test::pump(); }
    ~Tree() { DestroyWindow(root); }
};

bool got(HWND window, UINT msg, WPARAM wparam, LPARAM lparam) {
    for (const auto& m : hr::test::received()[window]) {
        if (m.msg == msg && m.wparam == wparam && m.lparam == lparam) {
            return true;
        }
    }
    return false;
}

} // namespace

TEST_CASE("deepest_child_at descends to the innermost visible child", "[child_input]") {
    Tree tree;
    auto hit = deepest_child_at(tree.root, {65, 55});
    CHECK(hit.window == tree.b);
    CHECK(hit.point.x == 5);
    CHECK(hit.point.y == 5);

    hit = deepest_child_at(tree.root, {55, 45});
    CHECK(hit.window == tree.a);
    CHECK(hit.point.x == 5);

    hit = deepest_child_at(tree.root, {5, 5});
    CHECK(hit.window == tree.root);

    ShowWindow(tree.b, SW_HIDE);
    CHECK(deepest_child_at(tree.root, {65, 55}).window == tree.a);
}

TEST_CASE("post_mouse delivers child-relative coordinates to the child under the point",
          "[child_input]") {
    Tree tree;
    post_mouse(tree.root, WM_LBUTTONDOWN, MK_LBUTTON, {65, 55});
    hr::test::pump();
    CHECK(got(tree.b, WM_LBUTTONDOWN, MK_LBUTTON, MAKELPARAM(5, 5)));
}

TEST_CASE("post_mouse goes to the window holding mouse capture", "[child_input]") {
    Tree tree;
    SetCapture(tree.a);
    post_mouse(tree.root, WM_MOUSEMOVE, 0, {65, 55});
    hr::test::pump();
    ReleaseCapture();
    CHECK(got(tree.a, WM_MOUSEMOVE, 0, MAKELPARAM(15, 15)));
}

TEST_CASE("post_key goes to the window with keyboard focus", "[child_input]") {
    Tree tree;
    SetFocus(tree.b);
    post_key(tree.root, WM_CHAR, 'x', 1);
    hr::test::pump();
    CHECK(got(tree.b, WM_CHAR, 'x', 1));
}

TEST_CASE("children are found and reached when the root window is hidden", "[child_input]") {
    // Regression (A2.1 smoke test): ChildWindowFromPointEx finds nothing under a layered alpha-0
    // parent, so every forwarded click landed on the hidden main window instead of its children.
    Tree tree;
    RECT area{};
    SystemParametersInfoA(SPI_GETWORKAREA, 0, &area, 0);
    const HiddenState hidden = hide_window(tree.root, area);

    const auto hit = deepest_child_at(tree.root, {65, 55});
    CHECK(hit.window == tree.b);
    CHECK(hit.point.x == 5);
    CHECK(hit.point.y == 5);

    CHECK(post_mouse(tree.root, WM_LBUTTONDOWN, MK_LBUTTON, {65, 55}) == tree.b);
    hr::test::pump();
    CHECK(got(tree.b, WM_LBUTTONDOWN, MK_LBUTTON, MAKELPARAM(5, 5)));
    unhide_window(tree.root, hidden);
}

namespace {
// Glue's part in these tests: answers send_set_cursor's message as the wing32 subclass does.
SetCursorAnswer g_answer;
int g_answers = 0;
DWORD g_answered_on = 0;
WNDPROC g_root_proc = nullptr;

LRESULT CALLBACK answering_proc(HWND window, UINT msg, WPARAM wparam, LPARAM lparam) {
    if (msg == set_cursor_message()) {
        g_answer = answer_set_cursor(wparam, lparam);
        g_answered_on = GetCurrentThreadId();
        ++g_answers;
        return 0;
    }
    return CallWindowProcA(g_root_proc, window, msg, wparam, lparam);
}

void answer_in(HWND root) {
    g_answer = {};
    g_answers = 0;
    g_answered_on = 0;
    g_root_proc = reinterpret_cast<WNDPROC>(
        SetWindowLongPtrA(root, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(&answering_proc)));
}

HCURSOR arrow() { return LoadCursorA(nullptr, MAKEINTRESOURCEA(32512)); }
} // namespace

TEST_CASE("send_set_cursor asks the child under the point, as Windows does before a click",
          "[child_input]") {
    Tree tree;
    answer_in(tree.root);
    // (65,55) in root is inside b: a starts at (50,40), b at (10,10) in a.
    const HWND target = send_set_cursor(tree.root, POINT{65, 55}, WM_LBUTTONDOWN);
    CHECK(target == tree.b);
    hr::test::pump();
    CHECK(got(tree.b, WM_SETCURSOR, reinterpret_cast<WPARAM>(tree.b),
              MAKELPARAM(HTCLIENT, WM_LBUTTONDOWN)));
    CHECK(g_answers == 1);
    CHECK(g_answer.window == tree.b);
    CHECK(g_answer.class_cursor == arrow());
}

TEST_CASE("send_set_cursor sends nothing while a window has mouse capture", "[child_input]") {
    Tree tree;
    answer_in(tree.root);
    SetCapture(tree.a);
    CHECK(send_set_cursor(tree.root, POINT{65, 55}, WM_MOUSEMOVE) == nullptr);
    ReleaseCapture();
    hr::test::pump();
    CHECK(g_answers == 0);
}

TEST_CASE("the game thread reads the class cursor before a click can close the window",
          "[child_input]") {
    // Issue #9: the presenter read the class cursor itself once the game had handled
    // WM_SETCURSOR. By then the click posted after it could be closing the screen on the game
    // thread, and USER32 read the class of the dying window: first-chance access violations in
    // GetClassLongA, and no cursor (0 for a closed window).
    const HANDLE ready = CreateEventA(nullptr, TRUE, FALSE, nullptr);
    HWND root = nullptr;
    HWND child = nullptr;
    DWORD game_thread = 0;
    std::thread game([&] {
        game_thread = GetCurrentThreadId();
        root = hr::test::make_window(100, 100, 300, 200);
        child = hr::test::make_window(50, 40, 100, 80, root);
        answer_in(root);
        SetEvent(ready);
        MSG msg;
        while (GetMessageA(&msg, nullptr, 0, 0) > 0) {
            DispatchMessageA(&msg);
            if (msg.message == WM_LBUTTONUP) {
                DestroyWindow(root); // the game closes the screen on the click
                PostQuitMessage(0);
            }
        }
    });
    WaitForSingleObject(ready, INFINITE);
    CHECK(send_set_cursor(root, POINT{55, 45}, WM_LBUTTONUP) == child);
    post_mouse(root, WM_LBUTTONUP, 0, POINT{55, 45});
    game.join();
    CloseHandle(ready);
    CHECK_FALSE(IsWindow(child));
    CHECK(g_answers == 1);
    CHECK(g_answered_on == game_thread);
    CHECK(g_answer.window == child);
    CHECK(g_answer.class_cursor == arrow());
}

TEST_CASE("answer_set_cursor leaves the class of another thread's window alone", "[child_input]") {
    // Only the thread that owns a window can read its class without racing its DestroyWindow.
    const HANDLE ready = CreateEventA(nullptr, TRUE, FALSE, nullptr);
    HWND window = nullptr;
    bool got_set_cursor = false;
    std::thread other([&] {
        window = hr::test::make_window(0, 0, 50, 50);
        SetEvent(ready);
        MSG msg;
        while (GetMessageA(&msg, nullptr, 0, 0) > 0) {
            DispatchMessageA(&msg);
        }
        got_set_cursor =
            got(window, WM_SETCURSOR, reinterpret_cast<WPARAM>(window), MAKELPARAM(HTCLIENT, 0));
        DestroyWindow(window);
    });
    WaitForSingleObject(ready, INFINITE);
    const SetCursorAnswer answer =
        answer_set_cursor(reinterpret_cast<WPARAM>(window), MAKELPARAM(HTCLIENT, 0));
    PostThreadMessageA(GetThreadId(other.native_handle()), WM_QUIT, 0, 0);
    other.join();
    CloseHandle(ready);
    CHECK(answer.window == window);
    CHECK(answer.class_cursor == nullptr);
    CHECK(got_set_cursor); // still sent, asynchronously, to its own thread
}
