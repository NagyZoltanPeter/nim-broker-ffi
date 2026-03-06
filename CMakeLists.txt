cmake_minimum_required(VERSION 3.20)

project(nim_broker_ffi
    VERSION     0.1.0
    DESCRIPTION "Nim <-> C++ event/request broker with CBOR FFI"
    LANGUAGES   CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

list(PREPEND CMAKE_MODULE_PATH "${CMAKE_CURRENT_SOURCE_DIR}/cmake")

include(Platform)
find_package(Nim REQUIRED)
include(NimBuild)

option(NIMBROKER_MM    "Nim memory manager: arc|orc|refc" "arc")
option(NIMBROKER_TESTS "Build C++ integration tests"      ON)

nim_static_library(
    TARGET      nim_broker_nim
    SOURCE      "${CMAKE_CURRENT_SOURCE_DIR}/src/nim_broker.nim"
    OUTPUT_NAME "libnim_broker"
    MM          "${NIMBROKER_MM}"
    PREFIX      "nimBroker")

add_subdirectory(cpp)

if(NIMBROKER_TESTS)
    enable_testing()
    add_subdirectory(tests/cpp)
endif()

install(DIRECTORY cpp/include/nim_broker DESTINATION include)
install(FILES cpp/third_party/tl/expected.hpp DESTINATION include/tl)
install(TARGETS nim_broker_cpp
    EXPORT  NimBrokerTargets
    ARCHIVE DESTINATION lib
    LIBRARY DESTINATION lib)
install(EXPORT NimBrokerTargets
    FILE      NimBrokerTargets.cmake
    NAMESPACE NimBroker::
    DESTINATION lib/cmake/nim_broker)
