add_library(wing32 SHARED dllmain.cpp exports.cpp runtime.cpp hooks.cpp a2.cpp battle_view.cpp rl_shadow.cpp zoom.cpp wing32.def)
set_target_properties(wing32 PROPERTIES PREFIX "" OUTPUT_NAME wing32)
target_link_libraries(wing32 PRIVATE hr_platform hr_warnings winmm)
target_compile_definitions(wing32 PRIVATE HR_VERSION="${PROJECT_VERSION}")

# The commit the DLL was built from (hr_stamp.h), regenerated on every build: see cmake/stamp.cmake.
set(HR_STAMP_DIR ${CMAKE_BINARY_DIR}/generated)
add_custom_target(hr_stamp ALL
  COMMAND ${CMAKE_COMMAND} -DHR_SOURCE_DIR=${PROJECT_SOURCE_DIR} -DHR_STAMP_FILE=${HR_STAMP_DIR}/hr_stamp.h
          -P ${PROJECT_SOURCE_DIR}/cmake/stamp.cmake
  BYPRODUCTS ${HR_STAMP_DIR}/hr_stamp.h
  COMMENT "Stamping the build with the git commit"
  VERBATIM)
add_dependencies(wing32 hr_stamp)
target_include_directories(wing32 PRIVATE ${HR_STAMP_DIR})
