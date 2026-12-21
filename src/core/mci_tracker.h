#pragma once

#include "core/playback_pause.h"

#include <cstdint>
#include <map>
#include <mutex>

namespace hr::core {

// MCI commands and flags mirrored so core stays free of Windows headers (checked against
// <mmsystem.h> in the wing32 hooks).
inline constexpr unsigned kMciOpen = 0x0803;
inline constexpr unsigned kMciClose = 0x0804;
inline constexpr unsigned kMciPlay = 0x0806;
inline constexpr unsigned kMciStop = 0x0808;
inline constexpr unsigned kMciPause = 0x0809;
inline constexpr unsigned kMciResume = 0x0855;
inline constexpr std::uint32_t kMciNotify = 0x00000001;

// One mciSendCommandA call the game made.
struct MciCommand {
    std::uint32_t device = 0;
    unsigned msg = 0;
    std::uint32_t flags = 0;
    std::uintptr_t callback = 0; // the parameter block's dwCallback, 0 without one
    std::uint32_t opened = 0;    // MCI_OPEN: the device id it returned
};

// The MCI devices the game drives through one MCI layer, so background = pause can pause and
// resume them. There are two layers: WINMM itself, and GOG's WINMS.dll, which plays MIDI.DLL's
// sequencer devices on MIDI streams of its own and passes only the rest on to WINMM. A device id
// belongs to its layer, so each layer has its own tracker. Safe from any thread.
class MciTracker {
  public:
    // How the game last started a device, so a resume plays on with the game's own end
    // notification (its tune repeats depend on it).
    struct Play {
        std::uintptr_t callback = 0;
        bool notify = false;
    };

    // The game sent `command` and it returned `result` (0 on success).
    void sent(const MciCommand& command, std::uint32_t result);
    Play last_play(std::uint32_t device) const;

    // As PlaybackPause: `control` must reach this layer's devices without coming back here.
    int pause(PlaybackPause::Control& control);
    void resume(PlaybackPause::Control& control);

  private:
    PlaybackPause devices_;
    mutable std::mutex mutex_;
    std::map<std::uint32_t, Play> plays_;
};

} // namespace hr::core
