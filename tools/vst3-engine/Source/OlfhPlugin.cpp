// V0 spike (notes/PLANS.md, "The real plug-in: scope and plan"): a bare VST3 instrument on the
// Steinberg SDK (MIT) that runs the shipping Swift engine through olfh.h and sends what it
// generates straight to a CoreMIDI port, each message timestamped to its own moment (E8).
//
// Pass: Steinberg's validator passes, Live loads it, the CCs reach the OP-1, the bundle signs.
// Throwaway: parameters, state, panel and a port picker are steps V2-V4. For now slot 0 is hard-set
// to an OP-1 track-1 pan LFO, and the port is the first destination whose name contains
// $OLFH_PORT (default "OP-1").
#include "public.sdk/source/main/pluginfactory.h"
#include "public.sdk/source/vst/vsteditcontroller.h"
#include "public.sdk/source/vst/vstaudioeffect.h"
#include "pluginterfaces/vst/ivstevents.h"
#include "pluginterfaces/vst/ivstprocesscontext.h"
#include "pluginterfaces/vst/vsttypes.h"

#include <CoreMIDI/CoreMIDI.h>
#include <mach/mach_time.h>
#include <cstdlib>
#include <cstring>
#include <os/log.h>

extern "C" {
#include "olfh.h"
}

using namespace Steinberg;
using namespace Steinberg::Vst;

static const FUID kProcessorUID(0x7A3C1E55, 0x4B2D4F10, 0x9D6A0C21, 0x5E8B1F01);
static const FUID kControllerUID(0x7A3C1E55, 0x4B2D4F10, 0x9D6A0C21, 0x5E8B1F02);

namespace {

/// Raw CoreMIDI, as in the Logic app (USBMidi.swift) and as measured in the Live experiments.
struct DirectOut
{
    MIDIClientRef client = 0;
    MIDIPortRef port = 0;
    MIDIEndpointRef dest = 0;
    double nsToMach = 1.0;

    explicit DirectOut(const char* needle)
    {
        mach_timebase_info_data_t tb;
        mach_timebase_info(&tb);
        nsToMach = double(tb.denom) / double(tb.numer);
        MIDIClientCreate(CFSTR("op1 lfo hero"), nullptr, nullptr, &client);
        MIDIOutputPortCreate(client, CFSTR("out"), &port);
        CFStringRef want = CFStringCreateWithCString(nullptr, needle, kCFStringEncodingUTF8);
        for (ItemCount i = 0; i < MIDIGetNumberOfDestinations() && dest == 0; ++i)
        {
            MIDIEndpointRef e = MIDIGetDestination(i);
            CFStringRef name = nullptr;
            MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &name);
            if (name != nullptr)
            {
                if (CFStringFindWithOptions(name, want, CFRangeMake(0, CFStringGetLength(name)),
                                            kCFCompareCaseInsensitive, nullptr))
                    dest = e;
                CFRelease(name);
            }
        }
        CFRelease(want);
    }
    ~DirectOut()
    {
        if (port) MIDIPortDispose(port);
        if (client) MIDIClientDispose(client);
    }
    bool ok() const { return dest != 0; }
    void send(uint8_t s, uint8_t d1, uint8_t d2, uint64_t whenTicks) const
    {
        const Byte bytes[3] = { s, d1, d2 };
        Byte buf[64];
        auto* list = reinterpret_cast<MIDIPacketList*>(buf);
        auto* pkt = MIDIPacketListInit(list);
        MIDIPacketListAdd(list, sizeof(buf), pkt, whenTicks, 3, bytes);
        MIDISend(port, dest, list);
    }
};

} // namespace

class OlfhProcessor : public AudioEffect
{
public:
    OlfhProcessor() { setControllerClass(kControllerUID); }

    tresult PLUGIN_API initialize(FUnknown* context) SMTG_OVERRIDE
    {
        tresult r = AudioEffect::initialize(context);
        if (r != kResultOk) return r;
        addAudioOutput(STR16("Stereo Out"), SpeakerArr::kStereo);
        addEventInput(STR16("MIDI In"), 1);   // Live refuses an instrument without an event input
        return kResultOk;
    }

    tresult PLUGIN_API setupProcessing(ProcessSetup& setup) SMTG_OVERRIDE
    {
        sampleRate = setup.sampleRate;
        return AudioEffect::setupProcessing(setup);
    }

    tresult PLUGIN_API setActive(TBool state) SMTG_OVERRIDE
    {
        if (state && engine == nullptr)
        {
            engine = olfh_create();
            // Slot 0: an OP-1 track-1 pan LFO. Every other slot off.
            for (uint64_t s = 1; s < 8; ++s) olfh_set(engine, 100 + s * 20 + 0, 0);
            olfh_set(engine, 100 + 0, 1);    // on
            olfh_set(engine, 100 + 1, 1);    // track 1
            olfh_set(engine, 100 + 2, 1);    // OP-1 parameter 1 = pan
            olfh_set(engine, 100 + 3, 0);    // sine
            olfh_set(engine, 100 + 4, 3);    // rate index
            olfh_set(engine, 100 + 5, 50);   // centre
            olfh_set(engine, 100 + 6, 40);   // depth
            const char* want = std::getenv("OLFH_PORT");
            out = new DirectOut(want != nullptr ? want : "OP-1");
            mirror = new DirectOut("IAC");   // a second copy, so a monitor on the IAC bus sees what is sent
            os_log(OS_LOG_DEFAULT, "olfh: active; port %{public}s found=%d, mirror found=%d",
                   want != nullptr ? want : "OP-1", (int) out->ok(), (int) mirror->ok());
        }
        else if (!state && engine != nullptr)
        {
            delete out; out = nullptr;
            delete mirror; mirror = nullptr;
            olfh_destroy(engine); engine = nullptr;
        }
        return AudioEffect::setActive(state);
    }

