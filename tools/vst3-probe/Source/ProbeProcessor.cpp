// Throwaway probe for notes/PLANS.md "op1 lfo hero in Ableton Live", step E2.
//
// Question: does a VST3 *instrument* put CCs on several MIDI channels out of Live to a hardware
// port with the channels intact? (Ableton: "Live merges all MIDI channels to one channel when
// being routed internally from track to track".)
//
// Once a second it sends, on channels 1-4, controller 20+ch with value ch*25 + step (step counts
// 0-9). Each channel has its own CC number *and* its own value band, so a monitor shows at a
// glance whether channels survived (channel stays 1-4) or collapsed (all one channel).
// It makes no sound and ignores the transport on purpose: the first test is routing, not sync.
#include <juce_audio_processors/juce_audio_processors.h>

class ProbeProcessor final : public juce::AudioProcessor
{
public:
    ProbeProcessor()
        : AudioProcessor(BusesProperties().withOutput("Output", juce::AudioChannelSet::stereo(), true)) {}

    const juce::String getName() const override { return "op1 lfo hero VST3 probe"; }
    bool acceptsMidi() const override { return true; }   // Live needs an event input bus on an instrument
    bool producesMidi() const override { return true; }
    bool isMidiEffect() const override { return false; }
    double getTailLengthSeconds() const override { return 0.0; }

    void prepareToPlay(double sampleRate, int) override
    {
        samplesPerStep = juce::jmax(1, (int) sampleRate);
        samplesToNext = 0;
        step = 0;
    }
    void releaseResources() override {}

    void processBlock(juce::AudioBuffer<float>& audio, juce::MidiBuffer& midi) override
    {
        audio.clear();
        midi.clear();
        const int n = audio.getNumSamples();
        int pos = 0;
        while (pos < n)
        {
            if (samplesToNext == 0)
            {
                for (int ch = 1; ch <= 4; ++ch)
                    midi.addEvent(juce::MidiMessage::controllerEvent(ch, 20 + ch, ch * 25 + step), pos);
                step = (step + 1) % 10;
                samplesToNext = samplesPerStep;
            }
            const int run = juce::jmin(n - pos, samplesToNext);
            pos += run;
            samplesToNext -= run;
        }
    }

    juce::AudioProcessorEditor* createEditor() override { return new juce::GenericAudioProcessorEditor(*this); }
    bool hasEditor() const override { return true; }
    int getNumPrograms() override { return 1; }
    int getCurrentProgram() override { return 0; }
    void setCurrentProgram(int) override {}
    const juce::String getProgramName(int) override { return {}; }
    void changeProgramName(int, const juce::String&) override {}
    void getStateInformation(juce::MemoryBlock&) override {}
    void setStateInformation(const void*, int) override {}

private:
    int samplesPerStep = 44100, samplesToNext = 0, step = 0;
    JUCE_DECLARE_NON_COPYABLE_WITH_LEAK_DETECTOR(ProbeProcessor)
};

juce::AudioProcessor* JUCE_CALLTYPE createPluginFilter() { return new ProbeProcessor(); }
