// C interface to the op1 lfo hero engine (V0 spike). Implemented in OlfhCAPI.swift.
#pragma once
#include <stdint.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef void* OlfhHandle;
OlfhHandle olfh_create(void);
void olfh_destroy(OlfhHandle);
void olfh_set(OlfhHandle, uint64_t address, float value);
float olfh_get(OlfhHandle, uint64_t address);
void olfh_render(OlfhHandle, int64_t sampleTime, bool playing, double beat, double tempo,
                 double sampleRate, int32_t frames, double beatsPerBar, double meterBeat, double barStart);
int32_t olfh_out_count(OlfhHandle);
void olfh_out_get(OlfhHandle, int32_t i, int64_t out[4]);   // sampleTime, status, data1, data2
int32_t olfh_param_count(void);
#ifdef __cplusplus
}
#endif
