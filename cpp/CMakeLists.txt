cmake_minimum_required(VERSION 3.20)

# Headers-only C++ wrapper over the Nim static library.
add_library(nim_broker_cpp INTERFACE)

target_include_directories(nim_broker_cpp INTERFACE
    "${CMAKE_CURRENT_SOURCE_DIR}/include"
    "${CMAKE_CURRENT_SOURCE_DIR}/third_party")

target_compile_features(nim_broker_cpp INTERFACE cxx_std_20)
target_link_libraries(nim_broker_cpp INTERFACE nim_broker_nim)

if(WIN32)
    target_link_libraries(nim_broker_cpp INTERFACE ws2_32 advapi32 rpcrt4)
elseif(APPLE)
    target_link_libraries(nim_broker_cpp INTERFACE "-framework CoreFoundation")
else()
    target_link_libraries(nim_broker_cpp INTERFACE dl pthread)
endif()

add_library(NimBroker::cpp ALIAS nim_broker_cpp)
