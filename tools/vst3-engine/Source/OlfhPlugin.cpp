// op1 lfo hero as a VST3 instrument (notes/PLANS.md, "The real plug-in: scope and plan", step V2).
//
// A thin shell: the engine is the shipping Swift one (`LfoRenderCore`, through olfh.h), the
// parameters are its published list (`LfoParamDescriptors`), the state is its JSON state, and what
// it generates goes straight to the device's CoreMIDI port, each message timestamped to its own
// moment (measured in notes/PLANS.md, E6-E9). The host's transport and tempo drive the LFOs.
//
// Still to come (V3, V4): a port picker and hot-plug handling, the panel. For now the port is the
// first destination whose name contains one of the current device's name fragments (or
// $OLFH_PORT), looked up when the plug-in is activated.
#include "public.sdk/source/main/pluginfactory.h"
#include "public.sdk/source/vst/vsteditcontroller.h"
#include "public.sdk/source/vst/vstaudioeffect.h"
#include "pluginterfaces/base/ibstream.h"
#include "pluginterfaces/gui/iplugview.h"
#include "public.sdk/source/common/pluginview.h"
#include "pluginterfaces/vst/ivstmessage.h"
#include "pluginterfaces/vst/ivstevents.h"
#include "pluginterfaces/vst/ivstparameterchanges.h"
#include "pluginterfaces/vst/ivstprocesscontext.h"
#include "pluginterfaces/vst/vsttypes.h"

#include <CoreFoundation/CoreFoundation.h>
#include <CoreMIDI/CoreMIDI.h>
#include <dispatch/dispatch.h>
#include <mach/mach_time.h>
#include <os/log.h>
#include <atomic>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

extern "C" {
#include "olfh.h"
}

using namespace Steinberg;
using namespace Steinberg::Vst;

static const FUID kProcessorUID(0x7A3C1E55, 0x4B2D4F10, 0x9D6A0C21, 0x5E8B1F01);
static const FUID kControllerUID(0x7A3C1E55, 0x4B2D4F10, 0x9D6A0C21, 0x5E8B1F02);

namespace {

/// The factory presets are one program list; its parameter's id is the list's id. Parameter ids are
/// the engine's own addresses (0-259), so this is clear of them.
constexpr ProgramListID kPresetListId = 1000;

/// The engine, shared between the processor and the controller (the panel draws its live state:
/// the LFO clock, each slot's last value). The processor makes it and tells the controller which one
/// by id in a message; each side holds a reference, so it lives as long as either needs it. (The VST3
/// split of processor and controller is kept for everything but this read-only view.)
struct Engine
{
    OlfhHandle h;
    std::atomic<uint32_t> portMask{0};   // bit d: device d's port is found (written by the port router)
    Engine() : h(olfh_create()) {}
    ~Engine() { olfh_destroy(h); }
};

std::mutex gRegistryMutex;
std::unordered_map<int64_t, std::weak_ptr<Engine>> gRegistry;
std::atomic<int64_t> gNextEngineId{1};

// MARK: - The engine's parameter list, as the shell needs it

struct Desc
{
    uint64_t address = 0;
    double min = 0, max = 1, def = 0;
    int unit = 0;                 // 0 indexed, 1 bpm, 2 generic
    int stringCount = 0;          // 0 = a plain number
    std::string id, name, groupId, groupName;
    std::vector<std::string> strings;
    bool isMenu() const { return stringCount > 0; }
};

std::string text(int32_t i, int32_t field, int32_t k = 0)
{
    char buf[256];
    olfh_desc_text(i, field, k, buf, sizeof(buf));
    return buf;
}

const std::vector<Desc>& descriptors()
{
    static const std::vector<Desc> all = [] {
        std::vector<Desc> v;
        for (int32_t i = 0, n = olfh_desc_count(); i < n; ++i)
        {
            Desc d;
            d.address = olfh_desc_address(i);
            d.min = olfh_desc_min(i);
            d.max = olfh_desc_max(i);
            d.def = olfh_desc_default(i);
            d.unit = olfh_desc_unit(i);
            d.stringCount = olfh_desc_string_count(i);
            d.id = text(i, 0);
            d.name = text(i, 1);
            d.groupId = text(i, 2);
            d.groupName = text(i, 3);
            for (int k = 0; k < d.stringCount; ++k) d.strings.push_back(text(i, 4, k));
            v.push_back(std::move(d));
        }
        return v;
    }();
    return all;
}

const Desc* find(ParamID id)
{
    static const std::unordered_map<uint64_t, const Desc*> byAddress = [] {
        std::unordered_map<uint64_t, const Desc*> m;
        for (const auto& d : descriptors()) m[d.address] = &d;
        return m;
    }();
    auto it = byAddress.find(id);
    return it == byAddress.end() ? nullptr : it->second;
}

/// A normalized host value → the engine's plain value, as the controller's own parameter objects
/// convert (a menu: the nearest index; a number: linear).
double toPlain(const Desc& d, ParamValue norm)
{
    if (norm < 0) norm = 0;
    if (norm > 1) norm = 1;
    if (d.isMenu()) return std::floor(norm * (d.stringCount - 1) + 0.5);
    return d.min + norm * (d.max - d.min);
}

ParamValue toNormalized(const Desc& d, double plain)
{
    const double span = d.max - d.min;
    return span <= 0 ? 0 : std::fmin(1.0, std::fmax(0.0, (plain - d.min) / span));
}

/// Which device the plug-in drives: the rule is shared with the Audio Unit (`LfoDeviceAuto.resolve`). By hand it is
/// the device menu's choice. In "auto" it is the connected one. The processor and the controller both use it, from
/// the same found-mask, so the panel shows the device that is really driven.
int resolveDevice(bool autoOn, uint32_t foundMask, int manual)
{
    return (int) olfh_resolve_device(autoOn ? 1 : 0, foundMask, manual);
}

/// UTF-8 → the SDK's UTF-16 `String128` (the ratio labels contain "×").
void toTChar(const std::string& s, TChar* out, int cap = 128)
{
    CFStringRef cf = CFStringCreateWithBytes(nullptr, (const UInt8*) s.data(), (CFIndex) s.size(), kCFStringEncodingUTF8, false);
    CFIndex n = 0;
    if (cf != nullptr)
    {
        n = CFStringGetLength(cf);
        if (n > cap - 1) n = cap - 1;
        CFStringGetCharacters(cf, CFRangeMake(0, n), (UniChar*) out);
        CFRelease(cf);
    }
    out[n] = 0;
}

// MARK: - CoreMIDI out (as measured in the Live experiments, E6-E9)

std::vector<std::string> portNeedles(int device)
{
    if (const char* want = std::getenv("OLFH_PORT")) return { want };
    std::vector<std::string> out;
    for (int32_t k = 0, n = olfh_device_token_count(device); k < n; ++k)
    {
        char buf[64];
        olfh_device_token(device, k, buf, sizeof(buf));
        out.push_back(buf);
    }
    return out;
}

/// Owns the MIDI client and output port, and keeps track of where each device's port is.
///
/// Nothing here is touched by the render thread except `send`, which reads an atomic and calls
/// `MIDISend`. Everything else runs on a background timer once a second: it looks for each device's
/// port again (so an unplugged and replugged device, or one switched on after the host started, is
/// found without reloading the plug-in; CoreMIDI's own change notification only reaches a thread with a
/// run loop, which a host may not give us), skips offline endpoints (unplugging leaves stale
/// same-named ones behind), and tells the app a plug-in is sending (`PluginPresence`).
class PortRouter
{
public:
    static constexpr int kMaxDevices = 8;

