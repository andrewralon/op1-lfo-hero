// op1 lfo hero as a VST3 instrument, for Ableton Live (notes/PLANS.md, "The real plug-in: scope and plan").
//
// A thin shell around the Audio Unit's own parts, so the two plug-ins cannot drift apart:
// - the engine: `LfoRenderCore`, through olfh.h (OlfhCAPI.swift), which also resolves the device ("auto");
// - the parameters: its published list (`LfoParamDescriptors`), under their frozen addresses as parameter ids;
// - the state: its JSON state, the same content as the Audio Unit's `fullState` (`LfoStateMigration`);
// - the MIDI out: `LfoMidiOut`, which finds each device's port, sends to it with every message timestamped
//   to its own moment (measured in notes/PLANS.md, E6-E9) and says "a plug-in is sending" to the app;
// - the panel: the Audio Unit's SwiftUI panel (`LfoPanelView`, through OlfhPanel.swift).
// The host's transport and tempo drive the LFOs.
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
#include <mach/mach_time.h>
#include <atomic>
#include <cmath>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

extern "C" {
#include "olfh.h"
}

#ifndef OLFH_VERSION
#error "OLFH_VERSION comes from CMakeLists.txt (the apps' MARKETING_VERSION)"
#endif

using namespace Steinberg;
using namespace Steinberg::Vst;

static const FUID kProcessorUID(0x7A3C1E55, 0x4B2D4F10, 0x9D6A0C21, 0x5E8B1F01);
static const FUID kControllerUID(0x7A3C1E55, 0x4B2D4F10, 0x9D6A0C21, 0x5E8B1F02);

namespace {

/// The factory presets are one program list; its parameter's id is the list's id. Parameter ids are
/// the engine's own addresses (0-659, `LfoParamAddress.count`), so this is clear of them.
constexpr ProgramListID kPresetListId = 1000;

/// The engine, shared between the processor and the controller. The panel draws its live state (the LFO clock,
/// each slot's last value, the device in use) and sets its MIDI port, as the Audio Unit's panel does. The
/// processor makes it and tells the controller which one by id in a message; each side holds a reference, so it
/// lives as long as either needs it. Sharing it is why the plug-in is not `kDistributable`: the processor and the
/// controller must run in one process.
struct Engine
{
    OlfhHandle h;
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


/// The factory presets as (address, value) lists, read once, off the audio thread: picking a preset in the host
/// arrives in `process`, where nothing may allocate (the engine's own preset table is a Swift dictionary).
using Preset = std::vector<std::pair<uint64_t, float>>;

const std::vector<Preset>& presetTable()
{
    static const std::vector<Preset> all = [] {
        std::vector<Preset> v;
        std::vector<double> pairs(2 * 1024);
        for (int32_t i = 0, n = olfh_preset_count(); i < n; ++i)
        {
            Preset p;
            const int k = olfh_preset_values(i, pairs.data(), (int32_t) pairs.size());
            for (int j = 0; j < k; ++j) p.emplace_back((uint64_t) pairs[j * 2], (float) pairs[j * 2 + 1]);
            v.push_back(std::move(p));
        }
        return v;
    }();
    return all;
}

/// The program parameter's normalized value → a preset index.
int presetIndex(ParamValue v)
{
    const int n = (int) presetTable().size();
    if (n <= 1) return 0;
    const int i = (int) std::floor(v * (n - 1) + 0.5);
    return i < 0 ? 0 : (i >= n ? n - 1 : i);
}

ParamValue presetNormalized(int index)
{
    const int n = (int) presetTable().size();
    return n > 1 ? (ParamValue) index / (n - 1) : 0;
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
        capacity = olfh_event_capacity();
        packed.assign((size_t) capacity * 4, 0);   // the host's events for one block, allocated here, never on the audio thread
        find(0);                                  // the lookup tables `process` reads, built here too
        presetTable();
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
        olfh_midi_start(engine);              // finds the devices' ports now, then once a second
        return kResultOk;
    }

    tresult PLUGIN_API terminate() SMTG_OVERRIDE
    {
        olfh_midi_stop(engine);
        return AudioEffect::terminate();
    }

    tresult PLUGIN_API setupProcessing(ProcessSetup& setup) SMTG_OVERRIDE
    {
        sampleRate = setup.sampleRate;
        return AudioEffect::setupProcessing(setup);
    }

