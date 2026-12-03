# V0 spike: the Swift engine inside a VST3 on the Steinberg SDK (MIT). Run ./build.sh first (it
# builds build/libolfh.a), and clone the SDK into build/vst3sdk (README.md).
cmake_minimum_required(VERSION 3.25)
set(CMAKE_OSX_DEPLOYMENT_TARGET 14.0)
project(OlfhV0 VERSION 0.0.2 LANGUAGES C CXX)
set(CMAKE_CXX_STANDARD 17)

set(SMTG_ENABLE_VST3_PLUGIN_EXAMPLES OFF)
set(SMTG_ENABLE_VST3_HOSTING_EXAMPLES ON)   # the validator
set(SMTG_ENABLE_VSTGUI_SUPPORT OFF)
set(SMTG_CREATE_PLUGIN_LINK ON)             # links the bundle into ~/Library/Audio/Plug-Ins/VST3
add_subdirectory(build/vst3sdk vst3sdk)

smtg_add_vst3plugin(OlfhV0 Source/OlfhPlugin.cpp)
target_sources(OlfhV0 PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/build/vst3sdk/public.sdk/source/main/macmain.cpp)
target_include_directories(OlfhV0 PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(OlfhV0 PRIVATE sdk
    ${CMAKE_CURRENT_SOURCE_DIR}/build/libolfh.a
    "-framework CoreMIDI" "-framework CoreFoundation" "-framework Foundation" "-framework AppKit" "-framework SwiftUI")
# Export only the three entry points the host looks for (not the Swift engine's symbols).
target_link_options(OlfhV0 PRIVATE -L/usr/lib/swift -Wl,-rpath,/usr/lib/swift
    -Wl,-exported_symbols_list,${CMAKE_CURRENT_SOURCE_DIR}/build/vst3sdk/public.sdk/source/main/macexport.exp)