    PortRouter(std::atomic<uint32_t>* foundMask, const std::string& initialChoice) : choice(initialChoice), devices(std::min((int) olfh_device_count(), (int) kMaxDevices)), mask(foundMask)
    {
        mach_timebase_info_data_t tb;
        mach_timebase_info(&tb);
        nsToMach = double(tb.denom) / double(tb.numer);
        MIDIClientCreate(CFSTR("op1 lfo hero"), nullptr, nullptr, &client);
        MIDIOutputPortCreate(client, CFSTR("out"), &port);
        for (int d = 0; d < kMaxDevices; ++d) { dest[d] = 0; sent[d] = 0; lastSend[d] = 0; }
        rescan();

        queue = dispatch_queue_create("op1 lfo hero ports", DISPATCH_QUEUE_SERIAL);
        timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC, NSEC_PER_SEC / 10);
        dispatch_source_set_event_handler(timer, ^{ this->tick(); });
        dispatch_resume(timer);
    }

    ~PortRouter()
    {
        dispatch_source_cancel(timer);
        dispatch_sync(queue, ^{});   // a tick in flight finishes before anything is torn down
        dispatch_release(timer);
        dispatch_release(queue);
        if (port) MIDIPortDispose(port);
        if (client) MIDIClientDispose(client);
    }

    /// Render thread. One message, at `now + offsetNs`.
    void send(int device, const int64_t* e, uint64_t whenTicks)
    {
        if (device < 0 || device >= devices) return;
        const MIDIEndpointRef to = dest[device].load(std::memory_order_relaxed);
        if (to == 0) return;
        const Byte bytes[3] = { (Byte) e[1], (Byte) e[2], (Byte) e[3] };
        Byte buf[64];
        auto* list = reinterpret_cast<MIDIPacketList*>(buf);
        auto* pkt = MIDIPacketListInit(list);
        MIDIPacketListAdd(list, sizeof(buf), pkt, whenTicks, (ByteCount) e[4], bytes);
        MIDISend(port, to, list);
        sent[device].fetch_add(1, std::memory_order_relaxed);
        lastSend[device].store(mach_absolute_time(), std::memory_order_relaxed);
    }

    /// Render thread, once per block: which device this instance drives, and whether the host is playing.
    void noteBlock(int device, bool playing)
    {
        currentDevice.store(device, std::memory_order_relaxed);
        if (playing) playingMark.store(mach_absolute_time(), std::memory_order_relaxed);
    }

