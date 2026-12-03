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

// Render thread. packed: `count` events of four int64 each (see olfh_pack_*).
int32_t olfh_event_capacity(void);
void olfh_render(OlfhHandle, int64_t sampleTime, bool playing, double beat, double tempo,
                 double sampleRate, int32_t frames, double beatsPerBar, double meterBeat, double barStart,
                 const int64_t* packed, int32_t count);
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

// Saved state
int32_t olfh_state_save(OlfhHandle, const char* port, int32_t autoDevice, int32_t manualDevice, uint8_t* buf, int32_t cap);   // port: this instance's chosen MIDI port, "" = automatic; autoDevice -1 = omit; manualDevice -1 = the engine's own
int32_t olfh_state_port(const uint8_t* bytes, int32_t len, char* out, int32_t cap);  // the saved port (0 = none)
int32_t olfh_state_auto(const uint8_t* bytes, int32_t len);                          // the saved device-auto: 1, 0, or -1 if none
int32_t olfh_state_values(const uint8_t* bytes, int32_t len, double* out, int32_t cap);   // pairs; -1 if not a state

// Devices
int32_t olfh_device_count(void);
int32_t olfh_device_token_count(int32_t device);
int32_t olfh_device_token(int32_t device, int32_t k, char* buf, int32_t cap);

// The panel (the shipping SwiftUI panel in an NSView). Main thread only.
typedef float (*OlfhGetValue)(void* ctx, uint64_t address);
typedef void (*OlfhSetValue)(void* ctx, uint64_t address, float value, int32_t event);   // event: 0 value, 1 touch, 2 release
typedef int32_t (*OlfhDetailText)(void* ctx, char* buf, int32_t cap);                    // the footer's detail line
typedef int32_t (*OlfhPortList)(void* ctx, char* buf, int32_t cap);                      // the MIDI destinations, one name per line
typedef int32_t (*OlfhPortGet)(void* ctx, char* buf, int32_t cap);                       // the chosen port (empty = automatic)
typedef void (*OlfhPortSet)(void* ctx, const char* name);                                // choose a port ("" = automatic)
typedef int32_t (*OlfhAutoState)(void* ctx);                                             // device auto: -1 off, 0 on and none found, 1+d on and device d found
typedef void (*OlfhAutoSet)(void* ctx, int32_t on);                                      // turn device auto on or off
typedef int32_t (*OlfhPortAuto)(void* ctx);                                              // the port menu's "auto": 0 = no port found, 1+d = device d's port found
int32_t olfh_panel_width(void);
int32_t olfh_panel_height(void);
void* olfh_panel_create(OlfhHandle engine, void* ctx, OlfhGetValue get, OlfhSetValue set, OlfhDetailText detail,
                        OlfhPortList ports, OlfhPortGet port, OlfhPortSet setPort, OlfhAutoState autoState, OlfhAutoSet setAuto, OlfhPortAuto portAuto);
void olfh_panel_attach(void* panel, void* parentNSView);
void olfh_panel_detach(void* panel);
void olfh_panel_destroy(void* panel);

// The device to drive (shared with the Audio Unit): by hand, or in auto the connected one
int32_t olfh_resolve_device(int32_t autoOn, uint32_t foundMask, int32_t manual);

// Tell the app a plug-in is sending to this device (not from the render thread)
void olfh_presence_post(int32_t device);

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
