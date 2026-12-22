#pragma once

#include <windows.h>

namespace hr::platform {

struct ChildHit {
    HWND window = nullptr;
    POINT point{}; // in `window` client coordinates
};

// The innermost visible, enabled, non-transparent window under `root_client` (root client
// coordinates), which may be `root` itself.
ChildHit deepest_child_at(HWND root, POINT root_client);

// Posts a mouse message as if the real cursor were at `root_client`: to the window holding mouse
// capture on root's thread if there is one, else to the deepest child (needed by USER32's
// standard controls, A2 spec §5.2). WM_MOUSEWHEEL carries screen coordinates. Returns the window
// the message was posted to.
HWND post_mouse(HWND root, UINT msg, WPARAM wparam, POINT root_client);

// Windows sends WM_SETCURSOR to the window under the real cursor before each mouse message; under
// the presenter that is never a game window. This has root's thread send it to the deepest child
// under `root_client`, with HTCLIENT and `mouse_msg`: it sends set_cursor_message() to `root`
// without waiting (SendNotifyMessageA), and root's window procedure passes that on to
// answer_set_cursor. Like Windows, it sends nothing while a window of root's thread has mouse
// capture. Returns the child it is meant for, else nullptr.
HWND send_set_cursor(HWND root, POINT root_client, UINT mouse_msg);

// The message send_set_cursor sends to root (registered, so no game message has its number).
UINT set_cursor_message();

struct SetCursorAnswer {
    HWND window = nullptr;          // the child WM_SETCURSOR was sent to
    HCURSOR class_cursor = nullptr; // its class cursor after handling it; nullptr if unknown
};

// Root's window procedure, for set_cursor_message(): sends WM_SETCURSOR to the child and then
// reads its class cursor, both on the thread that owns the child. Read from another thread, the
// class of a window that thread is destroying can vanish under USER32 (first-chance access
// violations in GetClassLongA, issue #9). Another thread's window gets WM_SETCURSOR without
// waiting, and no class cursor.
SetCursorAnswer answer_set_cursor(WPARAM wparam, LPARAM lparam);

// Posts a keyboard message to the focus window of root's thread, else to `root`.
void post_key(HWND root, UINT msg, WPARAM wparam, LPARAM lparam);

} // namespace hr::platform