    bool found(int device) const { return device >= 0 && device < devices && dest[device].load() != 0; }

    /// Not the render thread. "" = find the device's port by name.
    void setChoice(const std::string& name)
    {
        { std::lock_guard<std::mutex> lock(choiceMutex); choice = name; }
        rescan();
    }
    double ticksPerNs() const { return nsToMach; }

private:
    /// The first online destination whose display name contains any of `needles`.
    static MIDIEndpointRef findDestination(const std::vector<std::string>& needles, bool exact = false)
    {
        for (ItemCount i = 0; i < MIDIGetNumberOfDestinations(); ++i)
        {
            MIDIEndpointRef e = MIDIGetDestination(i);
            SInt32 offline = 0;
            MIDIObjectGetIntegerProperty(e, kMIDIPropertyOffline, &offline);
            if (offline != 0) continue;
            CFStringRef name = nullptr;
            MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &name);
            if (name == nullptr) continue;
            bool hit = false;
            for (const auto& needle : needles)
            {
                CFStringRef want = CFStringCreateWithCString(nullptr, needle.c_str(), kCFStringEncodingUTF8);
                hit = exact ? CFStringCompare(name, want, 0) == kCFCompareEqualTo
                            : CFStringFindWithOptions(name, want, CFRangeMake(0, CFStringGetLength(name)), kCFCompareCaseInsensitive, nullptr);
                CFRelease(want);
                if (hit) break;
            }
            CFRelease(name);
            if (hit) return e;
        }
        return 0;
    }

    void rescan()
    {
        for (int d = 0; d < devices; ++d)
        {
            std::string picked;
            { std::lock_guard<std::mutex> lock(choiceMutex); picked = choice; }
            // A port the user picked is exact and the same for every device (one instance drives one).
            const MIDIEndpointRef now = picked.empty() ? findDestination(portNeedles(d)) : findDestination({ picked }, true);
            const MIDIEndpointRef before = dest[d].exchange(now);
            if (now != before)
                os_log(OS_LOG_DEFAULT, "olfh: device %d port %{public}s", d, now != 0 ? "found" : "lost");
            if (mask != nullptr)
            {
                if (now != 0) mask->fetch_or(1u << d); else mask->fetch_and(~(1u << d));
            }
        }
    }

    /// Once a second: look for the ports again, and say "a plug-in is sending" for the device this
    /// instance drives, as the Audio Unit does: while the host is playing and something has been
    /// sent, or while something was sent in the last few seconds (a free-running LFO). Not only when
    /// a message went out in the last second: a slow LFO's value can sit still for longer than that.
    void tick()
    {
        rescan();
        const uint64_t now = mach_absolute_time();
        auto ticks = [this](double seconds) { return (uint64_t) (seconds * 1.0e9 * nsToMach); };
        const int d = currentDevice.load(std::memory_order_relaxed);
        if (d < 0 || d >= devices || dest[d].load() == 0 || sent[d].load() == 0) return;
        const bool playing = now - playingMark.load(std::memory_order_relaxed) < ticks(1.5);
        const bool recent = now - lastSend[d].load(std::memory_order_relaxed) < ticks(3.0);
        if (playing || recent) olfh_presence_post(d);
    }

    std::mutex choiceMutex;
    std::string choice;
    const int devices;
    std::atomic<uint32_t>* mask;           // the engine's: which devices' ports are found
    MIDIClientRef client = 0;
    MIDIPortRef port = 0;
    double nsToMach = 1.0;
    std::atomic<MIDIEndpointRef> dest[kMaxDevices];
    std::atomic<int64_t> sent[kMaxDevices];
    std::atomic<uint64_t> lastSend[kMaxDevices];
    std::atomic<int> currentDevice{0};
    std::atomic<uint64_t> playingMark{0};
    dispatch_queue_t queue = nullptr;
    dispatch_source_t timer = nullptr;
};

/// The SDK's UTF-16 → UTF-8 (message strings).
std::string fromTChar(const TChar* t)
{
    CFIndex n = 0;
    while (t[n] != 0) ++n;
    CFStringRef cf = CFStringCreateWithCharacters(nullptr, (const UniChar*) t, n);
    char buf[512] = {0};
    if (cf != nullptr)
    {
        CFStringGetCString(cf, buf, sizeof(buf), kCFStringEncodingUTF8);
        CFRelease(cf);
    }
    return buf;
}

/// Every online MIDI destination's display name (what the port picker lists).
std::vector<std::string> destinationNames()
{
    std::vector<std::string> out;
    for (ItemCount i = 0; i < MIDIGetNumberOfDestinations(); ++i)
    {
        MIDIEndpointRef e = MIDIGetDestination(i);
        SInt32 offline = 0;
        MIDIObjectGetIntegerProperty(e, kMIDIPropertyOffline, &offline);
        CFStringRef name = nullptr;
        MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &name);
        if (name == nullptr) continue;
        char buf[512] = {0};
        CFStringGetCString(name, buf, sizeof(buf), kCFStringEncodingUTF8);
        CFRelease(name);
        if (offline == 0 && buf[0] != 0) out.push_back(buf);
    }
    return out;
}

