// A render callback asked for no more frames at once than a Mac's sound device asks for.
//
// A Mac's output unit asks for some 512 frames at a time. iOS chooses the size itself, for every app
// that plays at once, and now and then asks for 4096. Brighter Shores mixes each request whole into
// buffers with room for 2048 frames and does not check: a larger request wrote over the sound
// objects that follow, and the game crashed there, or a little later on its main thread.
#pragma once
#include <AudioToolbox/AudioToolbox.h>

enum { AKRenderPartFrames = 1024, AKRenderPartBuffers = 8 };

// Fills `buffers` with `frames` frames from `callback`, asked for in parts of at most AKRenderPartFrames,
// each with its own time and its own piece of every buffer. Buffers it cannot divide go to the
// callback as they are. Stops at the callback's first error. Runs on the sound thread: no locks, no allocation.
static inline OSStatus AKRenderInParts(const AURenderCallbackStruct *callback, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                                       UInt32 bus, UInt32 frames, AudioBufferList *buffers) {
    int divide = frames > AKRenderPartFrames && buffers && buffers->mNumberBuffers && buffers->mNumberBuffers <= AKRenderPartBuffers;
    for (UInt32 b = 0; divide && b < buffers->mNumberBuffers; b++)
        divide = buffers->mBuffers[b].mData && buffers->mBuffers[b].mDataByteSize && buffers->mBuffers[b].mDataByteSize % frames == 0;
    if (!divide) return callback->inputProc(callback->inputProcRefCon, flags, time, bus, frames, buffers);

    const AudioUnitRenderActionFlags asked = flags ? *flags : 0;
    AudioUnitRenderActionFlags told = 0, silent = kAudioUnitRenderAction_OutputIsSilence;
    for (UInt32 done = 0; done < frames;) {
        const UInt32 count = frames - done < AKRenderPartFrames ? frames - done : AKRenderPartFrames;
        struct { AudioBufferList list; AudioBuffer more[AKRenderPartBuffers - 1]; } part;
        part.list.mNumberBuffers = buffers->mNumberBuffers;
        AudioBuffer *pieces = part.list.mBuffers;
        for (UInt32 b = 0; b < buffers->mNumberBuffers; b++) {
            const UInt32 size = buffers->mBuffers[b].mDataByteSize / frames;
            pieces[b].mNumberChannels = buffers->mBuffers[b].mNumberChannels;
            pieces[b].mDataByteSize = size * count;
            pieces[b].mData = (char *)buffers->mBuffers[b].mData + (size_t)size * done;
        }
        AudioTimeStamp now;
        if (time) {
            now = *time;
            if (now.mFlags & kAudioTimeStampSampleTimeValid) now.mSampleTime += done;
            if (done) now.mFlags &= ~(AudioTimeStampFlags)(kAudioTimeStampHostTimeValid | kAudioTimeStampWordClockTimeValid | kAudioTimeStampSMPTETimeValid);
        }
        AudioUnitRenderActionFlags partFlags = asked;
        const OSStatus status = callback->inputProc(callback->inputProcRefCon, flags ? &partFlags : NULL, time ? &now : NULL, bus, count, &part.list);
        if (status) return status;
        told |= partFlags;
        silent &= partFlags;   // (the whole is silent only when every part is)
        done += count;
    }
    if (flags) *flags = (told & ~(AudioUnitRenderActionFlags)kAudioUnitRenderAction_OutputIsSilence) | silent;
    return noErr;
}
