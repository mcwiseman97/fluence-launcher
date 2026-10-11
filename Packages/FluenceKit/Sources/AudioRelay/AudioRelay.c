#include "AudioRelay.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <stddef.h>
struct AMRelay {
    _Atomic(float) gain;
    _Atomic(float) peak;
    AudioDeviceID device;
    AudioDeviceIOProcID proc;
};
AMRelay *AMRelayCreate(float gain) {
    AMRelay *r = calloc(1, sizeof(*r));
    if (r) { atomic_init(&r->gain, gain); atomic_init(&r->peak, 0); }
    return r;
}
void AMRelaySetGain(AMRelay *r, float gain) {
    atomic_store_explicit(&r->gain, isfinite(gain) ? fminf(1, fmaxf(0, gain)) : 0, memory_order_relaxed);
}
float AMRelayPeak(AMRelay *r) { return atomic_exchange_explicit(&r->peak, 0, memory_order_relaxed); }
void AMRelayRender(AMRelay *r, const AudioBufferList *input, AudioBufferList *output) {
    for (UInt32 b = 0; b < output->mNumberBuffers; b++) {
        if (output->mBuffers[b].mData) memset(output->mBuffers[b].mData, 0, output->mBuffers[b].mDataByteSize);
    }
    // The physical sub-device precedes the stereo mixdown tap in the aggregate.
    // Never copy physical input channels (e.g. a headset microphone) into output.
    if (!input || !input->mNumberBuffers) return;
    const AudioBuffer *tap = &input->mBuffers[input->mNumberBuffers - 1];
    if (!tap->mData || tap->mNumberChannels != 2) return;
    const float *samples = tap->mData;
    UInt32 frames = tap->mDataByteSize / (2 * sizeof(float));
    float gain = atomic_load_explicit(&r->gain, memory_order_relaxed), peak = 0;
    UInt32 channelOffset = 0;
    for (UInt32 b = 0; b < output->mNumberBuffers; b++) {
        AudioBuffer *out = &output->mBuffers[b];
        UInt32 channels = out->mNumberChannels;
        if (!out->mData || !channels) { channelOffset += channels; continue; }
        UInt32 count = out->mDataByteSize / (channels * sizeof(float));
        if (count > frames) count = frames;
        float *dest = out->mData;
        for (UInt32 f = 0; f < count; f++) {
            for (UInt32 c = 0; c < channels; c++) {
                UInt32 channel = channelOffset + c;
                // Feed only the first stereo pair; leave surround/extra channels silent.
                if (channel < 2) {
                    float value = samples[f * 2 + channel];
                    if (!isfinite(value)) value = 0;
                    dest[f * channels + c] = value * gain;
                    peak = fmaxf(peak, fabsf(value));
                }
            }
        }
        channelOffset += channels;
    }
    float old = atomic_load_explicit(&r->peak, memory_order_relaxed);
    atomic_store_explicit(&r->peak, fmaxf(old, peak), memory_order_relaxed);
}
static OSStatus render(AudioDeviceID device, const AudioTimeStamp *now,
    const AudioBufferList *input, const AudioTimeStamp *inputTime,
    AudioBufferList *output, const AudioTimeStamp *outputTime, void *context) {
    AMRelayRender(context, input, output);
    return noErr;
}
OSStatus AMRelayStart(AMRelay *r, AudioDeviceID device) {
    r->device = device;
    OSStatus status = AudioDeviceCreateIOProcID(device, render, r, &r->proc);
    // Enable only the final tap stream; physical inputs retain NULL ABL slots.
    if (status == noErr) {
        AudioObjectPropertyAddress streams = { kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain };
        UInt32 bytes = 0;
        status = AudioObjectGetPropertyDataSize(device, &streams, 0, NULL, &bytes);
        UInt32 count = bytes / sizeof(AudioStreamID);
        if (status == noErr && count > 0) {
            UInt32 size = (UInt32)(offsetof(AudioHardwareIOProcStreamUsage, mStreamIsOn) + count * sizeof(UInt32));
            AudioHardwareIOProcStreamUsage *usage = calloc(1, size);
            if (!usage) status = kAudioHardwareUnspecifiedError;
            else {
                usage->mIOProc = r->proc;
                usage->mNumberStreams = count;
                usage->mStreamIsOn[count - 1] = 1;
                AudioObjectPropertyAddress property = { kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain };
                status = AudioObjectSetPropertyData(device, &property, 0, NULL, size, usage);
                free(usage);
            }
        } else if (status == noErr) status = kAudioHardwareUnspecifiedError;
    }
    if (status == noErr) status = AudioDeviceStart(device, r->proc);
    if (status != noErr) AMRelayStop(r);
    return status;
}
void AMRelayStop(AMRelay *r) {
    if (r->proc) {
        AudioDeviceStop(r->device, r->proc);
        AudioDeviceDestroyIOProcID(r->device, r->proc);
        r->proc = NULL;
    }
}
void AMRelayFree(AMRelay *r) { if (r) { AMRelayStop(r); free(r); } }
