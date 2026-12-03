# V0 spike: the Swift engine inside a VST3 on the Steinberg SDK (MIT). Run ./build.sh first (it
# builds build/libolfh.a), and clone the SDK into build/vst3sdk (README.md).
cmake_minimum_required(VERSION 3.25)
set(CMAKE_OSX_DEPLOYMENT_TARGET 14.0)
project(Op1LfoHero VERSION 1.2.0 LANGUAGES C CXX)   # the iOS and Mac apps' version (notes/SHIPPING.md)
set(CMAKE_CXX_STANDARD 17)

set(SMTG_ENABLE_VST3_PLUGIN_EXAMPLES OFF)
set(SMTG_ENABLE_VST3_HOSTING_EXAMPLES ON)   # the validator
set(SMTG_ENABLE_VSTGUI_SUPPORT OFF)
if(NOT DEFINED SMTG_CREATE_PLUGIN_LINK)
    set(SMTG_CREATE_PLUGIN_LINK ON)         # a dev build links the bundle into ~/Library/Audio/Plug-Ins/VST3 (package.sh turns it off)
endif()
add_subdirectory(build/vst3sdk vst3sdk)

smtg_add_vst3plugin(Op1LfoHero PACKAGE_NAME "op1 lfo hero" SOURCES_LIST Source/OlfhPlugin.cpp)
smtg_target_set_bundle(Op1LfoHero BUNDLE_IDENTIFIER "com.andrewralon.op1-lfo-hero.vst3" COMPANY_NAME "andrew ralon")
target_sources(Op1LfoHero PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/build/vst3sdk/public.sdk/source/main/macmain.cpp)
target_include_directories(Op1LfoHero PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(Op1LfoHero PRIVATE sdk
    ${CMAKE_CURRENT_SOURCE_DIR}/build/libolfh.a
    "-framework CoreMIDI" "-framework CoreFoundation" "-framework Foundation" "-framework AppKit" "-framework SwiftUI")
# Export only the three entry points the host looks for (not the Swift engine's symbols).
target_link_options(Op1LfoHero PRIVATE -L/usr/lib/swift -Wl,-rpath,/usr/lib/swift
    -Wl,-exported_symbols_list,${CMAKE_CURRENT_SOURCE_DIR}/build/vst3sdk/public.sdk/source/main/macexport.exp)