/// All bytes of a stream.
std::vector<uint8_t> readAll(IBStream* stream)
{
    std::vector<uint8_t> bytes;
    uint8_t chunk[4096];
    int32 got = 0;
    while (stream != nullptr && stream->read(chunk, sizeof(chunk), &got) == kResultOk && got > 0)
        bytes.insert(bytes.end(), chunk, chunk + got);
    return bytes;
}

} // namespace

// MARK: - Processor

class OlfhProcessor : public AudioEffect
{
public:
    OlfhProcessor()
    {
        setControllerClass(kControllerUID);
        shared = std::make_shared<Engine>();
        engine = shared->h;
        engineId = gNextEngineId++;
        packed.assign((size_t) olfh_event_capacity() * 4, 0);   // the host's events for one block, allocated here, never on the audio thread
        std::lock_guard<std::mutex> lock(gRegistryMutex);
        gRegistry[engineId] = shared;
    }

    ~OlfhProcessor() override
    {
        std::lock_guard<std::mutex> lock(gRegistryMutex);
        gRegistry.erase(engineId);
    }

    /// Live logs a warning when this is not implemented; there is nothing to prepare here.
    tresult PLUGIN_API setProcessing(TBool) SMTG_OVERRIDE { return kResultOk; }

    /// The controller's panel picks the MIDI port by message (`olfh.port`: "" = automatic).
    tresult PLUGIN_API notify(IMessage* message) SMTG_OVERRIDE
    {
        if (message != nullptr && std::strcmp(message->getMessageID(), "olfh.port") == 0)
        {
            TChar name[256] = {0};
            message->getAttributes()->getString("name", name, sizeof(name));
            setPortChoice(fromTChar(name));
            return kResultOk;
        }
        if (message != nullptr && std::strcmp(message->getMessageID(), "olfh.auto") == 0)
        {
            int64 on = 1;
            message->getAttributes()->getInt("on", on);
            autoDevice = on != 0;
            return kResultOk;
        }
        return AudioEffect::notify(message);
    }

    /// Once connected to the controller, tell it which engine to read the panel's live state from.
    tresult PLUGIN_API connect(IConnectionPoint* other) SMTG_OVERRIDE
    {
        tresult r = AudioEffect::connect(other);
        if (IMessage* msg = allocateMessage())
        {
            msg->setMessageID("olfh.engine");
            msg->getAttributes()->setInt("id", engineId);
            sendMessage(msg);
            msg->release();
        }
        return r;
    }

    tresult PLUGIN_API initialize(FUnknown* context) SMTG_OVERRIDE
    {
        tresult r = AudioEffect::initialize(context);
        if (r != kResultOk) return r;
        addAudioOutput(STR16("Stereo Out"), SpeakerArr::kStereo);
        addEventInput(STR16("MIDI In"), 1);   // notes pass through to the device; Live also requires an event input
        return kResultOk;
    }

    tresult PLUGIN_API setupProcessing(ProcessSetup& setup) SMTG_OVERRIDE
    {
        sampleRate = setup.sampleRate;
        return AudioEffect::setupProcessing(setup);
    }

    tresult PLUGIN_API setActive(TBool state) SMTG_OVERRIDE
    {
        if (state && !router)
            router = std::make_unique<PortRouter>(&shared->portMask, getPortChoice());
        else if (!state)
            router.reset();
        return AudioEffect::setActive(state);
    }

    tresult PLUGIN_API setState(IBStream* stream) SMTG_OVERRIDE
    {
        auto bytes = readAll(stream);
        std::vector<double> pairs(2 * 512);
        const int n = olfh_state_values(bytes.data(), (int32_t) bytes.size(), pairs.data(), (int32_t) pairs.size());
        if (n < 0) return kResultFalse;
        for (int i = 0; i < n; ++i) olfh_set(engine, (uint64_t) pairs[i * 2], (float) pairs[i * 2 + 1]);
        for (int i = 0; i < n; ++i)
            if ((uint64_t) pairs[i * 2] == 0) manualDevice = (int) std::lround(pairs[i * 2 + 1]);
        const int savedAuto = olfh_state_auto(bytes.data(), (int32_t) bytes.size());
        autoDevice = savedAuto > 0;   // a state with none predates the setting: it keeps its device
        char port[512] = {0};
        olfh_state_port(bytes.data(), (int32_t) bytes.size(), port, sizeof(port));
        setPortChoice(port);
        return kResultOk;
    }

