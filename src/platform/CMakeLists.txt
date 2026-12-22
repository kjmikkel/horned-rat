add_library(hr_platform STATIC pe.cpp wing_forward.cpp log.cpp iat_hook.cpp modules.cpp dc_info.cpp
                               window_capture.cpp hidden_window.cpp
                               window_subclass.cpp child_input.cpp
                               presenter_d3d11.cpp presenter_window.cpp dpi_context.cpp
                               message_spy.cpp cursor_image.cpp message_wait.cpp crash_log.cpp vtable_patch.cpp sha256.cpp png_writer.cpp mci_control.cpp)
target_link_libraries(hr_platform PUBLIC hr_core d3d11 dxgi d3dcompiler dwmapi bcrypt windowscodecs ole32 PRIVATE hr_warnings)
target_compile_definitions(hr_platform PUBLIC WIN32_LEAN_AND_MEAN NOMINMAX)
