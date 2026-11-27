# GDBLE reference peripheral firmware for the Pico W (pico_w) and Pico 2 W (pico2_w).
#
#   cmake -S peripheral/pico_w -B build/pico_w -DPICO_BOARD=pico_w && cmake --build build/pico_w
#
# Needs PICO_SDK_PATH (pico-sdk 2.3.1 with submodules) and an arm-none-eabi toolchain.
cmake_minimum_required(VERSION 3.13)

# Must come before project(): it locates the SDK and sets the cross toolchain.
include(pico_sdk_import.cmake)

project(gdble_ref VERSION 1.0.0 LANGUAGES C CXX ASM)
set(CMAKE_C_STANDARD 11)
set(CMAKE_CXX_STANDARD 17)

pico_sdk_init()

# Empty means the profile's name (profile/profile.toml, through src/profile_values.h).
set(GDBLE_REF_NAME "" CACHE STRING
    "Advertised name and GAP device name; empty for the profile's name (the second unit uses btleplug-test-2)")
if (GDBLE_REF_NAME)
    set(_gdble_name_note "'${GDBLE_REF_NAME}'")
else() # for the status message below
    file(STRINGS "${CMAKE_CURRENT_LIST_DIR}/src/profile_values.h" _gdble_name_note REGEX "^#define PROFILE_NAME ")
    string(REGEX REPLACE "^#define PROFILE_NAME \"(.*)\"$" "'\\1' (the profile's)" _gdble_name_note "${_gdble_name_note}")
endif()

# Firmware revision for the DIS: "gdble-ref <version> (<git short sha>)", fixed at
# configure time. The sha gets a "-dirty" suffix when tracked files have uncommitted
# changes. Tags are excluded, so it stays a bare sha. Outside a git checkout it is "unknown".
set(GDBLE_REF_GIT_SHA "unknown")
find_package(Git QUIET)
if (GIT_FOUND)
    execute_process(
        COMMAND "${GIT_EXECUTABLE}" describe --always --dirty --abbrev=7 --exclude=*
        WORKING_DIRECTORY "${CMAKE_CURRENT_LIST_DIR}"
        RESULT_VARIABLE _gdble_git_result
        OUTPUT_VARIABLE _gdble_git_sha
        OUTPUT_STRIP_TRAILING_WHITESPACE
        ERROR_QUIET)
    if (_gdble_git_result EQUAL 0 AND _gdble_git_sha)
        set(GDBLE_REF_GIT_SHA "${_gdble_git_sha}")
    endif()
endif()
configure_file(src/version.h.in "${CMAKE_CURRENT_BINARY_DIR}/generated/version.h" @ONLY)
message(STATUS "gdble_ref: name ${_gdble_name_note}, board '${PICO_BOARD}', revision 'gdble-ref ${PROJECT_VERSION} (${GDBLE_REF_GIT_SHA})'")

add_executable(gdble_ref
    src/main.c
    src/peripheral_state.c
    )

# Warnings for our own sources only: the SDK and BTstack sources compile as part of
# this target too, and are left at the SDK's defaults.
set_source_files_properties(src/main.c src/peripheral_state.c PROPERTIES COMPILE_OPTIONS "-Wall;-Wextra")

target_include_directories(gdble_ref PRIVATE
    "${CMAKE_CURRENT_LIST_DIR}/src"            # btstack_config.h, peripheral_state.h, profile_values.h
    "${CMAKE_CURRENT_BINARY_DIR}/generated"    # version.h
    )

# The SDK already defines PICO_BOARD (the board name) for C; main.c uses it as the DIS
# model string. Without GDBLE_REF_NAME, main.c uses the profile's name.
if (GDBLE_REF_NAME)
    target_compile_definitions(gdble_ref PRIVATE GDBLE_REF_NAME="${GDBLE_REF_NAME}")
endif()

target_link_libraries(gdble_ref
    pico_stdlib
    pico_btstack_ble
    pico_btstack_cyw43
    pico_cyw43_arch_none    # Wi-Fi is never started
    )

# profile.gatt is generated from profile/profile.toml by tools/gen_profile.py.
pico_btstack_make_gatt_header(gdble_ref PRIVATE "${CMAKE_CURRENT_LIST_DIR}/src/profile.gatt")

pico_enable_stdio_usb(gdble_ref 1)
pico_enable_stdio_uart(gdble_ref 0)

pico_add_extra_outputs(gdble_ref)