    tresult PLUGIN_API getState(IBStream* stream) SMTG_OVERRIDE
    {
        if (stream == nullptr) return kResultFalse;
        const std::string port = getPortChoice();
        std::vector<uint8_t> bytes((size_t) olfh_state_save(engine, port.c_str(), autoDevice ? 1 : 0, manualDevice.load(), nullptr, 0));
        if (olfh_state_save(engine, port.c_str(), autoDevice ? 1 : 0, manualDevice.load(), bytes.data(), (int32_t) bytes.size()) != (int32_t) bytes.size()) return kResultFalse;
        int32 wrote = 0;
        return stream->write(bytes.data(), (int32) bytes.size(), &wrote) == kResultOk && wrote == (int32) bytes.size() ? kResultOk : kResultFalse;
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
        if (!router || data.numSamples <= 0) return kResultOk;

        const int32_t capacity = olfh_event_capacity();
        int32_t count = 0;

        // Parameter changes, as engine parameter events (applied at the start of the buffer, which
        // is how the engine treats them: a parameter is a setting, not audio).
        if (data.inputParameterChanges != nullptr)
        {
            for (int32 i = 0, n = data.inputParameterChanges->getParameterCount(); i < n; ++i)
            {
                IParamValueQueue* q = data.inputParameterChanges->getParameterData(i);
                if (q == nullptr || q->getPointCount() == 0) continue;
                int32 offset = 0;
                ParamValue v = 0;
                q->getPoint(q->getPointCount() - 1, offset, v);
                const ParamID id = q->getParameterId();
                if (id == kPresetListId)
                {
                    const int presets = olfh_preset_count();
                    const int index = presets > 0 ? (int) std::floor(v * (presets - 1) + 0.5) : 0;
                    double pairs[2 * 512];
                    const int n2 = olfh_preset_values(index, pairs, 2 * 512);
                    for (int k = 0; k < n2 && count < capacity; ++k)
                    {
                        olfh_pack_param(&packed[(size_t) count++ * 4], (uint64_t) pairs[k * 2], (float) pairs[k * 2 + 1]);
                        if ((uint64_t) pairs[k * 2] == 0) manualDevice = (int) std::lround(pairs[k * 2 + 1]);
                    }
                    autoDevice = false;   // the factory presets are the OP-1's: they pick the OP-1
                }
                else if (const Desc* d = find(id))
                {
                    if (d->address == 0) manualDevice = (int) std::lround(toPlain(*d, v));
                    if (count < capacity)
                        olfh_pack_param(&packed[(size_t) count++ * 4], d->address, (float) toPlain(*d, v));
                }
            }
        }

        // Notes pass through to the device, merged with the LFO's messages in time order.
        if (data.inputEvents != nullptr)
        {
            Event e;
            for (int32 i = 0, n = data.inputEvents->getEventCount(); i < n && count < capacity; ++i)
            {
                if (data.inputEvents->getEvent(i, e) != kResultOk) continue;
                if (e.type == Event::kNoteOnEvent)
                {
                    const int vel = (int) std::lround(e.noteOn.velocity * 127.0);
                    olfh_pack_midi(&packed[(size_t) count++ * 4], sampleCounter + e.sampleOffset, 3,
                                   (uint8_t) (0x90 | (e.noteOn.channel & 0x0F)), (uint8_t) (e.noteOn.pitch & 0x7F),
                                   (uint8_t) (vel < 1 ? 1 : (vel > 127 ? 127 : vel)));
                }
                else if (e.type == Event::kNoteOffEvent)
                {
                    const int vel = (int) std::lround(e.noteOff.velocity * 127.0);
                    olfh_pack_midi(&packed[(size_t) count++ * 4], sampleCounter + e.sampleOffset, 3,
                                   (uint8_t) (0x80 | (e.noteOff.channel & 0x0F)), (uint8_t) (e.noteOff.pitch & 0x7F),
                                   (uint8_t) (vel < 0 ? 0 : (vel > 127 ? 127 : vel)));
                }
            }
        }

        // The device the engine drives: the chosen one, or in "auto" the one whose port is found. Only a change is sent
        // (a device change rebuilds every slot).
        {
            const int wanted = resolveDevice(autoDevice, shared->portMask.load(), manualDevice.load());
            if ((int) std::lround(olfh_get(engine, 0)) != wanted && count < capacity)
                olfh_pack_param(&packed[(size_t) count++ * 4], 0, (float) wanted);
        }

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
                    beatsPerBar, meterBeat, barStart, packed.data(), count);

        // To the current device's port, each message at its own moment.
        const int device = (int) std::lround(olfh_get(engine, 0));
        router->noteBlock(device, playing);
        const uint64_t now = mach_absolute_time();
        for (int32_t i = 0, n = olfh_out_count(engine); i < n; ++i)
        {
            int64_t e[5];
            olfh_out_get(engine, i, e);
            int64_t offset = e[0] - sampleCounter;
            if (offset < 0) offset = 0;
            const double ns = 1.0e9 * (double) offset / sampleRate;
            router->send(device, e, now + (uint64_t) (ns * router->ticksPerNs()));
        }
        sampleCounter += data.numSamples;
        return kResultOk;
    }

    static FUnknown* createInstance(void*) { return (IAudioProcessor*) new OlfhProcessor(); }

