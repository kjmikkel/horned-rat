add_library(hr_core STATIC ini.cpp config.cpp log_format.cpp game_modules.cpp viewport.cpp input_map.cpp content_rect.cpp luma.cpp audio.cpp scaling.cpp display_mode.cpp message_census.cpp cursor_math.cpp cursor_bitmap.cpp frame_stats.cpp pause_clock.cpp sound_pause.cpp playback_pause.cpp mci_tracker.cpp gamef_layout.cpp render_scale.cpp overlay.cpp zoom_out.cpp screenshot.cpp)
target_include_directories(hr_core PUBLIC ${PROJECT_SOURCE_DIR}/src)
target_link_libraries(hr_core PRIVATE hr_warnings)
