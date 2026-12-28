cmake_minimum_required(VERSION 3.21)
project(cmdeck_bundle VERSION 0.1.0 LANGUAGES CXX C)

set(_CMDECK_FREESTANDING OFF)
if(KEEL_FREESTANDING OR CMAKE_SYSTEM_NAME STREQUAL "Generic")
    set(_CMDECK_FREESTANDING ON)
    if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(aarch64|arm64|riscv64|loongarch64)$")
        enable_language(ASM)
    endif()
endif()

if(PROJECT_IS_TOP_LEVEL)
    set(CMAKE_CXX_STANDARD 20)
    set(CMAKE_CXX_STANDARD_REQUIRED ON)
    if(NOT CMAKE_CONFIGURATION_TYPES AND NOT CMAKE_BUILD_TYPE)
        set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
    endif()
    if(MSVC)
        add_compile_options(/MP)
    endif()
endif()

# Flat external dependency resolution (bundle/third_party first, then sibling keelcpp/guikit).
function(_cmdeck_resolve_dir OUT_VAR REL_TP SIBLING_PATH)
    if(NOT DEFINED ${OUT_VAR} OR "${${OUT_VAR}}" STREQUAL "")
        if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/third_party/${REL_TP}/CMakeLists.txt")
            set(${OUT_VAR} "${CMAKE_CURRENT_SOURCE_DIR}/third_party/${REL_TP}" CACHE PATH "" FORCE)
        elseif(EXISTS "${SIBLING_PATH}/CMakeLists.txt")
            get_filename_component(_ABS "${SIBLING_PATH}" ABSOLUTE)
            set(${OUT_VAR} "${_ABS}" CACHE PATH "" FORCE)
        endif()
    endif()
endfunction()

