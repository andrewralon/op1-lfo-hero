# op1 lfo hero as a VST3 (Ableton Live): the Swift engine and panel inside a shell on the Steinberg SDK (MIT).
# Run ./build.sh first (it builds build/libolfh.a), and clone the SDK into build/vst3sdk (README.md).
cmake_minimum_required(VERSION 3.25)
set(CMAKE_OSX_DEPLOYMENT_TARGET 14.0)

# The version is the apps' (MARKETING_VERSION in the Xcode project): one number everywhere (notes/SHIPPING.md).
file(READ ${CMAKE_CURRENT_SOURCE_DIR}/../op1-lfo-hero.xcodeproj/project.pbxproj OLFH_PBXPROJ)
string(REGEX MATCHALL "MARKETING_VERSION = [0-9.]+" OLFH_VERSIONS "${OLFH_PBXPROJ}")
list(REMOVE_DUPLICATES OLFH_VERSIONS)
list(LENGTH OLFH_VERSIONS OLFH_VERSION_COUNT)
if(NOT OLFH_VERSION_COUNT EQUAL 1)
    message(FATAL_ERROR "the Xcode targets disagree about MARKETING_VERSION: ${OLFH_VERSIONS}")
endif()
string(REGEX REPLACE "MARKETING_VERSION = ([0-9.]+)" "\\1" OLFH_VERSION "${OLFH_VERSIONS}")
project(Op1LfoHero VERSION ${OLFH_VERSION} LANGUAGES C CXX)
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
target_compile_definitions(Op1LfoHero PRIVATE OLFH_VERSION="${OLFH_VERSION}")
target_link_libraries(Op1LfoHero PRIVATE sdk
    ${CMAKE_CURRENT_SOURCE_DIR}/build/libolfh.a
    "-framework CoreMIDI" "-framework CoreFoundation" "-framework Foundation" "-framework AppKit" "-framework SwiftUI")
# Export only the three entry points the host looks for (not the Swift engine's symbols).
target_link_options(Op1LfoHero PRIVATE -L/usr/lib/swift -Wl,-rpath,/usr/lib/swift
    -Wl,-exported_symbols_list,${CMAKE_CURRENT_SOURCE_DIR}/build/vst3sdk/public.sdk/source/main/macexport.exp)
