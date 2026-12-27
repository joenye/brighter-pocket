// The sound layer's requests to the game stay within what the game has room for (patch 0051,
// pocket/translation/AudioToolbox/RenderParts.h). The callback here is made as the game's is: a mixing
// buffer for 2048 frames, filled without a check, so with the sanitizers a larger request stops the test.
#include "../pocket/translation/AudioToolbox/RenderParts.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #x); exit(1); } } while (0)

typedef struct { int *mix; int next, calls, failAt, silentFrom; double time; UInt32 largest; int hostTimes; } Game;

static OSStatus render(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time, UInt32 bus, UInt32 frames, AudioBufferList *buffers) {
    Game *g = context;
    CHECK(bus == 0);
    if (g->calls == g->failAt) return -50;
    if (frames > g->largest) g->largest = frames;
    if (time) { CHECK(time->mSampleTime == g->time); g->time += frames; g->hostTimes += (time->mFlags & kAudioTimeStampHostTimeValid) != 0; }
    for (UInt32 i = 0; i < frames * 2; i++) g->mix[i] = g->next++;
    for (UInt32 b = 0; b < buffers->mNumberBuffers; b++) {
        CHECK(buffers->mBuffers[b].mDataByteSize == frames * 2 * sizeof(short));   // (the game checks this itself, and stays silent otherwise)
        for (UInt32 i = 0; i < frames * 2; i++) ((short *)buffers->mBuffers[b].mData)[i] = (short)g->mix[i];
    }
    if (flags && g->calls >= g->silentFrom) *flags |= kAudioUnitRenderAction_OutputIsSilence;
    g->calls++;
    return noErr;
}

static Game game(void) { return (Game){.mix = malloc(2048 * 2 * sizeof(int)), .failAt = -1, .silentFrom = 1000}; }

static void whole(UInt32 frames, UInt32 count, int calls) {
    Game g = game();
    AURenderCallbackStruct callback = {render, &g};
    struct { AudioBufferList list; AudioBuffer more[1]; } b = {.list.mNumberBuffers = count};
    AudioBuffer *all = b.list.mBuffers;
    for (UInt32 i = 0; i < count; i++) all[i] = (AudioBuffer){2, frames * 4, malloc(frames * 4)};
    AudioTimeStamp time = {.mSampleTime = 0, .mFlags = kAudioTimeStampSampleTimeValid | kAudioTimeStampHostTimeValid};
    AudioUnitRenderActionFlags flags = 0;
    CHECK(AKRenderInParts(&callback, &flags, &time, 0, frames, &b.list) == noErr);
    CHECK(g.calls == calls && g.largest <= AKRenderPartFrames && g.time == frames && g.hostTimes == 1 && flags == 0 && time.mSampleTime == 0);
    for (UInt32 i = 0; i < count; i++) {
        CHECK(all[i].mDataByteSize == frames * 4);
        for (UInt32 s = 0; s < frames * 2; s++) CHECK(((short *)all[i].mData)[s] == (short)s);   // (nothing skipped, repeated or out of order)
        free(all[i].mData);
    }
    free(g.mix);
}

int main(void) {
    whole(256, 1, 1); whole(512, 1, 1); whole(1024, 1, 1);
    whole(1025, 1, 2); whole(1156, 1, 2); whole(2048, 1, 2); whole(4096, 1, 4); whole(4096, 2, 4); whole(8192, 1, 8);

    // An error ends the request there; silence is told only when all of it is silent; no flags and no time are fine.
    short out[4096 * 2];
    AudioBufferList list = {1, {{2, sizeof out, out}}};
    Game g = game(); AURenderCallbackStruct callback = {render, &g};
    g.failAt = 2; CHECK(AKRenderInParts(&callback, NULL, NULL, 0, 4096, &list) == -50 && g.calls == 2);
    free(g.mix); g = game(); g.silentFrom = 2;
    AudioUnitRenderActionFlags flags = 0;
    CHECK(AKRenderInParts(&callback, &flags, NULL, 0, 4096, &list) == noErr && flags == 0);
    free(g.mix); g = game(); g.silentFrom = 0;
    CHECK(AKRenderInParts(&callback, &flags, NULL, 0, 4096, &list) == noErr && flags == kAudioUnitRenderAction_OutputIsSilence);
    free(g.mix);
    puts("render parts: a request of any size reaches the game in parts it has room for");
}
