cmake_minimum_required(
  VERSION 3.20
)

project(
  doba_httparena_http_v11
  LANGUAGES CXX
)

set(
  CMAKE_CXX_STANDARD
  20
)
set(
  CMAKE_CXX_STANDARD_REQUIRED
  ON
)

set(
  DOBA_INCLUDE_DIR
  "${CMAKE_CURRENT_LIST_DIR}/../../../../include"
  CACHE PATH "Path to the doba include directory"
)
if(NOT EXISTS "${DOBA_INCLUDE_DIR}/protocol/http/common/middleware_chain.h")
  message(FATAL_ERROR
    "This adapter declares middleware completeness and requires "
    "middleware-enabled doba headers. Select a matching release or commit; "
    "v0.1.0 is insufficient.")
endif()

find_package(
  Threads
  REQUIRED
)

# Standalone and Docker builds default to all profiles.
# Root builds default to TCP only; enable full mode for JSON and TLS checks.
set(_httparena_full_default ON)
if(TARGET doba_headers)
  set(_httparena_full_default OFF)
endif()
option(DOBA_HTTPARENA_FULL
  "Build all HttpArena profiles, including JSON and TLS"
  ${_httparena_full_default})
option(DOBA_HTTPARENA_NATIVE "Optimize the adapter for the build CPU" OFF)
option(DOBA_HTTPARENA_IPO
  "Enable checked IPO/LTO for the adapter and libdeflate" OFF)
set(DOBA_HTTPARENA_GZIP_LEVEL "1" CACHE STRING "libdeflate gzip level (1-12)")
if(NOT DOBA_HTTPARENA_GZIP_LEVEL MATCHES "^([1-9]|1[0-2])$")
  message(FATAL_ERROR
    "DOBA_HTTPARENA_GZIP_LEVEL must be an integer from 1 to 12")
endif()
if(DOBA_HTTPARENA_FULL)
  # Enable C here as well as in libdeflate's subdirectory so IPO checks see
  # the C compiler in this scope. The TCP-only adapter remains C++-only.
  enable_language(C)
  find_package(OpenSSL 3.0 REQUIRED COMPONENTS SSL Crypto)
  include(FetchContent)
  if(POLICY CMP0135)
    cmake_policy(SET CMP0135 NEW)
  endif()
  # Glaze is header-only. Skip its CMake project (requires CMake 3.31) so
  # the adapter can retain CMake 3.20. Both archives are immutable and hashed.
  string(CONCAT _httparena_glaze_url
    "https://codeload.github.com/stephenberry/glaze/tar.gz/"
    "43b175e7446862b84ed07b2e5f5138433777680e")
  FetchContent_Declare(httparena_glaze
    URL "${_httparena_glaze_url}"
    URL_HASH
      SHA256=3216baf5b14874a3a833216f5d1a6e55c6eb09c70fc453c012a6b0217de06682
    SOURCE_SUBDIR doba-headers-only)
  set(LIBDEFLATE_BUILD_SHARED_LIB OFF CACHE BOOL "" FORCE)
  set(LIBDEFLATE_BUILD_STATIC_LIB ON CACHE BOOL "" FORCE)
  set(LIBDEFLATE_BUILD_GZIP OFF CACHE BOOL "" FORCE)
  string(CONCAT _httparena_libdeflate_url
    "https://codeload.github.com/ebiggers/libdeflate/tar.gz/"
    "d168ceba9e89e6db03f463dfb0b05e1cf5dd2cf3")
  FetchContent_Declare(httparena_libdeflate
    URL "${_httparena_libdeflate_url}"
    URL_HASH
      SHA256=5d52e373bf241e36d3bdbd729ac449d0d8a594d52237ad5247462a895780cc29)
  FetchContent_MakeAvailable(httparena_glaze httparena_libdeflate)
endif()

add_executable(
  doba_httparena_http_v11
  "${CMAKE_CURRENT_LIST_DIR}/main.cpp"
)
set_target_properties(doba_httparena_http_v11 PROPERTIES CXX_EXTENSIONS OFF)

target_include_directories(
  doba_httparena_http_v11
  PRIVATE
  "${DOBA_INCLUDE_DIR}"
)

target_link_libraries(
  doba_httparena_http_v11
  PRIVATE
  Threads::Threads
)
if(DOBA_HTTPARENA_FULL)
  target_compile_features(doba_httparena_http_v11 PRIVATE cxx_std_23)
  target_include_directories(doba_httparena_http_v11 SYSTEM PRIVATE
    "${httparena_glaze_SOURCE_DIR}/include")
  target_link_libraries(doba_httparena_http_v11 PRIVATE OpenSSL::SSL
    OpenSSL::Crypto libdeflate::libdeflate_static)
  target_compile_definitions(doba_httparena_http_v11 PRIVATE DOBA_ENABLE_TLS=1
    DOBA_HTTPARENA_FULL=1 DOBA_HTTPARENA_GZIP_LEVEL=${DOBA_HTTPARENA_GZIP_LEVEL}
      )
else()
  target_compile_definitions(doba_httparena_http_v11 PRIVATE
    DOBA_HTTPARENA_FULL=0)
endif()

