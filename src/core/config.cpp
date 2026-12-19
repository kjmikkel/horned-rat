#include "core/config.h"

#include "core/ini.h"
#include "core/text.h"

#include <charconv>
#include <initializer_list>
#include <optional>
#include <utility>

namespace hr::core {
namespace {

std::optional<bool> parse_bool(std::string_view v) {
    const auto s = to_lower(v);
    if (s == "true" || s == "yes" || s == "on" || s == "1") {
        return true;
    }
    if (s == "false" || s == "no" || s == "off" || s == "0") {
        return false;
    }
    return std::nullopt;
}

bool parse_int(std::string_view s, int& out) {
    const auto [end, ec] = std::from_chars(s.data(), s.data() + s.size(), out);
    return ec == std::errc{} && end == s.data() + s.size();
}

std::optional<Size> parse_size(std::string_view v) {
    const auto x = v.find_first_of("xX");
    if (x == std::string_view::npos) {
        return std::nullopt;
    }
    Size size;
    if (!parse_int(v.substr(0, x), size.width) || !parse_int(v.substr(x + 1), size.height)) {
        return std::nullopt;
    }
    if (size.width < 320 || size.height < 240 || size.width > 16384 || size.height > 16384) {
        return std::nullopt;
    }
    return size;
}

std::optional<int> parse_int_in(std::string_view v, int low, int high) {
    int value = 0;
    if (!parse_int(v, value) || value < low || value > high) {
        return std::nullopt;
    }
    return value;
}

std::optional<float> parse_float_in(std::string_view v, float low, float high) {
    float value = 0.0f;
    const auto [end, ec] =
        std::from_chars(v.data(), v.data() + v.size(), value, std::chars_format::fixed);
    // Written so that the nan and inf from_chars accepts fail too.
    if (ec != std::errc{} || end != v.data() + v.size() || !(value >= low && value <= high)) {
        return std::nullopt;
    }
    return value;
}

template <typename E>
std::optional<E> parse_choice(std::string_view v,
                              std::initializer_list<std::pair<std::string_view, E>> choices) {
    const auto s = to_lower(v);
    for (const auto& [name, value] : choices) {
        if (s == name) {
            return value;
        }
    }
    return std::nullopt;
}

template <typename T> bool assign(T& target, const std::optional<T>& value) {
    if (!value) {
        return false;
    }
    target = *value;
    return true;
}

struct Field {
    std::string_view name; // "section.key"
    bool (*apply)(Config&, std::string_view);
};

constexpr Field kFields[] = {
    {"general.enabled",
     [](Config& c, std::string_view v) { return assign(c.enabled, parse_bool(v)); }},
    {"general.background",
     [](Config& c, std::string_view v) {
         return assign(c.background, parse_choice<Background>(v, {{"run", Background::Run},
                                                                  {"pause", Background::Pause}}));
     }},
    {"display.mode",
     [](Config& c, std::string_view v) {
         return assign(c.mode,
                       parse_choice<DisplayMode>(v, {{"windowed", DisplayMode::Windowed},
                                                     {"borderless", DisplayMode::Borderless}}));
     }},
    {"display.window_size",
     [](Config& c, std::string_view v) { return assign(c.window_size, parse_size(v)); }},
    {"display.scale",
     [](Config& c, std::string_view v) {
         return assign(c.scale,
                       parse_choice<ScaleMode>(v, {{"integer", ScaleMode::Integer},
                                                   {"sharp", ScaleMode::Sharp},
                                                   {"nearest-fit", ScaleMode::NearestFit}}));
     }},
    {"display.aspect",
     [](Config& c, std::string_view v) {
         return assign(c.aspect, parse_choice<AspectMode>(v, {{"4:3", AspectMode::Keep4x3},
                                                              {"stretch", AspectMode::Stretch}}));
     }},
    {"display.vsync", [](Config& c, std::string_view v) { return assign(c.vsync, parse_bool(v)); }},
    {"display.cursor",
     [](Config& c, std::string_view v) {
         return assign(c.cursor, parse_choice<CursorMode>(v, {{"scaled", CursorMode::Scaled},
                                                              {"native", CursorMode::Native}}));
     }},
    {"display.render_scale",
     [](Config& c, std::string_view v) {
         if (to_lower(v) == "auto") {
             c.render_scale = 0;
             return true;
         }
         return assign(c.render_scale, parse_int_in(v, 1, 4));
     }},
    {"display.zoom_out",
     [](Config& c, std::string_view v) {
         return assign(c.zoom_out, parse_float_in(v, 1.0f, 3.0f));
     }},
    {"debug.log", [](Config& c, std::string_view v) { return assign(c.log, parse_bool(v)); }},
    {"debug.game_debug",
     [](Config& c, std::string_view v) { return assign(c.game_debug, parse_bool(v)); }},
    {"debug.message_census",
     [](Config& c, std::string_view v) { return assign(c.message_census, parse_bool(v)); }},
    {"debug.screenshot_key",
     [](Config& c, std::string_view v) {
         const auto s = to_lower(v);
         if (s == "none") {
             c.screenshot_key = 0;
             return true;
         }
         // F1..F12 -> VK_F1 (0x70) .. VK_F12 (0x7B); core stays free of <windows.h>.
         if (s.size() < 2 || s[0] != 'f') {
             return false;
         }
         int n = 0;
         if (!parse_int(std::string_view(s).substr(1), n) || n < 1 || n > 12) {
             return false;
         }
         c.screenshot_key = 0x70 + n - 1;
         return true;
     }},
};

const Field* find_field(std::string_view name) {
    for (const auto& field : kFields) {
        if (field.name == name) {
            return &field;
        }
    }
    return nullptr;
}

} // namespace

ConfigLoadResult load_config(std::string_view ini_text) {
    ConfigLoadResult result;
    const auto doc = parse_ini(ini_text);
    for (const auto& w : doc.warnings) {
        result.warnings.push_back("line " + std::to_string(w.line) + ": " + w.message);
    }
    for (const auto& [section, keys] : doc.sections) {
        for (const auto& [key, value] : keys) {
            const auto name = section.empty() ? key : section + "." + key;
            const auto* field = find_field(name);
            if (field == nullptr) {
                result.warnings.push_back("unknown key '" + name + "'");
            } else if (!field->apply(result.config, value)) {
                result.warnings.push_back(name + ": invalid value '" + value +
                                          "', using the default");
            }
        }
    }
    return result;
}

std::string default_config_ini() {
    return R"ini([general]
enabled      = true        ; false = pure passthrough to the original WinG
background   = run         ; run (keeps playing when not focused) | pause
[display]
mode         = windowed    ; windowed | borderless
window_size  = 1280x960    ; initial client size in windowed mode
scale        = sharp       ; integer | sharp | nearest-fit
aspect       = 4:3         ; 4:3 | stretch
vsync        = true
cursor       = scaled      ; scaled (drawn with the picture) | native (Windows cursor)
render_scale = auto        ; battle 3D view detail: auto | 1 (off, original) | 2 | 3 | 4
zoom_out     = 3           ; battle camera range: 1 (original) .. 3
[debug]
log          = true        ; horned-rat.log
game_debug   = true        ; capture the game's own OutputDebugStringA output
message_census = false     ; log which messages the game's windows receive (diagnostics)
screenshot_key = F11       ; saves the window and the game frame as PNGs: F1..F12 | none
; (avoid F10, it opens the window menu mode, and F12, the debugger-break key)
)ini";
}

} // namespace hr::core
