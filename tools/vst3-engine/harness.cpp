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

    olfh_destroy(h); olfh_destroy(h2);
    std::printf(failures ? "\n%d FAILED\n" : "\nall checks passed\n", failures);
    return failures ? 1 : 0;
}
