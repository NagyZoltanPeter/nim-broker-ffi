cmake_minimum_required(VERSION 3.20)

include(FetchContent)
FetchContent_Declare(Catch2
    GIT_REPOSITORY https://github.com/catchorg/Catch2.git
    GIT_TAG        v3.5.2
    GIT_SHALLOW    TRUE)
FetchContent_MakeAvailable(Catch2)

list(APPEND CMAKE_MODULE_PATH "${Catch2_SOURCE_DIR}/extras")
include(CTest)
include(Catch)

function(add_broker_test name src)
    add_executable(${name} ${src})
    target_link_libraries(${name} PRIVATE NimBroker::cpp Catch2::Catch2WithMain)
    target_compile_features(${name} PRIVATE cxx_std_20)
    catch_discover_tests(${name})
endfunction()

add_broker_test(test_cbor_cpp           test_cbor.cpp)
add_broker_test(test_module_context_cpp test_module_context.cpp)
