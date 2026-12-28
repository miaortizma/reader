cmake_minimum_required(VERSION 3.22.1)
project(reader_sd LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

find_library(log-lib log)

if(ANDROID_ABI STREQUAL "arm64-v8a")
    include(FetchContent)

    set(SD_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
    set(SD_BUILD_TESTS OFF CACHE BOOL "" FORCE)
    set(SD_BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
    set(SD_OPENSSL OFF CACHE BOOL "" FORCE)
    set(SD_WEBP OFF CACHE BOOL "" FORCE)
    set(SD_WEBM OFF CACHE BOOL "" FORCE)
    set(SD_OPUS OFF CACHE BOOL "" FORCE)
    set(SD_VULKAN OFF CACHE BOOL "" FORCE)
    set(SD_CUDA OFF CACHE BOOL "" FORCE)
    set(SD_METAL OFF CACHE BOOL "" FORCE)
    set(SD_OPENCL OFF CACHE BOOL "" FORCE)
    set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
    set(GGML_LLAMAFILE OFF CACHE BOOL "" FORCE)
    set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
    set(GGML_CPU_KLEIDIAI OFF CACHE BOOL "" FORCE)

    FetchContent_Declare(
        stable_diffusion_cpp
        GIT_REPOSITORY https://github.com/leejet/stable-diffusion.cpp.git
        GIT_TAG        400a530
        GIT_SHALLOW    FALSE
        GIT_SUBMODULES_RECURSE TRUE
    )
    FetchContent_MakeAvailable(stable_diffusion_cpp)

    add_library(reader_sd SHARED reader_sd_jni.cpp)
    target_compile_definitions(reader_sd PRIVATE READER_HAS_SDCPP=1)
    target_include_directories(reader_sd PRIVATE
        ${stable_diffusion_cpp_SOURCE_DIR}/include
        ${stable_diffusion_cpp_SOURCE_DIR}
    )
    target_link_libraries(reader_sd PRIVATE stable-diffusion ${log-lib})
else()
    # 32-bit ABIs cannot mmap ~740MB+ GGUF diffusion weights; compile lightweight stub.
    add_library(reader_sd SHARED reader_sd_jni.cpp)
    target_compile_definitions(reader_sd PRIVATE READER_HAS_SDCPP=0)
    target_link_libraries(reader_sd PRIVATE ${log-lib})
endif()
