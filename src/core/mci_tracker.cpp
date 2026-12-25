#include "core/mci_tracker.h"

namespace hr::core {

void MciTracker::sent(const MciCommand& command, std::uint32_t result) {
    if (result != 0) {
        return;
    }
    switch (command.msg) {
    case kMciOpen:
        devices_.opened(command.opened); // playing or not: the pause asks the device
        break;
    case kMciClose: {
        devices_.closed(command.device);
        const std::lock_guard lock(mutex_);
        plays_.erase(command.device); // MCI reuses device ids
        break;
    }
    case kMciPlay: {
        {
            const std::lock_guard lock(mutex_);
            plays_[command.device] = {command.callback, (command.flags & kMciNotify) != 0};
        }
        devices_.set_running(command.device, true);
        break;
    }
    case kMciResume:
        devices_.set_running(command.device, true);
        break;
    case kMciStop:
    case kMciPause: // the game's own pause, e.g. of its menu music when it loses focus
        devices_.set_running(command.device, false);
        break;
    default:
        break;
    }
}

MciTracker::Play MciTracker::last_play(std::uint32_t device) const {
    const std::lock_guard lock(mutex_);
    const auto it = plays_.find(device);
    return it != plays_.end() ? it->second : Play{};
}

int MciTracker::pause(PlaybackPause::Control& control) { return devices_.pause(control); }

void MciTracker::resume(PlaybackPause::Control& control) { devices_.resume(control); }

} // namespace hr::core
