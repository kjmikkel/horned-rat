#include "core/mci_tracker.h"

#include <catch2/catch_test_macros.hpp>

#include <cstdint>
#include <set>
#include <vector>

using hr::core::MciCommand;
using hr::core::MciTracker;
using hr::core::PlaybackPause;

namespace {
// Devices by id; `playing` is what the device itself would report.
struct FakeDevices final : PlaybackPause::Control {
    std::set<std::uintptr_t> playing;
    std::vector<std::uintptr_t> asked;
    std::vector<std::uintptr_t> resumed;

    bool pause_if_playing(std::uintptr_t id) override {
        asked.push_back(id);
        return playing.erase(id) != 0;
    }
    void resume(std::uintptr_t id) override {
        playing.insert(id);
        resumed.push_back(id);
    }
};

MciCommand command(std::uint32_t device, unsigned msg, std::uint32_t flags = 0,
                   std::uintptr_t callback = 0) {
    return {device, msg, flags, callback, 0};
}

MciCommand open_returning(std::uint32_t opened) {
    return {0, hr::core::kMciOpen, 0, 0, opened};
}
} // namespace

TEST_CASE("an opened device is asked when the game is held", "[mci_tracker]") {
    FakeDevices devices;
    devices.playing = {1};
    MciTracker tracker;
    tracker.sent(open_returning(1), 0);
    CHECK(tracker.pause(devices) == 1);
    tracker.resume(devices);
    CHECK(devices.resumed == std::vector<std::uintptr_t>{1});
}

TEST_CASE("a failed command changes nothing", "[mci_tracker]") {
    FakeDevices devices;
    devices.playing = {1};
    MciTracker tracker;
    tracker.sent(open_returning(1), 263); // MCIERR_INVALID_DEVICE_NAME
    CHECK(tracker.pause(devices) == 0);
    CHECK(devices.asked.empty());
}

TEST_CASE("a closed device is forgotten", "[mci_tracker]") {
    FakeDevices devices;
    devices.playing = {1};
    MciTracker tracker;
    tracker.sent(open_returning(1), 0);
    tracker.sent(command(1, hr::core::kMciClose), 0);
    CHECK(tracker.pause(devices) == 0);
    CHECK(devices.asked.empty());
}

TEST_CASE("a device the game paused or stopped is not asked", "[mci_tracker]") {
    // The game pauses its own menu music when it loses focus, before it is held.
    FakeDevices devices;
    devices.playing = {1, 2};
    MciTracker tracker;
    tracker.sent(open_returning(1), 0);
    tracker.sent(open_returning(2), 0);
    tracker.sent(command(1, hr::core::kMciPause), 0);
    tracker.sent(command(2, hr::core::kMciStop), 0);
    CHECK(tracker.pause(devices) == 0);
    CHECK(devices.asked.empty());
}

TEST_CASE("a device the game plays or resumes again is asked", "[mci_tracker]") {
    FakeDevices devices;
    devices.playing = {1, 2};
    MciTracker tracker;
    tracker.sent(open_returning(1), 0);
    tracker.sent(open_returning(2), 0);
    tracker.sent(command(1, hr::core::kMciPause), 0);
    tracker.sent(command(2, hr::core::kMciStop), 0);
    tracker.sent(command(1, hr::core::kMciResume), 0);
    tracker.sent(command(2, hr::core::kMciPlay), 0);
    CHECK(tracker.pause(devices) == 2);
}

TEST_CASE("the game pausing a device while held cancels its resume", "[mci_tracker]") {
    FakeDevices devices;
    devices.playing = {1};
    MciTracker tracker;
    tracker.sent(open_returning(1), 0);
    tracker.pause(devices);
    tracker.sent(command(1, hr::core::kMciPause), 0);
    tracker.resume(devices);
    CHECK(devices.resumed.empty());
}

TEST_CASE("the last play of each device is remembered with its notification", "[mci_tracker]") {
    MciTracker tracker;
    tracker.sent(open_returning(1), 0);
    tracker.sent(command(1, hr::core::kMciPlay, hr::core::kMciNotify, 0x1234), 0);
    CHECK(tracker.last_play(1).notify);
    CHECK(tracker.last_play(1).callback == 0x1234);
    tracker.sent(command(1, hr::core::kMciPlay), 0);
    CHECK_FALSE(tracker.last_play(1).notify);
    CHECK(tracker.last_play(1).callback == 0);
    CHECK_FALSE(tracker.last_play(2).notify); // never played
}

TEST_CASE("closing a device forgets its last play", "[mci_tracker]") {
    // MCI reuses device ids, so a later device must not resume with an old window's callback.
    MciTracker tracker;
    tracker.sent(open_returning(1), 0);
    tracker.sent(command(1, hr::core::kMciPlay, hr::core::kMciNotify, 0x1234), 0);
    tracker.sent(command(1, hr::core::kMciClose), 0);
    CHECK_FALSE(tracker.last_play(1).notify);
    CHECK(tracker.last_play(1).callback == 0);
}
