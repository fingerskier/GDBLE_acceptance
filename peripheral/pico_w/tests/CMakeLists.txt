cmake_minimum_required(VERSION 3.13)
project(peripheral_state_tests C)
set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
enable_testing()
add_executable(test_peripheral_state
  test_peripheral_state.c
  ../src/peripheral_state.c)
target_include_directories(test_peripheral_state PRIVATE ../src)
target_compile_options(test_peripheral_state PRIVATE -Wall -Wextra -Werror -UNDEBUG)
add_test(NAME peripheral_state COMMAND test_peripheral_state)
