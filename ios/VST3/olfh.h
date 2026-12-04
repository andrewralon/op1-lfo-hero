// C interface to the op1 lfo hero engine. Implemented in OlfhCAPI.swift (read its comments).
#pragma once
#include <stdint.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef void* OlfhHandle;

// Instance
OlfhHandle olfh_create(void);
void olfh_destroy(OlfhHandle);
void olfh_set(OlfhHandle, uint64_t address, float value);   // not from the render thread
float olfh_get(OlfhHandle, uint64_t address);

// Render thread. packed: `count` events of four int64 each (see olfh_pack_*). frames may be 0 (parameters only).
int32_t olfh_event_capacity(void);
void olfh_render(OlfhHandle, int64_t sampleTime, bool playing, double beat, double tempo,
                 double sampleRate, int32_t frames, double beatsPerBar, double meterBeat, double barStart,
                 const int64_t* packed, int32_t count);
// Render thread, after olfh_render: this buffer's MIDI to the device's port. hostTime: mach ticks of bufferStart.
void olfh_midi_send(OlfhHandle, int64_t bufferStart, double sampleRate, uint64_t hostTime, bool playing);
int32_t olfh_out_count(OlfhHandle);
void olfh_out_get(OlfhHandle, int32_t i, int64_t out[5]);   // sampleTime, status, data1, data2, length

// The published parameters
int32_t olfh_desc_count(void);
uint64_t olfh_desc_address(int32_t i);
double olfh_desc_min(int32_t i);
double olfh_desc_max(int32_t i);
double olfh_desc_default(int32_t i);
int32_t olfh_desc_unit(int32_t i);            // 0 indexed, 1 bpm, 2 generic
int32_t olfh_desc_string_count(int32_t i);    // 0 = a plain number
int32_t olfh_desc_text(int32_t i, int32_t field, int32_t k, char* buf, int32_t cap);   // 0 id, 1 name, 2 group id, 3 group name, 4 string k

// Factory presets
int32_t olfh_preset_count(void);
int32_t olfh_preset_name(int32_t i, char* buf, int32_t cap);
int32_t olfh_preset_values(int32_t i, double* out, int32_t cap);   // (address, value) pairs

// The MIDI out (shared with the Audio Unit): finds each device's port, reports the connected devices to the
// engine ("auto"), says "a plug-in is sending" to the app. Not from the render thread.
void olfh_midi_start(OlfhHandle);
void olfh_midi_stop(OlfhHandle);
int32_t olfh_midi_port_get(OlfhHandle, char* buf, int32_t cap);   // "" = each device's own port, by name
void olfh_midi_port_set(OlfhHandle, const char* name);

// Saved state (the Audio Unit's: version, params by address, port)
int32_t olfh_state_save(OlfhHandle, uint8_t* buf, int32_t cap);
int32_t olfh_state_port(const uint8_t* bytes, int32_t len, char* out, int32_t cap);  // the saved port ("" = auto)
int32_t olfh_state_values(const uint8_t* bytes, int32_t len, double* out, int32_t cap);   // pairs; -1 if not a state

// The panel (the shipping SwiftUI panel in an NSView). Main thread only.
typedef OlfhHandle (*OlfhGetEngine)(void* ctx);                                          // the engine to draw (may be NULL)
typedef float (*OlfhGetValue)(void* ctx, uint64_t address);
typedef void (*OlfhSetValue)(void* ctx, uint64_t address, float value, int32_t gesture); // 0 value, 1 touch, 2 release
typedef void (*OlfhChanged)(void* ctx);                                                  // saved, not a parameter (the port)
typedef void (*OlfhApplyPreset)(void* ctx, int32_t index);
int32_t olfh_panel_width(void);
int32_t olfh_panel_height(void);
void* olfh_panel_create(void* ctx, OlfhGetEngine engine, OlfhGetValue get, OlfhSetValue set, OlfhChanged changed,
                        OlfhApplyPreset preset);
void olfh_panel_attach(void* panel, void* parentNSView);
void olfh_panel_detach(void* panel);
void olfh_panel_destroy(void* panel);
/// Shows the setup steps over the panel, as its "?" does (for panel_smoke's SETUP).
void olfh_panel_show_setup(void* panel);

#ifdef __cplusplus
}

// Packing helpers for olfh_render's events.
inline void olfh_pack_param(int64_t* dst, uint64_t address, float value)
{
    uint32_t bits; __builtin_memcpy(&bits, &value, 4);
    dst[0] = 0; dst[1] = 0; dst[2] = (int64_t) address; dst[3] = (int64_t) bits;
}
inline void olfh_pack_midi(int64_t* dst, int64_t sampleTime, uint8_t length, uint8_t status, uint8_t d1, uint8_t d2)
{
    dst[0] = 1 | ((int64_t) length << 8) | ((int64_t) status << 16) | ((int64_t) d1 << 24) | ((int64_t) d2 << 32);
    dst[1] = sampleTime; dst[2] = 0; dst[3] = 0;
}
#endif
