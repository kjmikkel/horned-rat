#include "wing32/battle_view.h"

#include "core/zoom_out.h"
#include "platform/log.h"
#include "platform/sha256.h"
#include "platform/window_subclass.h"
#include "wing32/rl_shadow.h"
#include "wing32/runtime.h"
#include "wing32/zoom.h"

#include <atomic>
#include <memory>
#include <optional>

namespace hr::wing32::battle_view {
namespace {

enum class State { Unresolved, Off, On };

State g_state = State::Unresolved;
std::optional<core::GamefLayout> g_layout;
std::uintptr_t g_base = 0;
HWND g_view = nullptr;
std::unique_ptr<platform::Subclass> g_subclass;
std::atomic<std::uintptr_t> g_data{0};

void off(const std::string& why) {
    g_state = State::Off;
    platform::log("battle view: off, " + why);
}

void resolve() {
    const HMODULE gamef = GetModuleHandleA("GAMEF.DLL");
    char path[MAX_PATH] = {};
    if (gamef == nullptr || GetModuleFileNameA(gamef, path, MAX_PATH) == 0) {
        off("GAMEF.DLL not loaded");
        return;
    }
    const auto hash = platform::sha256_file(path);
    g_layout = hash ? core::gamef_layout(*hash) : std::nullopt;
    if (!g_layout) {
        off("unknown GAMEF.DLL build (sha256 " + hash.value_or("?") + ")");
        return;
    }
    g_base = reinterpret_cast<std::uintptr_t>(gamef);
    g_state = State::On;
    platform::log("battle view: known GAMEF.DLL build");
}

} // namespace

void on_window_created(HWND window, const std::string& class_name) {
    if (class_name != "Map3DClass" || !core::battle_view_wanted(settings().config)) {
        return;
    }
    if (g_state == State::Unresolved) {
        resolve();
    }
    if (g_state != State::On) {
        return;
    }
    g_view = window;
    g_subclass = std::make_unique<platform::Subclass>(
        window, [](HWND hwnd, UINT msg, WPARAM wparam, LPARAM lparam, WNDPROC original) {
            if (msg == WM_DESTROY) {
                rl_shadow::on_view_destroyed();
                zoom::on_view_destroyed(hwnd);
                g_view = nullptr;
                g_data.store(0);
            }
            return CallWindowProcA(original, hwnd, msg, wparam, lparam);
        });
}

void before_blit(HDC dest, HDC src) {
    if (g_state != State::On || g_view == nullptr || WindowFromDC(dest) != g_view) {
        return;
    }
    const auto w = static_cast<std::uintptr_t>(GetWindowLongA(GetParent(g_view), 4));
    g_data.store(w);
    if (w == 0) {
        return;
    }
    zoom::on_view_blit(g_view, w);
    rl_shadow::on_view_blit(g_view, w, src);
}

const core::GamefLayout& layout() { return *g_layout; }

std::uintptr_t base() { return g_base; }

std::uintptr_t data() { return g_data.load(); }

} // namespace hr::wing32::battle_view
