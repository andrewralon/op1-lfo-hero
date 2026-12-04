// Host-less checks of the C interface (olfh.h): parameters, events, notes, presets, state.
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
    olfh_desc_text(5, 4, 0, buf, sizeof buf);  CHECK(!std::strncmp(buf, "\xC3\x97", 2), "ratio label starts with a multiplication sign: %s", buf);
    CHECK(olfh_desc_address(0) == 0 && olfh_desc_string_count(0) == 3, "device descriptor");
    CHECK(olfh_desc_unit(2) == 1 && olfh_desc_string_count(2) == 0, "fixed bpm is a bpm number");
    olfh_desc_text(223, 0, 0, buf, sizeof buf); CHECK(!std::strcmp(buf, "onStop"), "last id %s", buf);
    CHECK(olfh_device_count() == 3 && olfh_device_token_count(0) >= 1, "devices");
    olfh_device_token(0, 0, buf, sizeof buf);  CHECK(!std::strcmp(buf, "op-1"), "op-1 token %s", buf);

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

    // State: save, parse, and load into a fresh engine.
    int need = olfh_state_save(h, "IAC Driver Bus 1", 1, 2, nullptr, 0);
    std::vector<uint8_t> state(need);
    CHECK(olfh_state_save(h, "IAC Driver Bus 1", 1, 2, state.data(), need) == need && need > 100, "state size %d", need);
    std::vector<double> pairs(2 * 512);
    int np = olfh_state_values(state.data(), need, pairs.data(), (int) pairs.size());
    char port[256]; olfh_state_port(state.data(), need, port, sizeof port);
    CHECK(!std::strcmp(port, "IAC Driver Bus 1"), "the chosen port round-trips through the state: '%s'", port);
    int need2 = olfh_state_save(h, "", -1, -1, nullptr, 0); std::vector<uint8_t> s2(need2); olfh_state_save(h, "", -1, -1, s2.data(), need2);
    olfh_state_port(s2.data(), need2, port, sizeof port); CHECK(port[0] == 0, "no port saved when automatic");
    CHECK(olfh_state_auto(state.data(), need) == 1, "the device-auto setting round-trips");
    CHECK(olfh_state_auto(s2.data(), need2) == -1, "a state without it reports none (a state from before the setting)");
    { std::vector<double> v2(2 * 512); int m = olfh_state_values(state.data(), need, v2.data(), (int) v2.size()); double dev = -1; for (int i = 0; i < m; ++i) if (v2[i * 2] == 0) dev = v2[i * 2 + 1]; CHECK(dev == 2, "the manual device is what is saved, not the engine's own: %g", dev); }
    CHECK(np == 224, "state holds the 224 published parameters: %d", np);
    OlfhHandle h2 = olfh_create();
    for (int i = 0; i < np; ++i) olfh_set(h2, (uint64_t) pairs[i * 2], (float) pairs[i * 2 + 1]);
    CHECK(olfh_get(h2, s0 + 5) == 50 && olfh_get(h2, s0 + 1) == 1, "state restores into a fresh engine");
    const uint8_t junk[] = "not a state";
    CHECK(olfh_state_values(junk, sizeof junk, pairs.data(), (int) pairs.size()) == -1, "junk is rejected");
    // A version 1 state migrates (clock mode/ratio in the old layout).
    const char* v1 = "{\"op1lfohero.version\":1,\"op1lfohero.params\":{\"1\":1,\"2\":3}}";
    np = olfh_state_values((const uint8_t*) v1, (int) std::strlen(v1), pairs.data(), (int) pairs.size());
    CHECK(np >= 2, "v1 state parses (%d)", np);

    // Presets.
    CHECK(olfh_preset_count() == 3, "preset count");
    olfh_preset_name(1, buf, sizeof buf); CHECK(!std::strcmp(buf, "tremolo, all tracks"), "preset 1 = %s", buf);
    int pv = olfh_preset_values(1, pairs.data(), (int) pairs.size());
    CHECK(pv > 200, "a preset holds every address: %d", pv);

    {   // No preset reaches the TX-6's or the TP-7's LFOs (blocks at 300 and 500): presets are the OP-1's.
        bool clean = true;
        for (int i = 0; i < pv; ++i) if (pairs[i * 2] >= 300) clean = false;
        CHECK(clean, "presets leave the TX-6 and TP-7 sets alone");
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
        int sz = olfh_state_save(d, "", 0, 2, nullptr, 0);
        std::vector<uint8_t> st(sz); olfh_state_save(d, "", 0, 2, st.data(), sz);
        std::vector<double> pr(2 * 512);
        int m = olfh_state_values(st.data(), sz, pr.data(), (int) pr.size());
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