private:
    std::string getPortChoice()
    {
        std::lock_guard<std::mutex> lock(portMutex);
        return portChoice;
    }
    void setPortChoice(const std::string& name)
    {
        { std::lock_guard<std::mutex> lock(portMutex); portChoice = name; }
        if (router) router->setChoice(name);
    }
    std::mutex portMutex;
    std::string portChoice;                // "" = by the device's name
    std::atomic<bool> autoDevice{true};    // the device follows whichever is connected (a state from before this setting: off)
    std::atomic<int> manualDevice{0};      // the device chosen by hand: what "auto" falls back to, and what is saved
    std::shared_ptr<Engine> shared;        // made with the processor, shared with the controller
    OlfhHandle engine = nullptr;           // shared->h
    int64_t engineId = 0;
    std::unique_ptr<PortRouter> router;    // the MIDI port, kept up to date off the render thread (while active)
    std::vector<int64_t> packed;           // the host's events for one block, preallocated
    double sampleRate = 44100.0;
    int64_t sampleCounter = 0;
};

// MARK: - Panel view

class OlfhController;

/// The window: the shipping SwiftUI panel in an NSView inside the host's. See OlfhPanel.swift.
class OlfhView : public CPluginView
{
public:
    explicit OlfhView(OlfhController* owner);
    ~OlfhView() override { destroyPanel(); }

    tresult PLUGIN_API isPlatformTypeSupported(FIDString type) SMTG_OVERRIDE
    {
        return std::strcmp(type, kPlatformTypeNSView) == 0 ? kResultTrue : kResultFalse;
    }
    tresult PLUGIN_API attached(void* parent, FIDString type) SMTG_OVERRIDE;
    tresult PLUGIN_API removed() SMTG_OVERRIDE
    {
        destroyPanel();
        return CPluginView::removed();
    }

private:
    void destroyPanel()
    {
        if (panel == nullptr) return;
        olfh_panel_detach(panel);
        olfh_panel_destroy(panel);
        panel = nullptr;
    }

    OlfhController* controller;
    void* panel = nullptr;
};

// MARK: - Controller

class OlfhController : public EditControllerEx1
{
public:
    tresult PLUGIN_API initialize(FUnknown* context) SMTG_OVERRIDE
    {
        tresult r = EditControllerEx1::initialize(context);
        if (r != kResultOk) return r;

        // Units: the root (which owns the factory presets), and one per lfo plus "stop".
        addUnit(new Unit(STR16("Root"), kRootUnitId, kNoParentUnitId, kPresetListId));
        std::unordered_map<std::string, UnitID> units;
        UnitID nextUnit = 1;
        for (const auto& d : descriptors())
        {
            if (d.groupId.empty() || units.count(d.groupId)) continue;
            String128 title;
            toTChar(d.groupName, title);
            units[d.groupId] = nextUnit;
            addUnit(new Unit(title, nextUnit++, kRootUnitId));
        }

        // The factory presets: a program list whose parameter is the program change.
        auto* presets = new ProgramList(STR16("Factory"), kPresetListId, kRootUnitId);
        for (int32_t i = 0, n = olfh_preset_count(); i < n; ++i)
        {
            char buf[128];
            olfh_preset_name(i, buf, sizeof(buf));
            String128 name;
            toTChar(buf, name);
            presets->addProgram(name);
        }
        addProgramList(presets);
        parameters.addParameter(presets->getParameter());

        // Every published parameter, under its address.
        for (const auto& d : descriptors())
        {
            String128 title;
            toTChar(d.name, title);
            const UnitID unit = d.groupId.empty() ? kRootUnitId : units[d.groupId];
            if (d.isMenu())
            {
                auto* p = new StringListParameter(title, (ParamID) d.address, nullptr,
                                                  ParameterInfo::kCanAutomate | ParameterInfo::kIsList, unit);
                for (const auto& s : d.strings)
                {
                    String128 str;
                    toTChar(s, str);
                    p->appendString(str);
                }
                p->setNormalized(toNormalized(d, d.def));
                parameters.addParameter(p);
            }
            else
            {
                String128 unitName;
                toTChar(d.unit == 1 ? "bpm" : "", unitName);
                // The steps hosts snap a drag to: whole beats, whole display values 0-99.
                const int steps = d.id == "fixedBeats" ? 15 : (d.unit == 2 ? 99 : 0);
                auto* p = new RangeParameter(title, (ParamID) d.address, unitName, d.min, d.max, d.def, steps,
                                             ParameterInfo::kCanAutomate, unit);
                parameters.addParameter(p);
            }
        }
        return kResultOk;
    }

    /// The processor says which engine it runs, so the panel can draw its live state.
    tresult PLUGIN_API notify(IMessage* message) SMTG_OVERRIDE
    {
        if (message != nullptr && std::strcmp(message->getMessageID(), "olfh.engine") == 0)
        {
            int64 id = 0;
            if (message->getAttributes()->getInt("id", id) == kResultOk)
            {
                std::lock_guard<std::mutex> lock(gRegistryMutex);
                auto it = gRegistry.find(id);
                engine = it == gRegistry.end() ? nullptr : it->second.lock();
            }
            return kResultOk;
        }
        return EditControllerEx1::notify(message);
    }

    IPlugView* PLUGIN_API createView(FIDString name) SMTG_OVERRIDE
    {
        return std::strcmp(name, ViewType::kEditor) == 0 ? new OlfhView(this) : nullptr;
    }

