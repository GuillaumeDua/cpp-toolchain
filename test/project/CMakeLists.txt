# The project scripts/checks/details/project-build.sh builds. See docs/IMAGES_VALIDATION.md

cmake_minimum_required(VERSION 3.28)
project(toolchain_check LANGUAGES CXX)

option(GREETING_USES_FMT "Format through {fmt}, provided by a package manager, instead of <format>" OFF)

add_library(greeting STATIC greeting.cpp)
target_compile_features(greeting PUBLIC cxx_std_23)
target_include_directories(greeting PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")

if(GREETING_USES_FMT)
    find_package(fmt CONFIG REQUIRED)
    target_link_libraries(greeting PRIVATE fmt::fmt)
    target_compile_definitions(greeting PRIVATE GREETING_USES_FMT)
endif()

add_executable(greet main.cpp)
target_link_libraries(greet PRIVATE greeting)

enable_testing()
add_executable(greeting_test greeting_test.cpp)
target_link_libraries(greeting_test PRIVATE greeting)
add_test(NAME greeting COMMAND greeting_test)
add_test(NAME greet COMMAND greet)
