// What the in-game settings use of the launcher. They are in the AppKit adapter, an image of its own that is built and loaded
// without the launcher too (the emulator), so they find the launcher's functions by name.
//
// POCKET_BY_NAME marks such a function in the launcher's header, so that the linker keeps its name; LAUNCHER calls it, or
// gives the fallback without the launcher. (The launcher's constants cannot be shared so: a notification's name is a
// static in its header.)
#pragma once
#include <dlfcn.h>

#define POCKET_BY_NAME extern __attribute__((visibility("default"), used))
#define LAUNCHER_HAS(function) (dlsym(RTLD_DEFAULT, #function) != NULL)
#define LAUNCHER(function, fallback, ...) \
    ({ __typeof__(&function) launcher_ = (__typeof__(&function))dlsym(RTLD_DEFAULT, #function); launcher_ ? launcher_(__VA_ARGS__) : (fallback); })
