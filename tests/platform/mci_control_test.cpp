#include "platform/mci_control.h"

#include <catch2/catch_test_macros.hpp>

using hr::core::MciTracker;
using hr::platform::MciControl;
using hr::platform::MciLayer;

namespace {

constexpr MCIDEVICEID kDevice = 1;
constexpr DWORD_PTR kGameWindow = 0x1234;

// One playing sequencer device, as each layer treats it.
struct Device {
    DWORD mode = MCI_MODE_PLAY;     // what MCI_STATUS reports
    bool sounding = true;           // what is heard
    DWORD_PTR notify = kGameWindow; // told when the tune ends; the game then repeats it
};
Device g_device;

DWORD_PTR callback_of(DWORD_PTR param) {
    return reinterpret_cast<const MCI_GENERIC_PARMS*>(param)->dwCallback;
}

void report_mode(DWORD_PTR param) {
    reinterpret_cast<MCI_STATUS_PARMS*>(param)->dwReturn = g_device.mode;
}

// GOG's WINMS.dll with a device it plays itself (read from its disassembly, issue #8):
// - any command with a parameter block replaces the window to notify;
// - MCI_PLAY starts only a tune that is not paused, but sets the mode and returns 0 either way;
// - MCI_RESUME plays a paused tune on.
MCIERROR WINAPI winms(MCIDEVICEID, UINT msg, DWORD_PTR, DWORD_PTR param) {
    if (param != 0) {
        g_device.notify = callback_of(param);
    }
    switch (msg) {
    case MCI_STATUS:
        report_mode(param);
        break;
    case MCI_PAUSE:
        g_device.mode = MCI_MODE_PAUSE;
        g_device.sounding = false;
        break;
    case MCI_PLAY:
        g_device.sounding = g_device.sounding || g_device.mode != MCI_MODE_PAUSE;
        g_device.mode = MCI_MODE_PLAY;
        break;
    case MCI_RESUME:
        g_device.sounding = g_device.sounding || g_device.mode == MCI_MODE_PAUSE;
        g_device.mode = MCI_MODE_PLAY;
        break;
    default:
        FAIL("unexpected command " << msg);
    }
    return 0;
}

// WINMM's sequencer: no MCI_RESUME, a pause ends the pending notification, and MCI_PLAY plays on
// from where it was paused with the notification it is given.
MCIERROR WINAPI winmm(MCIDEVICEID, UINT msg, DWORD_PTR flags, DWORD_PTR param) {
    switch (msg) {
    case MCI_STATUS:
        report_mode(param);
        return 0;
    case MCI_PAUSE:
        g_device = {MCI_MODE_PAUSE, false, 0};
        return 0;
    case MCI_PLAY:
        g_device = {MCI_MODE_PLAY, true, (flags & MCI_NOTIFY) != 0 ? callback_of(param) : 0};
        return 0;
    default:
        return MCIERR_UNSUPPORTED_FUNCTION;
    }
}

// WINMS with a device it does not play itself: everything goes on to WINMM.
MCIERROR WINAPI winms_passing_on(MCIDEVICEID device, UINT msg, DWORD_PTR flags, DWORD_PTR param) {
    return winmm(device, msg, flags, param);
}

void the_game_plays(MciTracker& tracker) {
    g_device = {};
    tracker.sent({0, MCI_OPEN, 0, 0, kDevice}, 0);
    tracker.sent({kDevice, MCI_PLAY, MCI_NOTIFY, kGameWindow, 0}, 0);
}

void check_held_and_back(MciLayer layer, hr::platform::MciSend send) {
    MciTracker tracker;
    the_game_plays(tracker);
    MciControl control(layer, send, tracker);
    CHECK(tracker.pause(control) == 1);
    CHECK_FALSE(g_device.sounding);
    tracker.resume(control);
    CHECK(g_device.sounding);
    CHECK(g_device.mode == MCI_MODE_PLAY);
    CHECK(g_device.notify == kGameWindow);
}

} // namespace

TEST_CASE("a tune WINMS plays is heard again after the hold, and still repeats", "[mci_control]") {
    check_held_and_back(MciLayer::Winms, &winms);
}

TEST_CASE("a tune WINMM plays is heard again after the hold, and still repeats", "[mci_control]") {
    check_held_and_back(MciLayer::Winmm, &winmm);
}

TEST_CASE("a device WINMS passes on is paused and resumed by WINMM alone", "[mci_control]") {
    MciTracker at_winms;
    MciTracker at_winmm;
    the_game_plays(at_winms);
    the_game_plays(at_winmm);
    MciControl winms_control(MciLayer::Winms, &winms_passing_on, at_winms);
    MciControl winmm_control(MciLayer::Winmm, &winmm, at_winmm);
    CHECK(at_winmm.pause(winmm_control) == 1);
    CHECK(at_winms.pause(winms_control) == 0);
    at_winmm.resume(winmm_control);
    at_winms.resume(winms_control);
    CHECK(g_device.sounding);
    CHECK(g_device.notify == kGameWindow);
}

TEST_CASE("asking a WINMS device that is not playing keeps its notification", "[mci_control]") {
    MciTracker tracker;
    the_game_plays(tracker);
    g_device.mode = MCI_MODE_STOP;
    g_device.sounding = false;
    MciControl control(MciLayer::Winms, &winms, tracker);
    CHECK(tracker.pause(control) == 0);
    CHECK(g_device.notify == kGameWindow);
}