    tresult PLUGIN_API process(ProcessData& data) SMTG_OVERRIDE
    {
        for (int32 b = 0; b < data.numOutputs; ++b)
        {
            for (int32 c = 0; c < data.outputs[b].numChannels; ++c)
                if (data.outputs[b].channelBuffers32 != nullptr && data.outputs[b].channelBuffers32[c] != nullptr)
                    std::memset(data.outputs[b].channelBuffers32[c], 0, sizeof(float) * (size_t) data.numSamples);
            data.outputs[b].silenceFlags = ~(uint64) 0;
        }
        if (engine == nullptr) return kResultOk;

        bool playing = false;
        double beat = 0, tempo = 120, beatsPerBar = 4, meterBeat = 1, barStart = 0;
        if (const ProcessContext* pc = data.processContext)
        {
            playing = (pc->state & ProcessContext::kPlaying) != 0;
            if (pc->state & ProcessContext::kTempoValid) tempo = pc->tempo;
            if (pc->state & ProcessContext::kProjectTimeMusicValid) beat = pc->projectTimeMusic;
            if ((pc->state & ProcessContext::kTimeSigValid) && pc->timeSigNumerator > 0 && pc->timeSigDenominator > 0)
            {
                meterBeat = 4.0 / pc->timeSigDenominator;
                beatsPerBar = pc->timeSigNumerator * meterBeat;
            }
            if (pc->state & ProcessContext::kBarPositionValid) barStart = pc->barPositionMusic;
        }

        olfh_render(engine, sampleCounter, playing, beat, tempo, sampleRate, data.numSamples,
                    beatsPerBar, meterBeat, barStart);

        const int32_t produced = olfh_out_count(engine);
        if (out != nullptr || mirror != nullptr)
        {
            const uint64_t now = mach_absolute_time();
            for (int32_t i = 0; i < produced; ++i)
            {
                int64_t e[4];
                olfh_out_get(engine, i, e);
                int64_t offset = e[0] - sampleCounter;
                if (offset < 0) offset = 0;
                const double ns = 1.0e9 * (double) offset / sampleRate;
                if (out != nullptr && out->ok())
                    out->send((uint8_t) e[1], (uint8_t) e[2], (uint8_t) e[3], now + (uint64_t) (ns * out->nsToMach));
                if (mirror != nullptr && mirror->ok())
                    mirror->send((uint8_t) e[1], (uint8_t) e[2], (uint8_t) e[3], now + (uint64_t) (ns * mirror->nsToMach));
                ++sent;
            }
        }
        // Once a second: what the host says and what came out.
        blocks += 1;
        samplesSinceLog += data.numSamples;
        if (samplesSinceLog >= (int64_t) sampleRate)
        {
            samplesSinceLog = 0;
            os_log(OS_LOG_DEFAULT, "olfh: blocks=%lld playing=%d beat=%.3f tempo=%.2f ctx=%d sent=%lld",
                   (long long) blocks, (int) playing, beat, tempo, (int) (data.processContext != nullptr), (long long) sent);
        }
        sampleCounter += data.numSamples;
        return kResultOk;
    }

    static FUnknown* createInstance(void*) { return (IAudioProcessor*) new OlfhProcessor(); }

private:
    OlfhHandle engine = nullptr;
    DirectOut* out = nullptr;
    DirectOut* mirror = nullptr;
    int64_t blocks = 0, sent = 0, samplesSinceLog = 0;
    double sampleRate = 44100.0;
    int64_t sampleCounter = 0;
};

class OlfhController : public EditController
{
public:
    static FUnknown* createInstance(void*) { return (IEditController*) new OlfhController(); }
};

// Called by the SDK's module entry points when the host loads and unloads the bundle.
bool InitModule() { return true; }
bool DeinitModule() { return true; }

BEGIN_FACTORY_DEF("andrew ralon (experiment)", "", "")
    DEF_CLASS2(INLINE_UID_FROM_FUID(kProcessorUID), PClassInfo::kManyInstances, kVstAudioEffectClass,
               "op1 lfo hero V0 spike", Vst::kDistributable, Vst::PlugType::kInstrumentSynth, "0.0.1",
               kVstVersionString, OlfhProcessor::createInstance)
    DEF_CLASS2(INLINE_UID_FROM_FUID(kControllerUID), PClassInfo::kManyInstances, kVstComponentControllerClass,
               "op1 lfo hero V0 spike controller", 0, "", "0.0.1", kVstVersionString,
               OlfhController::createInstance)
END_FACTORY
