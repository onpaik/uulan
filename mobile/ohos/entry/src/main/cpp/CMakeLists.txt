cmake_minimum_required(VERSION 3.5.0)
project(uulan_ohos LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(UULAN_PREBUILT_LIB "${CMAKE_CURRENT_SOURCE_DIR}/prebuilt/${OHOS_ARCH}/libuulan_mobile.a")
if(NOT EXISTS "${UULAN_PREBUILT_LIB}")
  message(FATAL_ERROR "缺少 Rust 静态库: ${UULAN_PREBUILT_LIB}，请先运行 tools/build-ohos-ffi.sh")
endif()

include_directories(
  ${CMAKE_CURRENT_SOURCE_DIR}
  ${CMAKE_CURRENT_SOURCE_DIR}/include
)

add_library(uulan_ohos SHARED
  gl_renderer.cpp
  stream_shape.cpp
  video_decoder.cpp
  audio_player.cpp
  napi_bridge.cpp
)

target_compile_options(uulan_ohos PRIVATE -O2 -Wall -Wno-unused-parameter)

target_link_libraries(uulan_ohos PRIVATE
  "${UULAN_PREBUILT_LIB}"
  libace_napi.z.so
  libace_ndk.z.so
  libhilog_ndk.z.so
  libnative_media_codecbase.so
  libnative_media_core.so
  libnative_media_vdec.so
  libnative_window.so
  libnative_image.so
  libEGL.so
  libGLESv3.so
  libohaudio.so
  -lpthread -lm -ldl
)
