# FindNim.cmake — locate nim and nimble, validate version >= 2.0.

find_program(NIM_EXECUTABLE NAMES nim
    HINTS "$ENV{HOME}/.nimble/bin" "/usr/local/bin" "/opt/homebrew/bin")

find_program(NIMBLE_EXECUTABLE NAMES nimble
    HINTS "$ENV{HOME}/.nimble/bin" "/usr/local/bin" "/opt/homebrew/bin")

if(NIM_EXECUTABLE)
    execute_process(
        COMMAND "${NIM_EXECUTABLE}" --version
        OUTPUT_VARIABLE _NIM_VER_OUT ERROR_QUIET OUTPUT_STRIP_TRAILING_WHITESPACE)

    if(_NIM_VER_OUT MATCHES "Version ([0-9]+)\\.([0-9]+)\\.([0-9]+)")
        set(NIM_VERSION_MAJOR "${CMAKE_MATCH_1}")
        set(NIM_VERSION_MINOR "${CMAKE_MATCH_2}")
        set(NIM_VERSION_PATCH "${CMAKE_MATCH_3}")
        set(NIM_VERSION "${NIM_VERSION_MAJOR}.${NIM_VERSION_MINOR}.${NIM_VERSION_PATCH}")
    endif()
endif()

include(FindPackageHandleStandardArgs)
find_package_handle_standard_args(Nim
    REQUIRED_VARS NIM_EXECUTABLE
    VERSION_VAR   NIM_VERSION)

mark_as_advanced(NIM_EXECUTABLE NIMBLE_EXECUTABLE)

if(NIM_FOUND AND NIM_VERSION_MAJOR LESS 2)
    message(FATAL_ERROR "nim-broker-ffi requires Nim >= 2.0.0, found ${NIM_VERSION}")
endif()
