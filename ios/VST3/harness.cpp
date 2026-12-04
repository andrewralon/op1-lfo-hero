// Host-less checks of the C interface (olfh.h): parameters, events, notes, presets, state, the device rule.
// clang++ -std=c++17 harness.cpp build/libolfh.a -L/usr/lib/swift -Wl,-rpath,/usr/lib/swift -o build/harness
#include "olfh.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

static int failures = 0;
#define CHECK(cond, ...) do { if (!(cond)) { ++failures; std::printf("FAIL %s:%d  ", __FILE__, __LINE__); std::printf(__VA_ARGS__); std::printf("\n"); } } while (0)

static const double SR = 48000, TEMPO = 120;
static const int FRAMES = 512;
static double beatAt(long long sample) { return sample / SR * TEMPO / 60.0; }

int main() {
    // The published parameters.
    CHECK(olfh_desc_count() == 224, "descriptor count %d", olfh_desc_count());
    char buf[256];
    olfh_desc_text(0, 0, 0, buf, sizeof buf);  CHECK(!std::strcmp(buf, "device"), "first id %s", buf);
    olfh_desc_text(0, 4, 2, buf, sizeof buf);  CHECK(!std::strcmp(buf, "tp7"), "device string 2 = %s", buf);
    olfh_desc_text(0, 4, 3, buf, sizeof buf);  CHECK(!std::strcmp(buf, "auto"), "device string 3 = %s (new options go at the end)", buf);
    olfh_desc_text(5, 4, 0, buf, sizeof buf);  CHECK(!std::strncmp(buf, "\xC3\x97", 2), "ratio label starts with a multiplication sign: %s", buf);
    CHECK(olfh_desc_address(0) == 0 && olfh_desc_string_count(0) == 4 && olfh_desc_default(0) == 3, "device descriptor: 4 choices, auto by default");
    for (int i = 0; i < olfh_desc_count(); ++i)
        CHECK(olfh_desc_address(i) != 8 && olfh_desc_address(i) != 9, "the engine-only addresses (device in use, devices found) are not published");
    CHECK(olfh_desc_unit(2) == 1 && olfh_desc_string_count(2) == 0, "fixed bpm is a bpm number");
    olfh_desc_text(223, 0, 0, buf, sizeof buf); CHECK(!std::strcmp(buf, "onStop"), "last id %s", buf);

    // An LFO configured entirely through parameter events, then notes merged in time order.
    OlfhHandle h = olfh_create();
    std::vector<int64_t> ev(4 * olfh_event_capacity());
    int n = 0;
    auto param = [&](uint64_t a, float v) { olfh_pack_param(&ev[4 * n++], a, v); };
    const uint64_t s0 = 100;
    for (uint64_t s = 1; s < 8; ++s) param(100 + 20 * s + 0, 0);   // other slots off
    param(s0 + 0, 1); param(s0 + 1, 1); param(s0 + 2, 1);          // on, track 1, OP-1 param 1 (pan)
    param(s0 + 3, 0); param(s0 + 4, 3); param(s0 + 5, 50); param(s0 + 6, 40);
    olfh_pack_midi(&ev[4 * n++], 10, 3, 0x90, 60, 100);
    olfh_pack_midi(&ev[4 * n++], 300, 3, 0x80, 60, 0);
    int pan = 0, notes = 0; long long last = -1; bool ordered = true;
    long long t = 0;
    for (int b = 0; b < 400; ++b, t += FRAMES) {
        olfh_render(h, t, true, beatAt(t), TEMPO, SR, FRAMES, 4, 1, 0, b == 0 ? ev.data() : nullptr, b == 0 ? n : 0);
        for (int i = 0, c = olfh_out_count(h); i < c; ++i) {
            int64_t e[5]; olfh_out_get(h, i, e);
            if (e[0] < last) ordered = false; last = e[0];
            if (e[1] == 0xB0 && e[2] == 10) ++pan;
            if (e[1] == 0x90 || e[1] == 0x80) { ++notes; CHECK(e[4] == 3, "note length %lld", (long long) e[4]); }
        }
    }
    CHECK(pan > 20, "pan CCs from an LFO set up by events: %d", pan);
    CHECK(notes == 2, "both notes passed through: %d", notes);
    CHECK(ordered, "output is in time order");
    CHECK(olfh_get(h, s0 + 5) == 50 && olfh_get(h, s0 + 6) == 40, "parameter events reach the stored values");

    // A parameter-only call (no frames), as VST3 hosts make to flush an edit: the change still lands.
    {
        int64_t one[4]; olfh_pack_param(one, s0 + 6, 33);
        olfh_render(h, t, false, beatAt(t), TEMPO, SR, 0, 4, 1, 0, one, 1);
        CHECK(olfh_get(h, s0 + 6) == 33, "a zero-frame render applies its parameters: %g", olfh_get(h, s0 + 6));
        CHECK(olfh_out_count(h) == 0, "and sends nothing");
        olfh_pack_param(one, s0 + 6, 40);
        olfh_render(h, t, false, beatAt(t), TEMPO, SR, 0, 4, 1, 0, one, 1);
    }

    // State: save, parse, and load into a fresh engine. The device and the port are saved as chosen.
    auto save = [](OlfhHandle e) {
        std::vector<uint8_t> out((size_t) olfh_state_save(e, nullptr, 0));
        CHECK(olfh_state_save(e, out.data(), (int32_t) out.size()) == (int32_t) out.size(), "state fits");
        return out;
    };
    auto deviceIn = [](const std::vector<uint8_t>& st) {
        std::vector<double> v(2 * 1024); int m = olfh_state_values(st.data(), (int) st.size(), v.data(), (int) v.size());
        for (int i = 0; i < m; ++i) if (v[i * 2] == 0) return v[i * 2 + 1];
        return -1.0;
    };
    char port[256];
    olfh_midi_port_get(h, port, sizeof port); CHECK(port[0] == 0, "the port starts automatic: '%s'", port);
    olfh_midi_port_set(h, "IAC Driver Bus 1");
    olfh_set(h, 0, 3);   // auto
    std::vector<uint8_t> state = save(h);
    const int need = (int) state.size();
    CHECK(need > 100, "state size %d", need);
    std::vector<double> pairs(2 * 1024);
    int np = olfh_state_values(state.data(), need, pairs.data(), (int) pairs.size());
    olfh_state_port(state.data(), need, port, sizeof port);
    CHECK(!std::strcmp(port, "IAC Driver Bus 1"), "the chosen port round-trips through the state: '%s'", port);
    CHECK(std::strstr((const char*) state.data(), "\"op1lfohero.port\"") != nullptr, "the port is saved under the Audio Unit's key");
    CHECK(std::strstr((const char*) state.data(), "\"op1lfohero.version\":6") != nullptr, "saved as version 6");
    CHECK(deviceIn(state) == 3, "the device menu's choice is saved (auto): %g", deviceIn(state));
    olfh_midi_port_set(h, "");
    std::vector<uint8_t> s2 = save(h);
    olfh_state_port(s2.data(), (int) s2.size(), port, sizeof port); CHECK(port[0] == 0, "no port saved when automatic");
    CHECK(np == 224, "state holds the 224 published parameters: %d", np);
    for (int i = 0; i < np; ++i) CHECK(pairs[i * 2] != 8 && pairs[i * 2] != 9, "no engine-only address in a state");
    OlfhHandle h2 = olfh_create();
    for (int i = 0; i < np; ++i) olfh_set(h2, (uint64_t) pairs[i * 2], (float) pairs[i * 2 + 1]);
    CHECK(olfh_get(h2, s0 + 5) == 50 && olfh_get(h2, s0 + 1) == 1, "state restores into a fresh engine");
    const uint8_t junk[] = "not a state";
    CHECK(olfh_state_values(junk, sizeof junk, pairs.data(), (int) pairs.size()) == -1, "junk is rejected");
    // A version 1 state migrates (clock mode/ratio in the old layout).
    const char* v1 = "{\"op1lfohero.version\":1,\"op1lfohero.params\":{\"1\":1,\"2\":3}}";
    np = olfh_state_values((const uint8_t*) v1, (int) std::strlen(v1), pairs.data(), (int) pairs.size());
    CHECK(np >= 2, "v1 state parses (%d)", np);

    // States saved before "auto" was a device choice (version 5 and older) kept it under a key of its own: the
    // VST3's `olfh.deviceAuto`, the Audio Unit's `op1lfohero.deviceAuto`, and the VST3's port under `olfh.port`.
    {
        struct Case { const char* json; double device; const char* port; const char* what; };
        const Case cases[] = {
            { "{\"op1lfohero.version\":5,\"olfh.deviceAuto\":true,\"olfh.port\":\"tp-7\",\"op1lfohero.params\":{\"0\":2}}", 3, "tp-7", "VST3 v5, auto on" },
            { "{\"op1lfohero.version\":5,\"olfh.deviceAuto\":false,\"op1lfohero.params\":{\"0\":2}}", 2, "", "VST3 v5, auto off" },
            { "{\"op1lfohero.version\":5,\"op1lfohero.deviceAuto\":true,\"op1lfohero.params\":{\"0\":1}}", 3, "", "Audio Unit v5, auto on" },
            { "{\"op1lfohero.version\":4,\"op1lfohero.params\":{\"0\":1}}", 1, "", "v4 (before auto): keeps its device" },
            { "{\"op1lfohero.version\":6,\"op1lfohero.params\":{\"0\":3,\"8\":2,\"9\":7}}", 3, "", "v6 with engine-only addresses: dropped" },
        };
        for (const auto& c : cases) {
            std::vector<uint8_t> b((const uint8_t*) c.json, (const uint8_t*) c.json + std::strlen(c.json));
            CHECK(deviceIn(b) == c.device, "%s: device %g", c.what, deviceIn(b));
            olfh_state_port(b.data(), (int) b.size(), port, sizeof port);
            CHECK(!std::strcmp(port, c.port), "%s: port '%s'", c.what, port);
            std::vector<double> v(2 * 1024); int m = olfh_state_values(b.data(), (int) b.size(), v.data(), (int) v.size());
            for (int i = 0; i < m; ++i) CHECK(v[i * 2] != 8 && v[i * 2] != 9, "%s: no engine-only address", c.what);
        }
    }

    // The device rule ("auto"), resolved by the engine from the devices the MIDI out found (address 9, a bit
    // mask) into the device in use (address 8), as in the Audio Unit.
    {
        OlfhHandle d = olfh_create();
        CHECK(olfh_get(d, 0) == 3, "a fresh instance is on auto: %g", olfh_get(d, 0));
        olfh_set(d, 9, 4);   CHECK(olfh_get(d, 8) == 2, "auto, the TP-7 found: TP-7 in use (%g)", olfh_get(d, 8));
        olfh_set(d, 9, 0);   CHECK(olfh_get(d, 8) == 2, "auto, the TP-7 unplugged: stays on the TP-7 (%g)", olfh_get(d, 8));
        olfh_set(d, 9, 3);   CHECK(olfh_get(d, 8) == 0, "auto, the OP-1 and TX-6 found: the first (%g)", olfh_get(d, 8));
        olfh_set(d, 9, 6);   CHECK(olfh_get(d, 8) == 1, "auto, the OP-1 gone: the TX-6 (%g)", olfh_get(d, 8));
        olfh_set(d, 0, 0);   CHECK(olfh_get(d, 8) == 0, "by hand: the choice, whatever is found (%g)", olfh_get(d, 8));
        // As the host sends it: a device change in a parameter event, during a render.
        int64_t one[4]; olfh_pack_param(one, 0, 3);
        olfh_render(d, 0, false, 0, TEMPO, SR, FRAMES, 4, 1, 0, one, 1);
        CHECK(olfh_get(d, 8) == 1, "back on auto by an event: the TX-6 found (%g)", olfh_get(d, 8));
        olfh_destroy(d);
    }

    // Presets.
    CHECK(olfh_preset_count() == 3, "preset count");
    olfh_preset_name(1, buf, sizeof buf); CHECK(!std::strcmp(buf, "tremolo, all tracks"), "preset 1 = %s", buf);
    int pv = olfh_preset_values(1, pairs.data(), (int) pairs.size());
    CHECK(pv > 50, "a preset holds the OP-1's addresses: %d", pv);

    {   // No preset reaches the TX-6's or the TP-7's LFOs (blocks at 300 and 500): presets are the OP-1's. Nor the
        // engine-only addresses. Each picks the OP-1 by hand.
        bool clean = true, device = false;
        for (int i = 0; i < pv; ++i) {
            if (pairs[i * 2] >= 300 || pairs[i * 2] == 8 || pairs[i * 2] == 9) clean = false;
            if (pairs[i * 2] == 0) device = pairs[i * 2 + 1] == 0;
        }
        CHECK(clean, "presets leave the TX-6 and TP-7 sets and the engine-only addresses alone");
        CHECK(device, "a preset picks the OP-1");
    }

    // Per-device LFOs (state version 5): each device's block is its own, saved and restored with the rest.
    {
        const uint64_t op1 = 100, tx6 = 300, tp7 = 500;   // LfoParamAddress.blockBase
        auto ccs = [&](OlfhHandle e, long long& clock, int blocks) {
            int count = 0;
            for (int b = 0; b < blocks; ++b, clock += FRAMES) {
                olfh_render(e, clock, true, beatAt(clock), TEMPO, SR, FRAMES, 4, 1, 0, nullptr, 0);
                for (int i = 0, c = olfh_out_count(e); i < c; ++i) { int64_t o[5]; olfh_out_get(e, i, o); if ((o[1] & 0xF0) == 0xB0) ++count; }
            }
            return count;
        };
        OlfhHandle d = olfh_create();
        CHECK(olfh_get(d, tx6 + 0) == 0 && olfh_get(d, tp7 + 0) == 0, "a fresh TX-6 / TP-7 set starts off");
        CHECK(olfh_get(d, tp7 + 5) == 49, "untouched TP-7 centre is 49: %g", olfh_get(d, tp7 + 5));
        long long clock = 0;
        olfh_set(d, 0, 2);
        CHECK(ccs(d, clock, 200) == 0, "on the TP-7 with its set all off, nothing is sent");

        // One TP-7 LFO, set while the OP-1 is in use: it must wait, then play once the TP-7 is selected.
        olfh_set(d, 0, 0);
        olfh_set(d, tp7 + 0, 1); olfh_set(d, tp7 + 5, 70); olfh_set(d, tp7 + 6, 10); olfh_set(d, tp7 + 4, 3);
        CHECK(olfh_get(d, op1 + 5) == 84, "the OP-1's centre is untouched by a TP-7 edit: %g", olfh_get(d, op1 + 5));
        olfh_set(d, 0, 2);
        CHECK(ccs(d, clock, 200) > 0, "the TP-7's own LFO plays on the TP-7");

        // Save, restore into a fresh engine: both sets come back.
        std::vector<uint8_t> st = save(d);
        std::vector<double> pr(2 * 1024);
        int m = olfh_state_values(st.data(), (int) st.size(), pr.data(), (int) pr.size());
        OlfhHandle r = olfh_create();
        for (int i = 0; i < m; ++i) olfh_set(r, (uint64_t) pr[i * 2], (float) pr[i * 2 + 1]);
        CHECK(olfh_get(r, tp7 + 0) == 1 && olfh_get(r, tp7 + 5) == 70, "the TP-7 set round-trips");
        CHECK(olfh_get(r, op1 + 0) == 1 && olfh_get(r, op1 + 5) == 84, "the OP-1 set round-trips");
        CHECK(olfh_get(r, tx6 + 0) == 0, "the TX-6 set round-trips (off)");
        CHECK(olfh_get(r, 0) == 2, "the device round-trips: %g", olfh_get(r, 0));
        olfh_destroy(r); olfh_destroy(d);

        // A version 4 state (one shared set, a param per device at slot offsets 10/11) gives every device that set.
        const char* v4 = "{\"op1lfohero.version\":4,\"op1lfohero.params\":{\"0\":2,"
                         "\"100\":1,\"101\":3,\"105\":40,\"106\":12,\"102\":1,\"110\":7,\"111\":2}}";
        m = olfh_state_values((const uint8_t*) v4, (int) std::strlen(v4), pr.data(), (int) pr.size());
        auto at = [&](uint64_t a) { for (int i = 0; i < m; ++i) if (pr[i * 2] == (double) a) return pr[i * 2 + 1]; return -1.0; };
        CHECK(at(tp7 + 0) == 1 && at(tp7 + 1) == 3 && at(tp7 + 5) == 40 && at(tp7 + 2) == 2, "v4: the TP-7 gets the shared set with its own param");
        CHECK(at(tx6 + 0) == 1 && at(tx6 + 2) == 7, "v4: the TX-6 gets the shared set with its own param");
        CHECK(at(op1 + 2) == 1 && at(op1 + 5) == 40, "v4: the OP-1 keeps its set");
    }

    olfh_destroy(h); olfh_destroy(h2);
    std::printf(failures ? "\n%d FAILED\n" : "\nall checks passed\n", failures);
    return failures ? 1 : 0;
}