    tresult PLUGIN_API setState(IBStream* stream) SMTG_OVERRIDE
    {
        auto bytes = readAll(stream);
        std::vector<double> pairs(2 * 1024);
        const int n = olfh_state_values(bytes.data(), (int32_t) bytes.size(), pairs.data(), (int32_t) pairs.size());
        if (n < 0) return kResultFalse;
        for (int i = 0; i < n; ++i) olfh_set(engine, (uint64_t) pairs[i * 2], (float) pairs[i * 2 + 1]);
        char port[512] = {0};
        olfh_state_port(bytes.data(), (int32_t) bytes.size(), port, sizeof(port));
        olfh_midi_port_set(engine, port);
        return kResultOk;
    }

    tresult PLUGIN_API getState(IBStream* stream) SMTG_OVERRIDE
    {
        if (stream == nullptr) return kResultFalse;
        std::vector<uint8_t> bytes((size_t) olfh_state_save(engine, nullptr, 0));
        if (olfh_state_save(engine, bytes.data(), (int32_t) bytes.size()) != (int32_t) bytes.size()) return kResultFalse;
        int32 wrote = 0;
        return stream->write(bytes.data(), (int32) bytes.size(), &wrote) == kResultOk && wrote == (int32) bytes.size() ? kResultOk : kResultFalse;
    }

    tresult PLUGIN_API process(ProcessData& data) SMTG_OVERRIDE
    {
        // A host may call with no samples just to pass on parameter changes (VST3 hosts flush them that way): they
        // are applied all the same, or an edit made while nothing renders would be lost.
        const int32 frames = data.numSamples > 0 ? data.numSamples : 0;
        for (int32 b = 0; b < data.numOutputs && frames > 0; ++b)
        {
            for (int32 c = 0; c < data.outputs[b].numChannels; ++c)
                if (data.outputs[b].channelBuffers32 != nullptr && data.outputs[b].channelBuffers32[c] != nullptr)
                    std::memset(data.outputs[b].channelBuffers32[c], 0, sizeof(float) * (size_t) frames);
            data.outputs[b].silenceFlags = ~(uint64) 0;
        }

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
                    for (const auto& [address, value] : presetTable()[(size_t) presetIndex(v)])
                        if (count < capacity) olfh_pack_param(&packed[(size_t) count++ * 4], address, value);
                }
                else if (const Desc* d = find(id))
                {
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

        olfh_render(engine, sampleCounter, playing, beat, tempo, sampleRate, frames,
                    beatsPerBar, meterBeat, barStart, packed.data(), count);
        if (frames == 0) return kResultOk;

        // To the port of the device in use (the engine resolves "auto"), each message at its own moment.
        olfh_midi_send(engine, sampleCounter, sampleRate, mach_absolute_time(), playing);
        sampleCounter += frames;
        return kResultOk;
    }

    static FUnknown* createInstance(void*) { return (IAudioProcessor*) new OlfhProcessor(); }

private:
    std::shared_ptr<Engine> shared;        // made with the processor, shared with the controller
    OlfhHandle engine = nullptr;           // shared->h
    int64_t engineId = 0;
    int32_t capacity = 0;                  // olfh_event_capacity()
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

    // What the panel asks for, and what it does (all on the main thread). An edit goes to the host as
    // begin / perform / end edit, so Live can configure the parameter, record it and automate it; the
    // host passes it on to the processor.

    /// Asked for on every use: the processor's message can arrive after the panel opens.
    OlfhHandle engineHandle() const { return engine ? engine->h : nullptr; }

    /// A published parameter: this controller's own value (what the host sees). The engine-only ones (the device
    /// in use, the devices found): the engine's.
    float panelValue(uint64_t address)
    {
        if (const Desc* d = find((ParamID) address))
            return (float) toPlain(*d, getParamNormalized((ParamID) address));
        return engine ? olfh_get(engine->h, address) : 0.f;
    }

