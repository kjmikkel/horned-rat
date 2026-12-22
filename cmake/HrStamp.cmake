# The hr_stamp target: on every build, cmake/stamp.cmake writes <header_dir>/hr_stamp.h with the
# commit of <source_dir> (see that script). A target that includes the header depends on hr_stamp
# and has <header_dir> on its include path. tests/tools/stamp.Tests.ps1 builds a project with it.

set(HR_STAMP_SCRIPT "${CMAKE_CURRENT_LIST_DIR}/stamp.cmake")

function(hr_add_stamp_target source_dir header_dir)
  add_custom_target(hr_stamp ALL
    COMMAND "${CMAKE_COMMAND}" "-DHR_SOURCE_DIR=${source_dir}"
            "-DHR_STAMP_FILE=${header_dir}/hr_stamp.h" -P "${HR_STAMP_SCRIPT}"
    BYPRODUCTS "${header_dir}/hr_stamp.h"
    COMMENT "Stamping the build with the git commit"
    VERBATIM)
endfunction()
