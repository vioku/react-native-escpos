cmake_minimum_required(VERSION 3.13)
project(vioku_reactnativeescpos)

set(PACKAGE_NAME vioku_reactnativeescpos)
set(CMAKE_CXX_STANDARD 20)

# Map Android ABI to Rust target triple
if(ANDROID_ABI STREQUAL "arm64-v8a")
  set(RUST_TARGET "aarch64-linux-android")
elseif(ANDROID_ABI STREQUAL "armeabi-v7a")
  set(RUST_TARGET "armv7-linux-androideabi")
elseif(ANDROID_ABI STREQUAL "x86_64")
  set(RUST_TARGET "x86_64-linux-android")
elseif(ANDROID_ABI STREQUAL "x86")
  set(RUST_TARGET "i686-linux-android")
else()
  message(FATAL_ERROR "Unsupported ANDROID_ABI: ${ANDROID_ABI}")
endif()

# Locate prebuilt libescpos_ffi.so first (consumer path), falling back to local Cargo build output
set(ESCPOS_PREBUILT_LIB "${CMAKE_SOURCE_DIR}/src/main/jniLibs/${ANDROID_ABI}/libescpos_ffi.so")
set(ESCPOS_CARGO_RELEASE_LIB "${CMAKE_SOURCE_DIR}/../rust/target/${RUST_TARGET}/release/libescpos_ffi.so")
set(ESCPOS_CARGO_DEBUG_LIB "${CMAKE_SOURCE_DIR}/../rust/target/${RUST_TARGET}/debug/libescpos_ffi.so")

if(EXISTS "${ESCPOS_PREBUILT_LIB}")
  set(ESCPOS_FFI_LIB "${ESCPOS_PREBUILT_LIB}")
elseif(EXISTS "${ESCPOS_CARGO_RELEASE_LIB}")
  set(ESCPOS_FFI_LIB "${ESCPOS_CARGO_RELEASE_LIB}")
elseif(EXISTS "${ESCPOS_CARGO_DEBUG_LIB}")
  set(ESCPOS_FFI_LIB "${ESCPOS_CARGO_DEBUG_LIB}")
else()
  message(FATAL_ERROR
    "Could not find libescpos_ffi.so for ABI '${ANDROID_ABI}' (${RUST_TARGET}).\n"
    "Checked:\n"
    "  - ${ESCPOS_PREBUILT_LIB}\n"
    "  - ${ESCPOS_CARGO_RELEASE_LIB}\n"
    "  - ${ESCPOS_CARGO_DEBUG_LIB}\n"
    "Set ESCPOS_BUILD_FROM_SOURCE=1 or build prebuilt libraries into android/src/main/jniLibs/${ANDROID_ABI}/."
  )
endif()

add_library(escpos_ffi SHARED IMPORTED)
set_target_properties(escpos_ffi PROPERTIES IMPORTED_LOCATION "${ESCPOS_FFI_LIB}")

# Define C++ library and add all sources
add_library(
  ${PACKAGE_NAME}
  SHARED
  src/main/cpp/cpp-adapter.cpp
  src/main/cpp/HybridEscposEncoder.cpp
  src/main/cpp/HybridTscEncoder.cpp
)

# Add Nitrogen specs :)
include(${CMAKE_SOURCE_DIR}/../nitrogen/generated/android/vioku_reactnativeescpos+autolinking.cmake)

# Set up local and Rust FFI C header includes
include_directories(
  "src/main/cpp"
  "../cpp"
  "${CMAKE_SOURCE_DIR}/../rust/crates/escpos-ffi/include"
)

# Android 15+ 16KB memory page size alignment
target_link_options(${PACKAGE_NAME} PRIVATE "-Wl,-z,max-page-size=16384")

find_library(LOG_LIB log)

# Link all libraries together
target_link_libraries(
  ${PACKAGE_NAME}
  escpos_ffi
  ${LOG_LIB}
  android
)
