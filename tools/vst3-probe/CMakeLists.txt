cmake_minimum_required(VERSION 3.22)
project(Vst3Probe VERSION 0.0.1)

# Throwaway experiment (notes/PLANS.md, "op1 lfo hero in Ableton Live", E2). Not a product.
# JUCE is fetched into build/_deps (gitignored); pin a tag so the result is reproducible.
include(FetchContent)
FetchContent_Declare(JUCE
    GIT_REPOSITORY https://github.com/juce-framework/JUCE.git
    GIT_TAG 8.0.6
    GIT_SHALLOW TRUE)
FetchContent_MakeAvailable(JUCE)

juce_add_plugin(Vst3Probe
    COMPANY_NAME "andrew ralon (experiment)"
    BUNDLE_ID com.andrewralon.op1-lfo-hero.vst3probe
    PLUGIN_MANUFACTURER_CODE Arlx   # deliberately NOT the frozen Arln of the real plug-in
    PLUGIN_CODE Prbe
    FORMATS VST3
    PRODUCT_NAME "op1 lfo hero VST3 probe"
    IS_SYNTH TRUE                   # an instrument: Live gives a VST *instrument* a MIDI-out path
    NEEDS_MIDI_INPUT TRUE            # Live rejects a VST3 instrument with no event input bus
    NEEDS_MIDI_OUTPUT TRUE
    IS_MIDI_EFFECT FALSE
    COPY_PLUGIN_AFTER_BUILD TRUE)   # to ~/Library/Audio/Plug-Ins/VST3

target_sources(Vst3Probe PRIVATE Source/ProbeProcessor.cpp)
target_compile_definitions(Vst3Probe PUBLIC
    JUCE_WEB_BROWSER=0 JUCE_USE_CURL=0 JUCE_VST3_CAN_REPLACE_VST2=0)
target_link_libraries(Vst3Probe PRIVATE
    juce::juce_audio_utils juce::juce_audio_processors "-framework CoreMIDI"
    PUBLIC juce::juce_recommended_config_flags juce::juce_recommended_warning_flags)
