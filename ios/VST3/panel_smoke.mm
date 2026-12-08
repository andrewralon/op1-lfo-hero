// Host-less smoke test of the panel: attaches it to an off-screen window, lets the engine run so the
// waveform moves, and writes a PNG. The MIDI out is started, so the device and port menus show what this Mac
// really has connected.
//   clang++ -std=c++17 -ObjC++ panel_smoke.mm build/libolfh.a -framework AppKit -framework SwiftUI \
//       -L/usr/lib/swift -Wl,-rpath,/usr/lib/swift -o build/panel_smoke && build/panel_smoke out.png
// Environment: DEVICE (0 op1, 1 tx6, 2 tp7, 3 auto), FOUND (a mask of the devices to pretend are connected,
// instead of the real scan), PORT (a chosen port), PRESET (an index to apply), STOPPED, SETUP (the "?" steps).
#import <AppKit/AppKit.h>
#include "olfh.h"
#include <cstdio>
#include <cstdlib>

static OlfhHandle engine;

static OlfhHandle getEngine(void*) { return engine; }
static float getV(void*, uint64_t a) { return olfh_get(engine, a); }
static void setV(void*, uint64_t a, float v, int32_t) { olfh_set(engine, a, v); }
static void changed(void*) { std::printf("changed (the host would mark the project edited)\n"); }
static void preset(void*, int32_t index)
{
    double pairs[2 * 1024];
    const int n = olfh_preset_values(index, pairs, 2 * 1024);
    for (int i = 0; i < n; ++i) olfh_set(engine, (uint64_t) pairs[i * 2], (float) pairs[i * 2 + 1]);
}

int main(int argc, char** argv)
{
    @autoreleasepool {
        [NSApplication sharedApplication];
        engine = olfh_create();
        if (const char* p = getenv("PORT")) olfh_midi_port_set(engine, p);
        if (getenv("FOUND") == nullptr) olfh_midi_start(engine);
        else olfh_set(engine, 9, (float) atoi(getenv("FOUND")));
        if (const char* d = getenv("DEVICE")) olfh_set(engine, 0, (float) atoi(d));
        if (const char* p = getenv("PRESET")) preset(nullptr, atoi(p));
        const int w = olfh_panel_width(), h = olfh_panel_height();
        NSWindow* win = [[NSWindow alloc] initWithContentRect:NSMakeRect(-6000, 200, w, h)
                                                    styleMask:NSWindowStyleMaskBorderless
                                                      backing:NSBackingStoreBuffered defer:NO];
        [win setReleasedWhenClosed:NO];
        void* panel = olfh_panel_create(nullptr, getEngine, getV, setV, changed, preset);
        olfh_panel_attach(panel, (__bridge void*) win.contentView);
        if (getenv("SETUP")) olfh_panel_show_setup(panel);
        [win orderFront:nil];

        // Run the engine as a host would (120 bpm, playing) while the run loop draws. Nothing is sent.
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
        std::printf("wrote %s (%dx%d), %lu bytes; device in use %g, found %g\n", path, w, h, (unsigned long) png.length,
                    olfh_get(engine, 8), olfh_get(engine, 9));

        olfh_panel_detach(panel);
        olfh_panel_destroy(panel);
        olfh_destroy(engine);
    }
    return 0;
}
