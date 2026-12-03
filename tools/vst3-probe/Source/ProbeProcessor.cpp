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
//
// Second test (PLANS.md E6): the plug-in also opens a hardware/virtual MIDI output itself (the
// first port whose name contains "IAC") and sends CC 40+ch = ch*25 + step on channels 1-4
// straight to it, bypassing Live's routing. If those arrive on channels 1-4 while the CCs that
// went through Live (21-24) collapse, the plug-in can reach every channel by owning its output.
#include <juce_audio_processors/juce_audio_processors.h>
#include <CoreMIDI/CoreMIDI.h>

// Raw CoreMIDI, the way the app's USBMidi.swift does it (JUCE's MidiOutput is not linked in, and
// JUCE users report it misbehaving from a VST3 in Live). Sends to the first destination whose name
// contains `needle`, timestamp 0 = now.
struct DirectOut
{
    MIDIClientRef client = 0;
    MIDIPortRef port = 0;
    MIDIEndpointRef dest = 0;

    explicit DirectOut(const char* needle)
    {
        MIDIClientCreate(CFSTR("op1 lfo hero probe"), nullptr, nullptr, &client);
        MIDIOutputPortCreate(client, CFSTR("probe out"), &port);
        for (ItemCount i = 0; i < MIDIGetNumberOfDestinations(); ++i)
        {
            auto e = MIDIGetDestination(i);
            CFStringRef name = nullptr;
            MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &name);
            if (name != nullptr)
            {
                const bool hit = juce::String::fromCFString(name).containsIgnoreCase(needle);
                CFRelease(name);
                if (hit) { dest = e; break; }
            }
        }
    }
    bool ok() const { return dest != 0; }
    void cc(int channel1to16, int controller, int value) const
    {
        const Byte bytes[3] = { Byte(0xB0 | ((channel1to16 - 1) & 0x0F)), Byte(controller & 0x7F), Byte(value & 0x7F) };
        Byte buf[64];
        auto* list = reinterpret_cast<MIDIPacketList*>(buf);
        auto* pkt = MIDIPacketListInit(list);
        MIDIPacketListAdd(list, sizeof(buf), pkt, 0, 3, bytes);
        MIDISend(port, dest, list);
    }
};

class ProbeProcessor final : public juce::AudioProcessor
{
public:
    ProbeProcessor()
        : AudioProcessor(BusesProperties().withOutput("Output", juce::AudioChannelSet::stereo(), true))
    {
        direct = std::make_unique<DirectOut>("OP-1");
    }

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
                {
                    midi.addEvent(juce::MidiMessage::controllerEvent(ch, 20 + ch, ch * 25 + step), pos);
                    if (direct != nullptr && direct->ok())   // the direct path: not through Live's routing at all
                        direct->cc(ch, 10, (ch - 1) * 42 + (ch == 4 ? 1 : 0));   // pan: ch1 0, ch2 42, ch3 84, ch4 127
                }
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
    std::unique_ptr<DirectOut> direct;
    JUCE_DECLARE_NON_COPYABLE_WITH_LEAK_DETECTOR(ProbeProcessor)
};

juce::AudioProcessor* JUCE_CALLTYPE createPluginFilter() { return new ProbeProcessor(); }
