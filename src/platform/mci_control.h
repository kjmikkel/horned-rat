#pragma once

#include "core/mci_tracker.h"

#include <windows.h>

#include <mmsystem.h>

namespace hr::platform {

using MciSend = MCIERROR(WINAPI*)(MCIDEVICEID, UINT, DWORD_PTR, DWORD_PTR);

// Which mciSendCommandA a device is driven through: they want different commands to play on.
enum class MciLayer {
    Winmm,
    Winms, // GOG's WINMS.dll, for the sequencer devices it plays itself
};

// Pauses and resumes the devices of one MCI layer through that layer's own (unhooked) function.
// Pause WINMM before WINMS: a device WINMS only passes on is then WINMM's to resume, and WINMS
// reports it as paused already.
class MciControl final : public core::PlaybackPause::Control {
  public:
    MciControl(MciLayer layer, MciSend send, const core::MciTracker& tracker)
        : layer_(layer), send_(send), tracker_(tracker) {}

    bool pause_if_playing(std::uintptr_t id) override;
    void resume(std::uintptr_t id) override;

  private:
    MciLayer layer_;
    MciSend send_;
    const core::MciTracker& tracker_;
};

} // namespace hr::platform
