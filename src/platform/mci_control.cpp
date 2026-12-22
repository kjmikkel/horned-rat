#include "platform/mci_control.h"

namespace hr::platform {

bool MciControl::pause_if_playing(std::uintptr_t id) {
    const auto device = static_cast<MCIDEVICEID>(id);
    MCI_STATUS_PARMS status{};
    status.dwItem = MCI_STATUS_MODE;
    // WINMS takes the callback of any command as the window to notify when the tune ends.
    status.dwCallback = tracker_.last_play(device).callback;
    return send_(device, MCI_STATUS, MCI_STATUS_ITEM, reinterpret_cast<DWORD_PTR>(&status)) == 0 &&
           status.dwReturn == MCI_MODE_PLAY && send_(device, MCI_PAUSE, 0, 0) == 0;
}

void MciControl::resume(std::uintptr_t id) {
    const auto device = static_cast<MCIDEVICEID>(id);
    if (layer_ == MciLayer::Winms) {
        // Its MCI_PLAY does nothing to a paused tune, yet reports success. The notification the
        // game asked for is still set.
        send_(device, MCI_RESUME, 0, 0);
        return;
    }
    // WINMM's sequencer has no MCI_RESUME, and its pause ended the notification.
    const core::MciTracker::Play play = tracker_.last_play(device);
    MCI_PLAY_PARMS params{};
    params.dwCallback = play.callback;
    send_(device, MCI_PLAY, play.notify ? MCI_NOTIFY : 0, reinterpret_cast<DWORD_PTR>(&params));
}

} // namespace hr::platform
