// V0: drive the Swift engine from C++ through olfh.h, as the VST3 shell will.
#include "olfh.h"
#include <cstdio>
int main() {
    OlfhHandle h = olfh_create();
    std::printf("params: %d\n", olfh_param_count());
    const uint64_t slot0 = 100;                       // LfoParamAddress.slot(0, ...)
    for (int paramIdx = 0; paramIdx < 4; ++paramIdx) {
        olfh_set(h, slot0 + 0, 1);                    // on
        olfh_set(h, slot0 + 1, 1);                    // track 1
        olfh_set(h, slot0 + 2, (float) paramIdx);     // OP-1 param index
        olfh_set(h, slot0 + 3, 0);                    // sine
        olfh_set(h, slot0 + 4, 3);                    // rate index
        olfh_set(h, slot0 + 5, 50);                   // centre
        olfh_set(h, slot0 + 6, 40);                   // depth
        const double sr = 48000, tempo = 120; const int frames = 512;
        double beat = 0; long long t = 0; int n = 0; int total = 0;
        std::printf("-- OP-1 param index %d\n", paramIdx);
        for (int b = 0; b < 400 && n < 6; ++b) {
            olfh_render(h, t, true, beat, tempo, sr, frames, 4, 1, 0);
            for (int i = 0, c = olfh_out_count(h); i < c && n < 6; ++i, ++n) {
                int64_t e[4]; olfh_out_get(h, i, e);
                std::printf("  t=%lld  %02llx %3lld %3lld\n", (long long) e[0], (long long) e[1], (long long) e[2], (long long) e[3]);
            }
            total += olfh_out_count(h);
            t += frames; beat += frames / sr * tempo / 60.0;
        }
        std::printf("  (%d events in 400 buffers)\n", total);
    }
    olfh_destroy(h);
}
