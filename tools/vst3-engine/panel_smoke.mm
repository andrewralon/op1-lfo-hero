// Host-less smoke test of the panel: attaches it to an off-screen window, lets the engine run so the
// waveform moves, drives a few edits through the callbacks, and writes a PNG.
//   clang++ -std=c++17 -ObjC++ panel_smoke.mm build/libolfh.a -framework AppKit -framework SwiftUI \
//       -L/usr/lib/swift -Wl,-rpath,/usr/lib/swift -o build/panel_smoke && build/panel_smoke out.png
#import <AppKit/AppKit.h>
#include "olfh.h"
#include <cstdio>

static OlfhHandle engine;
static int edits = 0, touches = 0, releases = 0;

static float getV(void*, uint64_t a) { return olfh_get(engine, a); }
static void setV(void*, uint64_t a, float v, int32_t ev) { olfh_set(engine, a, v); ++edits; if (ev == 1) ++touches; if (ev == 2) ++releases; }
static int32_t detail(void*, char* buf, int32_t cap) { const char* d = getenv("DETAIL"); return (int32_t) snprintf(buf, (size_t) cap, "%s", d ? d : ""); }
static int32_t ports(void*, char* buf, int32_t cap) { return (int32_t) snprintf(buf, (size_t) cap, "IAC Driver Bus 1\nOP-1\nAkai Network - DAW Control\nAkai Network - MIDI"); }
static int32_t portGet(void*, char* buf, int32_t cap) { const char* p = getenv("PORT"); return (int32_t) snprintf(buf, (size_t) cap, "%s", p ? p : "OP-1"); }
static void portSet(void*, const char* name) { std::printf("port chosen: '%s'\n", name); }
static int32_t autoState(void*) { const char* a = getenv("AUTO"); return a ? atoi(a) : 0; }   // bit 0: auto on; the rest: 0 none seen, else 1 + device
static void autoSet(void*, int32_t on) { std::printf("auto: %d\n", on); }
static int32_t portAuto(void*) { const char* a = getenv("PORTAUTO"); return a ? atoi(a) : 0; }

int main(int argc, char** argv)
{
    @autoreleasepool {
        [NSApplication sharedApplication];
        engine = olfh_create();
        if (const char* d = getenv("DEVICE")) olfh_set(engine, 0, (float) atoi(d));   // 0 op1, 1 tx6, 2 tp7
        const int w = olfh_panel_width(), h = olfh_panel_height();
        NSWindow* win = [[NSWindow alloc] initWithContentRect:NSMakeRect(-6000, 200, w, h)
                                                    styleMask:NSWindowStyleMaskBorderless
                                                      backing:NSBackingStoreBuffered defer:NO];
        [win setReleasedWhenClosed:NO];
        void* panel = olfh_panel_create(engine, nullptr, getV, setV, detail, ports, portGet, portSet, autoState, autoSet, portAuto);
        olfh_panel_attach(panel, (__bridge void*) win.contentView);
        [win orderFront:nil];

        // Run the engine as a host would (120 bpm, playing) while the run loop draws.
        long long t = 0;
        for (int i = 0; i < 90; ++i) {
            for (int b = 0; b < 4; ++b, t += 512)
                olfh_render(engine, t, getenv("STOPPED") == nullptr, t / 48000.0 * 2.0, 120, 48000, 512, 4, 1, 0, nullptr, 0);
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        }

        NSView* root = win.contentView;
        NSBitmapImageRep* rep = [root bitmapImageRepForCachingDisplayInRect:root.bounds];
        [root cacheDisplayInRect:root.bounds toBitmapImageRep:rep];
        NSData* png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        const char* path = argc > 1 ? argv[1] : "panel.png";
        [png writeToFile:[NSString stringWithUTF8String:path] atomically:YES];
        std::printf("wrote %s (%dx%d), %lu bytes; engine render events %d\n", path, w, h, (unsigned long) png.length, olfh_out_count(engine));

        olfh_panel_detach(panel);
        olfh_panel_destroy(panel);
        olfh_destroy(engine);
    }
    return 0;
}
