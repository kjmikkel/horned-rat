#pragma once

#include <windows.h>

namespace hr::wing32 {

// SEH boundary around calls into the game: no objects with destructors in this function.
template <typename F> bool seh(F&& body) {
    __try {
        body();
        return true;
    } __except (EXCEPTION_EXECUTE_HANDLER) {
        return false;
    }
}

} // namespace hr::wing32