    /// What the panel asks for, and what it does (all on the main thread). An edit goes to the host as
    /// begin / perform / end edit, so Live can configure the parameter, record it and automate it; the
    /// host passes it on to the processor.
    float panelValue(uint64_t address)
    {
        const Desc* d = find((ParamID) address);
        if (d == nullptr) return 0.f;
        if (address == 0) return (float) effectiveDevice();   // under "auto", the device really being driven
        return (float) toPlain(*d, getParamNormalized((ParamID) address));
    }

    /// The device menu's choice by hand (the controller's own parameter), and the device in use.
    int manualDevice()
    {
        const Desc* d = find(0);
        return d == nullptr ? 0 : (int) std::lround(toPlain(*d, getParamNormalized(0)));
    }
    int effectiveDevice() { return resolveDevice(autoDevice, engine ? engine->portMask.load() : 0u, manualDevice()); }

    /// Bit 0: auto is on. The rest: 0 if no device is seen, else 1 + the device seen (so the menu can read
    /// "auto (tp7)" whether or not auto is the choice).
    int32_t panelAutoState()
    {
        const uint32_t mask = engine ? engine->portMask.load() : 0u;
        const int seen = mask == 0 ? 0 : 1 + resolveDevice(true, mask, manualDevice());
        return (int32_t) ((seen << 1) | (autoDevice ? 1 : 0));
    }

    /// The port menu's "auto": whether the device in use has a port, and which device.
    int32_t panelPortAuto()
    {
        const int d = effectiveDevice();
        const uint32_t mask = engine ? engine->portMask.load() : 0u;
        return (mask & (1u << d)) != 0 ? 1 + d : 0;
    }

    void setAutoDevice(bool on)
    {
        autoDevice = on;
        if (IMessage* msg = allocateMessage())
        {
            msg->setMessageID("olfh.auto");
            msg->getAttributes()->setInt("on", on ? 1 : 0);
            sendMessage(msg);
            msg->release();
        }
    }

    void panelSet(uint64_t address, float plain, int32_t event)
    {
        const Desc* d = find((ParamID) address);
        if (d == nullptr) return;
        const ParamID id = (ParamID) address;
        const ParamValue norm = toNormalized(*d, plain);
        EditControllerEx1::setParamNormalized(id, norm);
        const bool open = editing.count(id) != 0;
        switch (event)
        {
            case 1:   // a gesture begins
                if (!open) { beginEdit(id); editing.insert(id); }
                performEdit(id, norm);
                break;
            case 2:   // it ends
                performEdit(id, norm);
                if (open) { endEdit(id); editing.erase(id); }
                break;
            default:  // a single change, or a step inside a gesture
                if (open) performEdit(id, norm);
                else { beginEdit(id); performEdit(id, norm); endEdit(id); }
        }
    }

    /// The footer's detail line: where the MIDI goes.
    std::string panelDetail()
    {
        const int device = effectiveDevice();
        char token[64] = "device";
        olfh_device_token(device, 0, token, sizeof(token));
        const bool found = engine != nullptr && (engine->portMask.load() & (1u << device)) != 0;
        // "auto" with nothing connected: say so, not which device it fell back to.
        if (!found && autoDevice && portChoice.empty()) return "no device found";
        // Only a problem is said here: when the port is found, the panel's port menu shows which one.
        const std::string name = portChoice.empty() ? std::string(token) : portChoice;
        return found ? std::string() : std::string("no ") + name + " port found";
    }

    /// The panel's port picker: the choice is kept here and told to the processor, which saves it.
    const std::string& chosenPort() const { return portChoice; }
    void choosePort(const char* name)
    {
        portChoice = name != nullptr ? name : "";
        if (IMessage* msg = allocateMessage())
        {
            TChar tname[256];
            toTChar(portChoice, tname, 256);
            msg->setMessageID("olfh.port");
            msg->getAttributes()->setString("name", tname);
            sendMessage(msg);
            msg->release();
        }
    }

    OlfhHandle engineHandle() const { return engine ? engine->h : nullptr; }

    /// The host restores the controller from the processor's saved state.
    tresult PLUGIN_API setComponentState(IBStream* state) SMTG_OVERRIDE
    {
        auto bytes = readAll(state);
        std::vector<double> pairs(2 * 512);
        const int n = olfh_state_values(bytes.data(), (int32_t) bytes.size(), pairs.data(), (int32_t) pairs.size());
        if (n < 0) return kResultFalse;
        for (int i = 0; i < n; ++i) applyPlain((uint64_t) pairs[i * 2], pairs[i * 2 + 1]);
        char port[512] = {0};
        olfh_state_port(bytes.data(), (int32_t) bytes.size(), port, sizeof(port));
        portChoice = port;
        autoDevice = olfh_state_auto(bytes.data(), (int32_t) bytes.size()) > 0;
        return kResultOk;
    }