# Keep benchmark settings private: doba's exported targets remain unchanged.
set(_httparena_optimized_targets doba_httparena_http_v11)
if(DOBA_HTTPARENA_FULL)
  list(APPEND _httparena_optimized_targets libdeflate_static)
endif()
if(DOBA_HTTPARENA_IPO)
  include(CheckIPOSupported)
  set(_httparena_ipo_languages CXX)
  if(DOBA_HTTPARENA_FULL)
    list(APPEND _httparena_ipo_languages C)
  endif()
  check_ipo_supported(RESULT _httparena_ipo_ok OUTPUT _httparena_ipo_error
    LANGUAGES ${_httparena_ipo_languages})
  if(NOT _httparena_ipo_ok)
    message(FATAL_ERROR "HttpArena IPO unavailable: ${_httparena_ipo_error}")
  endif()
endif()
foreach(_httparena_target IN LISTS _httparena_optimized_targets)
  if(MSVC)
    target_compile_options(${_httparena_target} PRIVATE
      "$<$<CONFIG:Release>:/O2>")
    if(DOBA_HTTPARENA_NATIVE)
      message(FATAL_ERROR
        "HttpArena native CPU optimization requires GCC or Clang")
    endif()
  elseif(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
    target_compile_options(${_httparena_target} PRIVATE
      "$<$<CONFIG:Release>:-O3>")
    if(DOBA_HTTPARENA_NATIVE)
      target_compile_options(${_httparena_target} PRIVATE -march=native)
    endif()
  elseif(DOBA_HTTPARENA_NATIVE)
    message(FATAL_ERROR "Unsupported compiler for HttpArena native optimization"
      )
  endif()
  target_compile_definitions(${_httparena_target} PRIVATE
    "$<$<CONFIG:Release>:NDEBUG>")
  if(DOBA_HTTPARENA_IPO)
    set_property(TARGET ${_httparena_target} PROPERTY
      INTERPROCEDURAL_OPTIMIZATION_RELEASE TRUE)
  endif()
endforeach()
message(STATUS
  "HttpArena: full=${DOBA_HTTPARENA_FULL}; "
  "native=${DOBA_HTTPARENA_NATIVE}; IPO=${DOBA_HTTPARENA_IPO}; "
  "gzip=${DOBA_HTTPARENA_GZIP_LEVEL}; "
  "CXX=${CMAKE_CXX_COMPILER_ID} ${CMAKE_CXX_COMPILER_VERSION}")
string(CONCAT _httparena_build_info
  "compiler=${CMAKE_CXX_COMPILER}\n"
  "compiler_version=${CMAKE_CXX_COMPILER_VERSION}\n"
  "configuration=$<CONFIG>\n"
  "full=${DOBA_HTTPARENA_FULL}\n"
  "native=${DOBA_HTTPARENA_NATIVE}\n"
  "ipo=${DOBA_HTTPARENA_IPO}\n"
  "gzip_level=${DOBA_HTTPARENA_GZIP_LEVEL}\n"
  "glaze=9.1.0 (43b175e7446862b84ed07b2e5f5138433777680e)\n"
  "libdeflate=1.27 (d168ceba9e89e6db03f463dfb0b05e1cf5dd2cf3)\n"
)
file(GENERATE OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/build-info-$<CONFIG>.txt"
  CONTENT "${_httparena_build_info}")

source_group(
  TREE "${CMAKE_CURRENT_LIST_DIR}"
  FILES "${CMAKE_CURRENT_LIST_DIR}/main.cpp"
)

# Root builds share doba's compiler warnings and register functional checks.
# Full mode adds TLS to this target only.
if(TARGET doba_headers)
  target_link_libraries(doba_httparena_http_v11 PRIVATE doba_headers)
endif()
if(DOBA_BUILD_TESTS AND BUILD_TESTING AND TARGET doba_native_tools)
  set(_checks_source
    "../../../../tests/integration/benchmarks/httparena.cpp")
  add_executable(doba_httparena_checks
    "${CMAKE_CURRENT_LIST_DIR}/${_checks_source}")
  target_link_libraries(doba_httparena_checks PRIVATE doba_native_tools)
  if(DOBA_HTTPARENA_FULL)
    target_link_libraries(doba_httparena_checks PRIVATE OpenSSL::SSL
      libdeflate::libdeflate_static)
    target_compile_definitions(doba_httparena_checks PRIVATE DOBA_TOOL_TLS=1
      DOBA_TOOL_LIBDEFLATE=1)
  endif()
  add_dependencies(doba_httparena_checks doba_httparena_http_v11)
  if(WIN32)
    target_link_libraries(doba_httparena_checks PRIVATE ws2_32)
  endif()
  set(_httparena_test_args)
  if(NOT DOBA_HTTPARENA_FULL)
    list(APPEND _httparena_test_args --plain)
  endif()
  add_test(NAME doba_httparena_tests COMMAND doba_httparena_checks
    "$<TARGET_FILE:doba_httparena_http_v11>"
      "${CMAKE_CURRENT_LIST_DIR}/meta.json" ${_httparena_test_args})
  set_tests_properties(doba_httparena_tests PROPERTIES TIMEOUT 90)
endif()
