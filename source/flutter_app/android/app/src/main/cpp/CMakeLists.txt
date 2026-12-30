cmake_minimum_required(VERSION 3.22)
project(khmer_native C CXX)
add_library(speaker_out SHARED speaker_out.cpp)
target_link_libraries(speaker_out aaudio)
target_link_options(speaker_out PRIVATE "-Wl,-z,max-page-size=16384")

# The Hy-MT translator, for 64-bit ARM tablets only: elsewhere the app uses NLLB.
if(ANDROID_ABI STREQUAL "arm64-v8a")
    include(FetchContent)
    set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
    set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
    set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
    set(GGML_CPU_ARM_ARCH "armv8.2-a+dotprod+fp16" CACHE STRING "" FORCE)
    FetchContent_Declare(llama
        URL https://github.com/ggml-org/llama.cpp/archive/refs/tags/b13723.tar.gz
        URL_HASH SHA256=434131e83b167c3660f643f440e013be8c7b3c68cc3555ed13b50b2d67bbb622)
    FetchContent_GetProperties(llama)
    if(NOT llama_POPULATED)
        FetchContent_Populate(llama)
        # A debug build of the model runner is far too slow to use.
        set(CMAKE_C_FLAGS_DEBUG "${CMAKE_C_FLAGS_DEBUG} -O3")
        set(CMAKE_CXX_FLAGS_DEBUG "${CMAKE_CXX_FLAGS_DEBUG} -O3")
        add_subdirectory(${llama_SOURCE_DIR} ${llama_BINARY_DIR} EXCLUDE_FROM_ALL)
    endif()
    add_library(hymt SHARED hymt.cpp)
    target_compile_features(hymt PRIVATE cxx_std_17)
    target_link_libraries(hymt PRIVATE llama)
    target_link_options(hymt PRIVATE "-Wl,-z,max-page-size=16384" "-Wl,--exclude-libs,ALL")
endif()