    /// Live maps a program-change parameter to a MIDI channel through this; the factory presets
    /// belong to the root unit, on the instrument's one event input.
    tresult PLUGIN_API getUnitByBus(MediaType type, BusDirection dir, int32 busIndex, int32 /*channel*/, UnitID& unitId) SMTG_OVERRIDE
    {
        if (type == kEvent && dir == kInput && busIndex == 0) { unitId = kRootUnitId; return kResultTrue; }
        return kResultFalse;
    }

    /// Picking a factory preset moves every parameter, as the processor does for itself.
    tresult PLUGIN_API setParamNormalized(ParamID tag, ParamValue value) SMTG_OVERRIDE
    {
        tresult r = EditControllerEx1::setParamNormalized(tag, value);
        if (tag == kPresetListId)
        {
            const int presets = olfh_preset_count();
            const int index = presets > 0 ? (int) std::floor(value * (presets - 1) + 0.5) : 0;
            double pairs[2 * 512];
            const int n = olfh_preset_values(index, pairs, 2 * 512);
            for (int i = 0; i < n; ++i) applyPlain((uint64_t) pairs[i * 2], pairs[i * 2 + 1]);
            autoDevice = false;   // the factory presets are the OP-1's, as the processor sees it too
        }
        return r;
    }

    static FUnknown* createInstance(void*) { return (IEditController*) new OlfhController(); }

private:
    std::shared_ptr<Engine> engine;   // set by the processor's message
    std::string portChoice;           // "" = by the device's name; saved in the processor's state
    bool autoDevice = true;           // the device follows whichever is connected (told to the processor, which saves it)
    std::unordered_set<ParamID> editing;

    void applyPlain(uint64_t address, double plain)
    {
        if (const Desc* d = find((ParamID) address))
            EditControllerEx1::setParamNormalized((ParamID) address, toNormalized(*d, plain));
    }
};

// The panel's callbacks into the controller.
static float panelGet(void* ctx, uint64_t address) { return static_cast<OlfhController*>(ctx)->panelValue(address); }
static void panelSet(void* ctx, uint64_t address, float value, int32_t event) { static_cast<OlfhController*>(ctx)->panelSet(address, value, event); }
static int32_t panelDetail(void* ctx, char* buf, int32_t cap)
{
    const std::string text = static_cast<OlfhController*>(ctx)->panelDetail();
    const int32_t n = (int32_t) std::min<size_t>(text.size(), (size_t) cap - 1);
    std::memcpy(buf, text.data(), (size_t) n);
    buf[n] = 0;
    return n;
}

static int32_t copyOut(const std::string& text, char* buf, int32_t cap)
{
    const int32_t n = (int32_t) std::min<size_t>(text.size(), (size_t) cap - 1);
    std::memcpy(buf, text.data(), (size_t) n);
    buf[n] = 0;
    return n;
}
static int32_t portList(void*, char* buf, int32_t cap)
{
    std::string joined;
    for (const auto& name : destinationNames()) joined += (joined.empty() ? "" : "\n") + name;
    return copyOut(joined, buf, cap);
}
static int32_t portGet(void* ctx, char* buf, int32_t cap) { return copyOut(static_cast<OlfhController*>(ctx)->chosenPort(), buf, cap); }
static void portSet(void* ctx, const char* name) { static_cast<OlfhController*>(ctx)->choosePort(name); }
static int32_t autoState(void* ctx) { return static_cast<OlfhController*>(ctx)->panelAutoState(); }
static void autoSet(void* ctx, int32_t on) { static_cast<OlfhController*>(ctx)->setAutoDevice(on != 0); }
static int32_t portAuto(void* ctx) { return static_cast<OlfhController*>(ctx)->panelPortAuto(); }

static ViewRect panelRect() { return ViewRect(0, 0, olfh_panel_width(), olfh_panel_height()); }

OlfhView::OlfhView(OlfhController* owner) : CPluginView(nullptr), controller(owner)
{
    const ViewRect r = panelRect();
    setRect(r);
}

tresult PLUGIN_API OlfhView::attached(void* parent, FIDString type)
{
    destroyPanel();
    panel = olfh_panel_create(controller->engineHandle(), controller, panelGet, panelSet, panelDetail, portList, portGet, portSet, autoState, autoSet, portAuto);
    olfh_panel_attach(panel, parent);
    return CPluginView::attached(parent, type);
}

// Called by the SDK's module entry points when the host loads and unloads the bundle.
bool InitModule() { return true; }
bool DeinitModule() { return true; }

BEGIN_FACTORY_DEF("andrew ralon", "", "")
    DEF_CLASS2(INLINE_UID_FROM_FUID(kProcessorUID), PClassInfo::kManyInstances, kVstAudioEffectClass,
               "op1 lfo hero", Vst::kDistributable, Vst::PlugType::kInstrumentSynth, "1.2.0",
               kVstVersionString, OlfhProcessor::createInstance)
    DEF_CLASS2(INLINE_UID_FROM_FUID(kControllerUID), PClassInfo::kManyInstances, kVstComponentControllerClass,
               "op1 lfo hero controller", 0, "", "1.2.0", kVstVersionString,
               OlfhController::createInstance)
END_FACTORY
