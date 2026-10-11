#pragma once
#include <CoreAudio/CoreAudio.h>
typedef struct AMRelay AMRelay;
AMRelay *AMRelayCreate(float gain);
void AMRelayFree(AMRelay *relay);
void AMRelaySetGain(AMRelay *relay, float gain);
float AMRelayPeak(AMRelay *relay);
OSStatus AMRelayStart(AMRelay *relay, AudioDeviceID device);
void AMRelayStop(AMRelay *relay);
// Pure render function shared by the HAL callback and buffer tests.
void AMRelayRender(AMRelay *relay, const AudioBufferList *input, AudioBufferList *output);
