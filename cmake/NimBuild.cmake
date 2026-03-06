# NimBuild.cmake — nim_static_library() custom function.
#
# nim_static_library(
#   TARGET       <cmake-target-name>
#   SOURCE       <path-to-nim-entry-point>
#   OUTPUT_NAME  <basename>
#   [MM          arc|orc|refc]
#   [PREFIX      <nimMainPrefix>]
# )

include(CMakeParseArguments)

function(nim_static_library)
    cmake_parse_arguments(A "" "TARGET;SOURCE;OUTPUT_NAME;MM;PREFIX" "" ${ARGN})

    if(NOT A_TARGET)  message(FATAL_ERROR "TARGET required") endif()
    if(NOT A_SOURCE)  message(FATAL_ERROR "SOURCE required") endif()
    if(NOT A_MM)      set(A_MM "arc")          endif()
    if(NOT A_PREFIX)  set(A_PREFIX "nimBroker") endif()
    if(NOT A_OUTPUT_NAME) set(A_OUTPUT_NAME "libnim_broker") endif()

    if(WIN32)
        set(_LIB "${A_OUTPUT_NAME}.lib")
    else()
        set(_LIB "${A_OUTPUT_NAME}.a")
    endif()

    set(_OUT_DIR "${CMAKE_BINARY_DIR}/nim_build")
    set(_LIB_PATH "${_OUT_DIR}/${_LIB}")

    set(_PLAT "")
    if(WIN32)
        set(_PLAT "--os:windows")
        if(MSVC) list(APPEND _PLAT "--cc:vcc")
        else()   list(APPEND _PLAT "--cc:gcc") endif()
    elseif(APPLE)
        set(_PLAT "--os:macosx")
        if(CMAKE_OSX_ARCHITECTURES STREQUAL "arm64")
            list(APPEND _PLAT "--cpu:arm64")
        elseif(CMAKE_OSX_ARCHITECTURES STREQUAL "x86_64")
            list(APPEND _PLAT "--cpu:amd64")
        endif()
    else()
        set(_PLAT "--os:linux")
    endif()

    set(_CMD
        "${NIM_EXECUTABLE}" c
        "--mm:${A_MM}" "--threads:on" "--app:staticLib" "--noMain"
        "--tlsEmulation:off" "--nimMainPrefix:${A_PREFIX}"
        "--out:${_LIB_PATH}" "--outdir:${_OUT_DIR}"
        "-d:chronicles_log_level=WARN"
        ${_PLAT} "${A_SOURCE}")

    file(MAKE_DIRECTORY "${_OUT_DIR}")

    add_custom_command(
        OUTPUT  "${_LIB_PATH}"
        COMMAND ${_CMD}
        WORKING_DIRECTORY "${CMAKE_SOURCE_DIR}"
        COMMENT "Building Nim static library: ${_LIB}"
        VERBATIM)

    add_custom_target("${A_TARGET}_build" DEPENDS "${_LIB_PATH}")

    add_library("${A_TARGET}" STATIC IMPORTED GLOBAL)
    set_target_properties("${A_TARGET}" PROPERTIES IMPORTED_LOCATION "${_LIB_PATH}")
    add_dependencies("${A_TARGET}" "${A_TARGET}_build")

    message(STATUS "Nim target: ${A_TARGET} -> ${_LIB_PATH}")
endfunction()