set(_PROJECTS_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../..")
_cmdeck_resolve_dir(KEEL_ROOT_DIR "keelcpp/keel" "${_PROJECTS_ROOT}/keelcpp/keel")
_cmdeck_resolve_dir(KEEL_FONT_ROOT_DIR "keelcpp/font" "${_PROJECTS_ROOT}/keelcpp/font")
_cmdeck_resolve_dir(KEEL_JSON_ROOT_DIR "keelcpp/json" "${_PROJECTS_ROOT}/keelcpp/json")
_cmdeck_resolve_dir(KEEL_CRYPTO_ROOT_DIR "keelcpp/crypto" "${_PROJECTS_ROOT}/keelcpp/crypto")
_cmdeck_resolve_dir(KEEL_BIGNUM_ROOT_DIR "keelcpp/bignum" "${_PROJECTS_ROOT}/keelcpp/bignum")
_cmdeck_resolve_dir(KEEL_NET_ROOT_DIR "keelcpp/net" "${_PROJECTS_ROOT}/keelcpp/net")
_cmdeck_resolve_dir(KEEL_HTTP_ROOT_DIR "keelcpp/http" "${_PROJECTS_ROOT}/keelcpp/http")
_cmdeck_resolve_dir(KEEL_FTP_ROOT_DIR "keelcpp/ftp" "${_PROJECTS_ROOT}/keelcpp/ftp")
_cmdeck_resolve_dir(KEEL_COMPRESS_ROOT_DIR "keelcpp/compress" "${_PROJECTS_ROOT}/keelcpp/compress")
_cmdeck_resolve_dir(KEEL_IMAGEFILE_ROOT_DIR "keelcpp/imagefile" "${_PROJECTS_ROOT}/keelcpp/imagefile")

_cmdeck_resolve_dir(GUIKIT_CORE_DIR "guikit/guikit" "${_PROJECTS_ROOT}/guikit/bundle/guikit")
_cmdeck_resolve_dir(GUIKIT_TEXT_DIR "guikit/text" "${_PROJECTS_ROOT}/guikit/bundle/text")
_cmdeck_resolve_dir(GUIKIT_SW_DIR "guikit/sw" "${_PROJECTS_ROOT}/guikit/bundle/sw")
_cmdeck_resolve_dir(GUIKIT_GL_DIR "guikit/gl" "${_PROJECTS_ROOT}/guikit/bundle/gl")

if(NOT DEFINED CMDECK_HWY_SRC_DIR OR "${CMDECK_HWY_SRC_DIR}" STREQUAL "")
    foreach(_HWY_CAND
        "${CMAKE_CURRENT_SOURCE_DIR}/third_party/highway"
        "${_PROJECTS_ROOT}/guikit/bundle/build/_deps/highway-src"
        "${_PROJECTS_ROOT}/keelcpp/fft/build/_deps/highway-src"
    )
        if(EXISTS "${_HWY_CAND}/hwy/highway.h")
            get_filename_component(_HWY_ABS "${_HWY_CAND}" ABSOLUTE)
            set(CMDECK_HWY_SRC_DIR "${_HWY_ABS}" CACHE PATH "" FORCE)
            break()
        endif()
    endforeach()
endif()

function(_cmdeck_add_repo SUB_NAME)
    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/${SUB_NAME}/CMakeLists.txt")
        add_subdirectory("${CMAKE_CURRENT_SOURCE_DIR}/${SUB_NAME}" "${CMAKE_CURRENT_BINARY_DIR}/${SUB_NAME}")
    elseif(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/../${SUB_NAME}/CMakeLists.txt")
        add_subdirectory("${CMAKE_CURRENT_SOURCE_DIR}/../${SUB_NAME}" "${CMAKE_CURRENT_BINARY_DIR}/${SUB_NAME}")
    else()
        message(FATAL_ERROR "Missing cmdeck repo: ${SUB_NAME}")
    endif()
endfunction()

option(CMDECK_BUNDLE_BUILD_TESTS "Build host unit tests" ${PROJECT_IS_TOP_LEVEL})
if(CMDECK_BUNDLE_BUILD_TESTS AND NOT _CMDECK_FREESTANDING)
    enable_testing()
endif()

set(CMAKE_POLICY_DEFAULT_CMP0077 NEW)
set(CMDECK_KERNEL_BUILD_TESTS ${CMDECK_BUNDLE_BUILD_TESTS})
set(CMDECK_DRIVERS_BUILD_TESTS ${CMDECK_BUNDLE_BUILD_TESTS})
set(CMDECK_SDK_BUILD_TESTS ${CMDECK_BUNDLE_BUILD_TESTS})
set(CMDECK_SHELL_BUILD_TESTS ${CMDECK_BUNDLE_BUILD_TESTS})
set(GUIKIT_BUILD_TESTS OFF)
set(GUIKIT_BUILD_EXAMPLES OFF)
set(GUIKIT_TEXT_BUILD_TESTS OFF)
set(GUIKIT_SW_BUILD_TESTS OFF)
set(GUIKIT_GL_BUILD_TESTS OFF)
set(KEEL_BUILD_TESTS OFF)
set(KEEL_CRYPTO_BUILD_TESTS OFF)
set(KEEL_JSON_BUILD_TESTS OFF)
set(KEEL_COMPRESS_BUILD_TESTS OFF)
set(KEEL_IMAGEFILE_BUILD_TESTS OFF)
set(KEEL_FONT_BUILD_TESTS OFF)

if(NOT _CMDECK_FREESTANDING)
    if(NOT TARGET keel::keel AND KEEL_ROOT_DIR)
        add_subdirectory("${KEEL_ROOT_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/keel" EXCLUDE_FROM_ALL)
    endif()
    if(NOT TARGET keel::crypto AND KEEL_CRYPTO_ROOT_DIR)
        add_subdirectory("${KEEL_CRYPTO_ROOT_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/crypto" EXCLUDE_FROM_ALL)
    endif()
    if(NOT TARGET keel::json AND KEEL_JSON_ROOT_DIR)
        add_subdirectory("${KEEL_JSON_ROOT_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/json" EXCLUDE_FROM_ALL)
    endif()
    if(NOT TARGET keel::compress AND KEEL_COMPRESS_ROOT_DIR)
        add_subdirectory("${KEEL_COMPRESS_ROOT_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/compress" EXCLUDE_FROM_ALL)
    endif()
    if(NOT TARGET keel::imagefile AND KEEL_IMAGEFILE_ROOT_DIR)
        add_subdirectory("${KEEL_IMAGEFILE_ROOT_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/imagefile" EXCLUDE_FROM_ALL)
    endif()
    if(NOT TARGET keel::font AND KEEL_FONT_ROOT_DIR)
        add_subdirectory("${KEEL_FONT_ROOT_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/font" EXCLUDE_FROM_ALL)
    endif()
endif()

_cmdeck_add_repo(kernel)

# GuiKit core/text/sw/gl (in freestanding mode, keel::keel/keel::font/hwy aliases already exist from kernel)
if(GUIKIT_CORE_DIR)
    add_subdirectory("${GUIKIT_CORE_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/guikit" EXCLUDE_FROM_ALL)
endif()
if(GUIKIT_TEXT_DIR)
    add_subdirectory("${GUIKIT_TEXT_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/text" EXCLUDE_FROM_ALL)
endif()
if(GUIKIT_SW_DIR)
    add_subdirectory("${GUIKIT_SW_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/sw" EXCLUDE_FROM_ALL)
endif()
if(GUIKIT_GL_DIR)
    add_subdirectory("${GUIKIT_GL_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/gl" EXCLUDE_FROM_ALL)
endif()

_cmdeck_add_repo(drivers)
_cmdeck_add_repo(sdk)
_cmdeck_add_repo(apps)
_cmdeck_add_repo(shell)

if(NOT _CMDECK_FREESTANDING)
    add_executable(cmdeck_sign tools/cmdeck_sign.cpp)
    target_compile_features(cmdeck_sign PRIVATE cxx_std_20)
    target_link_libraries(cmdeck_sign PRIVATE cmdeck::kernel keel::crypto)

    add_library(cmdeck_usb_image_builder STATIC tools/usb_image_builder.cpp)
    target_compile_features(cmdeck_usb_image_builder PUBLIC cxx_std_20)
    target_include_directories(cmdeck_usb_image_builder PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/tools")
    target_link_libraries(cmdeck_usb_image_builder PUBLIC cmdeck::kernel keel::keel)

    add_executable(cmdeck_mkusb tools/cmdeck_mkusb.cpp)
    target_compile_features(cmdeck_mkusb PRIVATE cxx_std_20)
    target_link_libraries(cmdeck_mkusb PRIVATE cmdeck_usb_image_builder)

    add_executable(cmdeck_ctl tools/cmdeck_ctl.cpp tools/remote_tcp_host.cpp)
    target_compile_features(cmdeck_ctl PRIVATE cxx_std_20)
    target_include_directories(cmdeck_ctl PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tools")
    target_link_libraries(cmdeck_ctl PRIVATE guikit::core keel::json keel::keel)
    if(WIN32)
        target_link_libraries(cmdeck_ctl PRIVATE ws2_32 iphlpapi)
    endif()

    if(CMDECK_BUNDLE_BUILD_TESTS)
        add_executable(test_mkusb tests/test_mkusb.cpp)
        target_compile_features(test_mkusb PRIVATE cxx_std_20)
        target_link_libraries(test_mkusb PRIVATE cmdeck_usb_image_builder keel::crypto)
        add_test(NAME test_mkusb COMMAND test_mkusb)

        if(COMMAND keel_enforce_guidelines)
            keel_enforce_guidelines(cmdeck_usb_image_builder
                SCOPE ALL
                BAN_STL ON
                BAN_RAW_INTS ALL
                BAN_RAW_FLOATS ALL
                BAN_ARITHMETIC_STATIC_CAST ALL
                BAN_VOID_CAST ALL
                ALLOW_STDEXCEPT OFF
                SCAN_DIRS
                    "${CMAKE_CURRENT_SOURCE_DIR}/tools/usb_image_builder.hpp"
                    "${CMAKE_CURRENT_SOURCE_DIR}/tools/usb_image_builder.cpp"
                    "${CMAKE_CURRENT_SOURCE_DIR}/tests"
                WARNINGS ON
                WARNINGS_AS_ERRORS OFF
            )
        endif()
    endif()
endif()
