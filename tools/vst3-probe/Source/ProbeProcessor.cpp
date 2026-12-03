// Throwaway probe for notes/PLANS.md "op1 lfo hero in Ableton Live", step E2.
//
// Question: does a VST3 *instrument* put CCs on several MIDI channels out of Live to a hardware
// port with the channels intact? (Ableton: "Live merges all MIDI channels to one channel when
// being routed internally from track to track".)
//
// (Tests E2-E7, in git history: a once-a-second probe on channels 1-4. The current build is the E8 timing test below.)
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
#include <mach/mach_time.h>
#include <cmath>

// Third test (PLANS.md E8): host sync and timing. While Live's transport plays, the probe sends a
// controller on every 16th note of the host's playhead, by three paths, value = 16th index % 128:
//   CC 21 on ch 1 through Live's routing, at the 16th's sample offset in the block
//   CC 41 on ch 1 straight to CoreMIDI, sent as soon as the block that holds the 16th is processed
//   CC 61 on ch 1 straight to CoreMIDI, timestamped at the 16th's own moment (now + its offset)
// `tools/midi/miditimes` stamps the arrivals and compares the paths. Nothing is sent while stopped.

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
    void cc(int channel1to16, int controller, int value, MIDITimeStamp when = 0) const
    {
        const Byte bytes[3] = { Byte(0xB0 | ((channel1to16 - 1) & 0x0F)), Byte(controller & 0x7F), Byte(value & 0x7F) };
        Byte buf[64];
        auto* list = reinterpret_cast<MIDIPacketList*>(buf);
        auto* pkt = MIDIPacketListInit(list);
        MIDIPacketListAdd(list, sizeof(buf), pkt, when, 3, bytes);
        MIDISend(port, dest, list);
    }
};

class ProbeProcessor final : public juce::AudioProcessor
{
public:
    ProbeProcessor()
        : AudioProcessor(BusesProperties().withOutput("Output", juce::AudioChannelSet::stereo(), true))
    {
        direct = std::make_unique<DirectOut>("IAC");
    }

    const juce::String getName() const override { return "op1 lfo hero VST3 probe"; }
    bool acceptsMidi() const override { return true; }   // Live needs an event input bus on an instrument
    bool producesMidi() const override { return true; }
    bool isMidiEffect() const override { return false; }
    double getTailLengthSeconds() const override { return 0.0; }

    void prepareToPlay(double sr, int) override
    {
        sampleRate = sr;
        lastK = -1;
        mach_timebase_info_data_t tb;
        mach_timebase_info(&tb);
        nsToMach = double(tb.denom) / double(tb.numer);   // mach ticks per nanosecond
    }
    void releaseResources() override {}

    void processBlock(juce::AudioBuffer<float>& audio, juce::MidiBuffer& midi) override
    {
        audio.clear();
        midi.clear();
        const int n = audio.getNumSamples();

        auto* head = getPlayHead();
        if (head == nullptr) return;
        auto info = head->getPosition();
        if (! info.hasValue()) return;
        const auto bpm = info->getBpm();
        const auto ppq = info->getPpqPosition();
        if (! info->getIsPlaying() || ! bpm.hasValue() || ! ppq.hasValue())
        {
            lastK = -1;   // stopped: the next play starts over
            return;
        }

        // 16ths per sample, and the 16ths whose boundary falls inside this block
        const double perSample = *bpm / 60.0 * 4.0 / sampleRate;
        const double startQ = *ppq * 4.0;
        const double endQ = startQ + perSample * n;
        long long k = (long long) std::ceil(startQ);
        if (k <= lastK && startQ < (double) lastK - 2.0) lastK = k - 1;   // the playhead jumped back (loop)
        const uint64_t nowTicks = mach_absolute_time();
        for (; (double) k < endQ; ++k)
        {
            if (k <= lastK) continue;
            lastK = k;
            const int offset = juce::jlimit(0, n - 1, (int) std::lround(((double) k - startQ) / perSample));
            const int value = (int) (k % 128);
            midi.addEvent(juce::MidiMessage::controllerEvent(1, 21, value), offset);
            if (direct != nullptr && direct->ok())
            {
                direct->cc(1, 41, value);
                const double offsetNs = 1.0e9 * offset / sampleRate;
                direct->cc(1, 61, value, nowTicks + (uint64_t) (offsetNs * nsToMach));
            }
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
    double sampleRate = 44100.0, nsToMach = 1.0;
    long long lastK = -1;
    std::unique_ptr<DirectOut> direct;
    JUCE_DECLARE_NON_COPYABLE_WITH_LEAK_DETECTOR(ProbeProcessor)
};

juce::AudioProcessor* JUCE_CALLTYPE createPluginFilter() { return new ProbeProcessor(); }
