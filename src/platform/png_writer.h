#pragma once

#include "core/geometry.h"

#include <cstdint>
#include <filesystem>
#include <string>

namespace hr::platform {

// Writes `bgra` (size.width * size.height pixels, 0x??RRGGBB, rows top-down) as an opaque 24-bit
// PNG using the Windows Imaging Component; the alpha byte is ignored. Safe on any thread (brings up
// COM for the call if the thread has not). On failure returns false and `error` names the step and
// the HRESULT in hex.
bool write_png(const std::filesystem::path& path, const std::uint32_t* bgra, core::Size size,
               std::string& error);

} // namespace hr::platform