    void panelSet(uint64_t address, float plain, int32_t gesture)
    {
        const Desc* d = find((ParamID) address);
        if (d == nullptr) return;
        const ParamID id = (ParamID) address;
        const ParamValue norm = toNormalized(*d, plain);
        EditControllerEx1::setParamNormalized(id, norm);
        const bool open = editing.count(id) != 0;
        switch (gesture)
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

    /// Something saved that is not a parameter changed (the MIDI port, set on the engine by the panel): the host
    /// counts the project as edited, so closing it asks to save.
    void panelChanged()
    {
        if (componentHandler == nullptr) return;
        FUnknownPtr<IComponentHandler2> handler(componentHandler);
        if (handler) handler->setDirty(true);
    }

    /// The panel's presets menu: one program change, as the host's own program list makes, so it shows in Live
    /// and undoes in one step.
    void panelPreset(int32_t index)
    {
        if (index < 0 || index >= (int32_t) presetTable().size()) return;
        const ParamValue norm = presetNormalized(index);
        setParamNormalized(kPresetListId, norm);   // this controller's own parameters follow (below)
        beginEdit(kPresetListId);
        performEdit(kPresetListId, norm);
        endEdit(kPresetListId);
        // Picking the preset already chosen is an unchanged value, which a host need not pass on: set the
        // engine too (the same values, so the processor's copy of the change cannot disagree).
        if (engine)
            for (const auto& [address, value] : presetTable()[(size_t) index]) olfh_set(engine->h, address, value);
        if (componentHandler) componentHandler->restartComponent(kParamValuesChanged);
    }

    /// The host restores the controller from the processor's saved state (the port is the processor's: it sets it
    /// on the engine).
    tresult PLUGIN_API setComponentState(IBStream* state) SMTG_OVERRIDE
    {
        auto bytes = readAll(state);
        std::vector<double> pairs(2 * 1024);
        const int n = olfh_state_values(bytes.data(), (int32_t) bytes.size(), pairs.data(), (int32_t) pairs.size());
        if (n < 0) return kResultFalse;
        for (int i = 0; i < n; ++i) applyPlain((uint64_t) pairs[i * 2], pairs[i * 2 + 1]);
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
            for (const auto& [address, plain] : presetTable()[(size_t) presetIndex(value)]) applyPlain(address, plain);
        return r;
    }

    static FUnknown* createInstance(void*) { return (IEditController*) new OlfhController(); }

private:
    std::shared_ptr<Engine> engine;   // set by the processor's message
    std::unordered_set<ParamID> editing;

    void applyPlain(uint64_t address, double plain)
    {
        if (const Desc* d = find((ParamID) address))
            EditControllerEx1::setParamNormalized((ParamID) address, toNormalized(*d, plain));
    }
};

// The panel's callbacks into the controller.
static OlfhHandle panelEngine(void* ctx) { return static_cast<OlfhController*>(ctx)->engineHandle(); }
static float panelGet(void* ctx, uint64_t address) { return static_cast<OlfhController*>(ctx)->panelValue(address); }
static void panelSet(void* ctx, uint64_t address, float value, int32_t gesture) { static_cast<OlfhController*>(ctx)->panelSet(address, value, gesture); }
static void panelChanged(void* ctx) { static_cast<OlfhController*>(ctx)->panelChanged(); }
static void panelPreset(void* ctx, int32_t index) { static_cast<OlfhController*>(ctx)->panelPreset(index); }

OlfhView::OlfhView(OlfhController* owner) : CPluginView(nullptr), controller(owner)
{
    setRect(ViewRect(0, 0, olfh_panel_width(), olfh_panel_height()));
}

tresult PLUGIN_API OlfhView::attached(void* parent, FIDString type)
{
    destroyPanel();
    panel = olfh_panel_create(controller, panelEngine, panelGet, panelSet, panelChanged, panelPreset);
    olfh_panel_attach(panel, parent);
    return CPluginView::attached(parent, type);
}

// Called by the SDK's module entry points when the host loads and unloads the bundle.
bool InitModule() { return true; }
bool DeinitModule() { return true; }

// Not `kDistributable`: the processor and the controller share the engine, so they must run in one process.
BEGIN_FACTORY_DEF("andrew ralon", "", "")
    DEF_CLASS2(INLINE_UID_FROM_FUID(kProcessorUID), PClassInfo::kManyInstances, kVstAudioEffectClass,
               "op1 lfo hero", 0, Vst::PlugType::kInstrumentSynth, OLFH_VERSION,
               kVstVersionString, OlfhProcessor::createInstance)
    DEF_CLASS2(INLINE_UID_FROM_FUID(kControllerUID), PClassInfo::kManyInstances, kVstComponentControllerClass,
               "op1 lfo hero controller", 0, "", OLFH_VERSION, kVstVersionString,
               OlfhController::createInstance)
END_FACTORY
