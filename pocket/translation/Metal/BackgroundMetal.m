// Background Metal guard for iOS apps kept running in the background (UIBackgroundModes audio).
//
// iOS forbids GPU execution while an app is in the background: any MTLCommandBuffer committed
// there fails with MTLCommandBufferErrorNotPermitted, and its completion handler still runs.
// A macOS guest that uploads textures or copies GPU buffers with MTLBlitCommandEncoder and
// does not check commandBuffer.status treats those failed uploads as done, leaving Private
// textures and copied buffers empty until the game destroys and recreates them.
//
// This guard intercepts Metal command buffers, blit encoders and CAMetalLayer drawables:
//   - Entering the background drains in-flight foreground command buffers (waitUntilCompleted)
//     before returning from the notification so iOS does not abort work already on the GPU.
//   - While backgrounded, CAMetalLayer -nextDrawable returns nil immediately instead of
//     stalling for Core Animation's 1 s timeout; MTLCommandBuffer -commit does not submit to
//     the GPU, preserves every blit operation (executing Shared->Shared buffer copies and
//     Shared fills directly on the CPU, and snapshotting and queueing Private/texture blits),
//     and invokes the command buffer's completion and presented handlers on a serial queue so
//     the guest's frame semaphores never deadlock.
//   - Returning to the foreground replays all queued blit operations (for destinations still
//     alive) on a real MTLCommandBuffer before the next foreground command buffer is committed.
//   - If a command buffer committed right at the transition boundary is still refused by iOS
//     with MTLCommandBufferErrorNotPermitted, its recorded blits are queued and replayed on
//     the next foreground transition as well.
//
// Installed before AKInstallBCTextureFallback so BCTextures.m wraps outside this guard: on
// devices without native BC support, BCTextures.m decodes into its staging buffer before our
// commit runs, and our replay calls the underlying Metal IMPs directly with no double decode.
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <objc/runtime.h>
#include <stdatomic.h>
#include <string.h>
#import "AKSupport.h"
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif

// --- Hook table (original IMP per class and selector) -----------------------------------------

typedef struct { Class cls; SEL selector; IMP original; } AKBGHook;
enum { AKBGMaxHooks = 128 };
static AKBGHook bgHooks[AKBGMaxHooks];
static atomic_uint bgHookCount;

@interface AKBGStateTag : NSObject
@end
@implementation AKBGStateTag @end

static IMP bgOriginal(id self, SEL selector) {
    unsigned count = atomic_load_explicit(&bgHookCount, memory_order_acquire);
    for (Class cls = object_getClass(self); cls; cls = class_getSuperclass(cls)) {
        for (unsigned i = 0; i < count; i++) {
            if (bgHooks[i].cls == cls && bgHooks[i].selector == selector) return bgHooks[i].original;
        }
    }
    return NULL;
}

static void bgHook(Class cls, SEL selector, IMP replacement) {
    if (!cls) return;
    @synchronized ([AKBGStateTag class]) {
        unsigned count = atomic_load_explicit(&bgHookCount, memory_order_relaxed);
        for (unsigned i = 0; i < count; i++) {
            if (bgHooks[i].cls == cls && bgHooks[i].selector == selector) return;
        }
        Method method = class_getInstanceMethod(cls, selector);
        if (!method || count == AKBGMaxHooks || method_getImplementation(method) == replacement) return;
        bgHooks[count] = (AKBGHook){ cls, selector, method_getImplementation(method) };
        atomic_store_explicit(&bgHookCount, count + 1, memory_order_release);
        class_replaceMethod(cls, selector, replacement, method_getTypeEncoding(method));
    }
}

// --- Deferred blit records --------------------------------------------------------------------

typedef NS_ENUM(NSInteger, AKBGBlitKind) {
    AKBGBlitBufferToBuffer = 1,
    AKBGBlitBufferToTexture,
    AKBGBlitTextureToTextureRegion,
    AKBGBlitTextureToTextureSlices,
    AKBGBlitTextureToTextureFull,
    AKBGBlitFillBuffer,
    AKBGBlitGenerateMipmaps,
};

@interface AKBGBlitOp : NSObject {
@public
    AKBGBlitKind kind;
    __weak id<MTLCommandQueue> queue;
    // Source objects (retained until snapshotted or completed; snapshotData replaces srcBuffer).
    id<MTLBuffer> srcBuffer;
    NSData *snapshotData;
    __weak id<MTLTexture> srcTexture;
    // Destinations are weak: an asset destroyed before foreground needs no replay.
    __weak id<MTLBuffer> dstBuffer;
    __weak id<MTLTexture> dstTexture;
    // Buffer and texture parameters.
    NSUInteger srcOffset, dstOffset, size;
    NSUInteger bytesPerRow, bytesPerImage;
    MTLSize extent;
    MTLOrigin srcOrigin, dstOrigin;
    NSUInteger srcSlice, srcLevel, dstSlice, dstLevel, sliceCount, levelCount;
    MTLBlitOption options;
    BOOL hasOptions;
    uint8_t fillValue;
}
@end
@implementation AKBGBlitOp
- (BOOL)destinationAlive {
    switch (kind) {
        case AKBGBlitBufferToBuffer:
        case AKBGBlitFillBuffer:
            return dstBuffer != nil;
        case AKBGBlitBufferToTexture:
        case AKBGBlitTextureToTextureRegion:
        case AKBGBlitTextureToTextureSlices:
        case AKBGBlitTextureToTextureFull:
        case AKBGBlitGenerateMipmaps:
            return dstTexture != nil;
    }
    return NO;
}
- (id)destinationObject {
    switch (kind) {
        case AKBGBlitBufferToBuffer:
        case AKBGBlitFillBuffer:
            return dstBuffer;
        default:
            return dstTexture;
    }
}
- (BOOL)readsObject:(id)obj {
    if (!obj) return NO;
    if (kind == AKBGBlitBufferToBuffer || kind == AKBGBlitBufferToTexture) return srcBuffer == obj;
    if (kind == AKBGBlitTextureToTextureRegion || kind == AKBGBlitTextureToTextureSlices ||
        kind == AKBGBlitTextureToTextureFull) return srcTexture == obj;
    if (kind == AKBGBlitGenerateMipmaps) return dstTexture == obj;
    return NO;
}
- (BOOL)exactOverwriteOf:(AKBGBlitOp *)earlier {
    if (kind != earlier->kind) return NO;
    if (kind == AKBGBlitBufferToBuffer || kind == AKBGBlitFillBuffer) {
        id<MTLBuffer> a = dstBuffer, b = earlier->dstBuffer;
        return a && a == b && dstOffset == earlier->dstOffset && size == earlier->size;
    }
    if (kind == AKBGBlitBufferToTexture) {
        id<MTLTexture> a = dstTexture, b = earlier->dstTexture;
        return a && a == b && dstSlice == earlier->dstSlice && dstLevel == earlier->dstLevel &&
               dstOrigin.x == earlier->dstOrigin.x && dstOrigin.y == earlier->dstOrigin.y && dstOrigin.z == earlier->dstOrigin.z &&
               extent.width == earlier->extent.width && extent.height == earlier->extent.height && extent.depth == earlier->extent.depth &&
               options == earlier->options;
    }
    if (kind == AKBGBlitGenerateMipmaps) {
        id<MTLTexture> a = dstTexture, b = earlier->dstTexture;
        return a && a == b;
    }
    return NO;
}
- (void)snapshotSource {
    if (snapshotData || !srcBuffer) return;
    if (srcBuffer.storageMode != MTLStorageModeShared) return;
    const uint8_t *bytes = srcBuffer.contents;
    if (!bytes) return;
    NSUInteger length = srcBuffer.length;
    if (srcOffset > length) return;
    NSUInteger avail = length - srcOffset;
    NSUInteger needed = avail;
    if (kind == AKBGBlitBufferToBuffer) {
        needed = size;
    } else if (kind == AKBGBlitBufferToTexture) {
        if (extent.depth > 1 && bytesPerImage > 0) needed = bytesPerImage * extent.depth;
        else if (bytesPerImage > 0) needed = bytesPerImage;
        else if (bytesPerRow > 0 && extent.height > 0) needed = bytesPerRow * extent.height;
    }
    if (needed > avail) needed = avail;
    snapshotData = [NSData dataWithBytes:bytes + srcOffset length:needed];
    srcBuffer = nil;
    srcOffset = 0;
}
@end

// --- Per-command-buffer, encoder and drawable state -------------------------------------------

@interface AKBGCommandState : NSObject
@property (nonatomic, strong) NSMutableArray<AKBGBlitOp *> *blits;
@property (nonatomic, strong) NSMutableArray<MTLCommandBufferHandler> *completedHandlers;
@property (nonatomic, strong) id<MTLDrawable> presentedDrawable;
@property (nonatomic, assign) BOOL suppressed;
@property (nonatomic, strong) dispatch_group_t syntheticDone;
@end
@implementation AKBGCommandState @end

@interface AKBGEncoderOwner : NSObject
@property (nonatomic, weak) id<MTLCommandBuffer> commandBuffer;
@end
@implementation AKBGEncoderOwner @end

static char commandStateKey, encoderOwnerKey, drawableHandlersKey;

static AKBGCommandState *commandState(id commandBuffer, BOOL create) {
    if (!commandBuffer) return nil;
    @synchronized (commandBuffer) {
        AKBGCommandState *state = objc_getAssociatedObject(commandBuffer, &commandStateKey);
        if (!state && create) {
            state = [AKBGCommandState new];
            objc_setAssociatedObject(commandBuffer, &commandStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return state;
    }
}

static void recordBlit(id encoder, AKBGBlitOp *op) {
    AKBGEncoderOwner *owner = objc_getAssociatedObject(encoder, &encoderOwnerKey);
    id<MTLCommandBuffer> cmd = owner.commandBuffer;
    if (!cmd) return;
    op->queue = cmd.commandQueue;
    AKBGCommandState *state = commandState(cmd, YES);
    @synchronized (state) {
        if (!state.blits) state.blits = [NSMutableArray new];
        [state.blits addObject:op];
    }
}

// --- Shared global state (lock order: commitLock -> stateLock) --------------------------------

static NSLock *commitLock;
static NSLock *stateLock;
static dispatch_queue_t completionQueue;
static NSMutableArray<AKBGBlitOp *> *pendingBlits;
static NSMutableSet<id<MTLCommandBuffer>> *inFlight;
static atomic_bool bgActive;          // YES while in background (no GPU commits permitted)
static atomic_bool bgInactive;        // YES after WillResignActive until DidBecomeActive
static atomic_bool bgSimulateRefusal; // host test hook only
static atomic_uint_fast64_t bgSuppressedCommits;
static atomic_uint_fast64_t bgReplayedBlits;
static atomic_uint_fast64_t bgDirectCpuBlits;
static atomic_uint_fast64_t bgRecoveredCommits;

static void initGlobals(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        commitLock = [NSLock new];
        stateLock = [NSLock new];
        completionQueue = dispatch_queue_create("tolkara.metal.background.completions", DISPATCH_QUEUE_SERIAL);
        pendingBlits = [NSMutableArray new];
        inFlight = [NSMutableSet new];
    });
}

bool AKMetalIsBackgrounded(void) { return atomic_load_explicit(&bgActive, memory_order_acquire); }

// --- Queueing and CPU fast path ---------------------------------------------------------------

static BOOL queueReferencesObjectLocked(id obj) {
    if (!obj) return NO;
    for (AKBGBlitOp *existing in pendingBlits) {
        if ([existing destinationObject] == obj || [existing readsObject:obj]) return YES;
    }
    return NO;
}

static void pruneAndEnqueueLocked(NSArray<AKBGBlitOp *> *ops, BOOL prepend) {
    // Drop entries whose weak destinations have been deallocated.
    for (NSInteger i = (NSInteger)pendingBlits.count - 1; i >= 0; i--) {
        if (![pendingBlits[(NSUInteger)i] destinationAlive]) [pendingBlits removeObjectAtIndex:(NSUInteger)i];
    }
    if (prepend) {
        NSUInteger insertAt = 0;
        for (AKBGBlitOp *op in ops) {
            if (![op destinationAlive]) continue;
            [pendingBlits insertObject:op atIndex:insertAt++];
        }
        return;
    }
    for (AKBGBlitOp *op in ops) {
        if (![op destinationAlive]) continue;
        // Coalesce an identical earlier write when no later queued op reads that destination.
        id dst = [op destinationObject];
        for (NSInteger i = (NSInteger)pendingBlits.count - 1; i >= 0; i--) {
            AKBGBlitOp *earlier = pendingBlits[(NSUInteger)i];
            if ([earlier readsObject:dst]) break;
            if ([op exactOverwriteOf:earlier]) {
                [pendingBlits removeObjectAtIndex:(NSUInteger)i];
                break;
            }
        }
        [pendingBlits addObject:op];
    }
}

static void handleBackgroundBlits(NSArray<AKBGBlitOp *> *ops) {
    if (!ops.count) return;
    NSMutableArray<AKBGBlitOp *> *toQueue = [NSMutableArray new];
    for (AKBGBlitOp *op in ops) {
        if (![op destinationAlive]) continue;
        // On Apple Silicon unified memory, Shared->Shared buffer copies and Shared fills can
        // complete immediately on the CPU while no GPU command buffers are executing, avoiding
        // RAM growth and keeping chained copies (A->B, B->C) coherent right away.
        BOOL executedOnCPU = NO;
        if (op->kind == AKBGBlitBufferToBuffer) {
            id<MTLBuffer> src = op->srcBuffer, dst = op->dstBuffer;
            if (!op->snapshotData && src && dst &&
                src.storageMode == MTLStorageModeShared && dst.storageMode == MTLStorageModeShared &&
                src.contents && dst.contents &&
                op->srcOffset + op->size <= src.length && op->dstOffset + op->size <= dst.length) {
                [stateLock lock];
                BOOL blocked = queueReferencesObjectLocked(src) || queueReferencesObjectLocked(dst);
                if (!blocked) {
                    // Check if any op already staged in toQueue touches src or dst.
                    for (AKBGBlitOp *staged in toQueue) {
                        if ([staged destinationObject] == src || [staged destinationObject] == dst || [staged readsObject:dst]) {
                            blocked = YES; break;
                        }
                    }
                }
                if (!blocked) {
                    memmove((uint8_t *)dst.contents + op->dstOffset, (const uint8_t *)src.contents + op->srcOffset, op->size);
                    executedOnCPU = YES;
                    atomic_fetch_add(&bgDirectCpuBlits, 1);
                }
                [stateLock unlock];
            }
        } else if (op->kind == AKBGBlitFillBuffer) {
            id<MTLBuffer> dst = op->dstBuffer;
            if (dst && dst.storageMode == MTLStorageModeShared && dst.contents &&
                op->dstOffset + op->size <= dst.length) {
                [stateLock lock];
                BOOL blocked = queueReferencesObjectLocked(dst);
                if (!blocked) {
                    for (AKBGBlitOp *staged in toQueue) {
                        if ([staged destinationObject] == dst || [staged readsObject:dst]) { blocked = YES; break; }
                    }
                }
                if (!blocked) {
                    memset((uint8_t *)dst.contents + op->dstOffset, op->fillValue, op->size);
                    executedOnCPU = YES;
                    atomic_fetch_add(&bgDirectCpuBlits, 1);
                }
                [stateLock unlock];
            }
        }
        if (!executedOnCPU) {
            [op snapshotSource];
            [toQueue addObject:op];
        }
    }
    if (toQueue.count) {
        [stateLock lock];
        pruneAndEnqueueLocked(toQueue, NO);
        [stateLock unlock];
    }
}

// --- Foreground replay (caller holds commitLock) ----------------------------------------------

typedef id (*BlitEncIMP)(id, SEL);
typedef void (*CommitIMP)(id, SEL);
typedef void (*AddCompletedIMP)(id, SEL, MTLCommandBufferHandler);
typedef void (*CopyBufBufIMP)(id, SEL, id<MTLBuffer>, NSUInteger, id<MTLBuffer>, NSUInteger, NSUInteger);
typedef void (*CopyBufTexIMP)(id, SEL, id<MTLBuffer>, NSUInteger, NSUInteger, NSUInteger, MTLSize, id<MTLTexture>, NSUInteger, NSUInteger, MTLOrigin);
typedef void (*CopyBufTexOptIMP)(id, SEL, id<MTLBuffer>, NSUInteger, NSUInteger, NSUInteger, MTLSize, id<MTLTexture>, NSUInteger, NSUInteger, MTLOrigin, MTLBlitOption);
typedef void (*CopyTexRegIMP)(id, SEL, id<MTLTexture>, NSUInteger, NSUInteger, MTLOrigin, MTLSize, id<MTLTexture>, NSUInteger, NSUInteger, MTLOrigin);
typedef void (*CopyTexSlicesIMP)(id, SEL, id<MTLTexture>, NSUInteger, NSUInteger, id<MTLTexture>, NSUInteger, NSUInteger, NSUInteger, NSUInteger);
typedef void (*CopyTexFullIMP)(id, SEL, id<MTLTexture>, id<MTLTexture>);
typedef void (*FillBufIMP)(id, SEL, id<MTLBuffer>, NSRange, uint8_t);
typedef void (*GenMipIMP)(id, SEL, id<MTLTexture>);

static BOOL isBackgroundRefusal(id<MTLCommandBuffer> done) {
    if (done.status != MTLCommandBufferStatusError) return NO;
    NSError *error = done.error;
    return [error.domain isEqualToString:MTLCommandBufferErrorDomain] &&
           error.code == MTLCommandBufferErrorNotPermitted;
}

static void encodeOpDirect(id<MTLBlitCommandEncoder> encoder, id<MTLDevice> device, AKBGBlitOp *op, NSMutableArray *keepAlive) {
    switch (op->kind) {
        case AKBGBlitBufferToBuffer: {
            id<MTLBuffer> dst = op->dstBuffer;
            if (!dst) return;
            id<MTLBuffer> src = op->srcBuffer;
            NSUInteger srcOff = op->srcOffset;
            if (op->snapshotData) {
                src = [device newBufferWithBytes:op->snapshotData.bytes length:op->snapshotData.length options:MTLResourceStorageModeShared];
                srcOff = 0;
                if (!src) return;
                [keepAlive addObject:src];
            }
            if (!src) return;
            SEL sel = @selector(copyFromBuffer:sourceOffset:toBuffer:destinationOffset:size:);
            CopyBufBufIMP fn = (CopyBufBufIMP)bgOriginal(encoder, sel);
            if (fn) fn(encoder, sel, src, srcOff, dst, op->dstOffset, op->size);
            else [encoder copyFromBuffer:src sourceOffset:srcOff toBuffer:dst destinationOffset:op->dstOffset size:op->size];
            break;
        }
        case AKBGBlitBufferToTexture: {
            id<MTLTexture> dst = op->dstTexture;
            if (!dst) return;
            id<MTLBuffer> src = op->srcBuffer;
            NSUInteger srcOff = op->srcOffset;
            if (op->snapshotData) {
                src = [device newBufferWithBytes:op->snapshotData.bytes length:op->snapshotData.length options:MTLResourceStorageModeShared];
                srcOff = 0;
                if (!src) return;
                [keepAlive addObject:src];
            }
            if (!src) return;
            if (op->hasOptions) {
                SEL sel = @selector(copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:options:);
                CopyBufTexOptIMP fn = (CopyBufTexOptIMP)bgOriginal(encoder, sel);
                if (fn) fn(encoder, sel, src, srcOff, op->bytesPerRow, op->bytesPerImage, op->extent, dst, op->dstSlice, op->dstLevel, op->dstOrigin, op->options);
                else [encoder copyFromBuffer:src sourceOffset:srcOff sourceBytesPerRow:op->bytesPerRow sourceBytesPerImage:op->bytesPerImage sourceSize:op->extent toTexture:dst destinationSlice:op->dstSlice destinationLevel:op->dstLevel destinationOrigin:op->dstOrigin options:op->options];
            } else {
                SEL sel = @selector(copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:);
                CopyBufTexIMP fn = (CopyBufTexIMP)bgOriginal(encoder, sel);
                if (fn) fn(encoder, sel, src, srcOff, op->bytesPerRow, op->bytesPerImage, op->extent, dst, op->dstSlice, op->dstLevel, op->dstOrigin);
                else [encoder copyFromBuffer:src sourceOffset:srcOff sourceBytesPerRow:op->bytesPerRow sourceBytesPerImage:op->bytesPerImage sourceSize:op->extent toTexture:dst destinationSlice:op->dstSlice destinationLevel:op->dstLevel destinationOrigin:op->dstOrigin];
            }
            break;
        }
        case AKBGBlitTextureToTextureRegion: {
            id<MTLTexture> src = op->srcTexture, dst = op->dstTexture;
            if (!src || !dst) return;
            SEL sel = @selector(copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:);
            CopyTexRegIMP fn = (CopyTexRegIMP)bgOriginal(encoder, sel);
            if (fn) fn(encoder, sel, src, op->srcSlice, op->srcLevel, op->srcOrigin, op->extent, dst, op->dstSlice, op->dstLevel, op->dstOrigin);
            else [encoder copyFromTexture:src sourceSlice:op->srcSlice sourceLevel:op->srcLevel sourceOrigin:op->srcOrigin sourceSize:op->extent toTexture:dst destinationSlice:op->dstSlice destinationLevel:op->dstLevel destinationOrigin:op->dstOrigin];
            break;
        }
        case AKBGBlitTextureToTextureSlices: {
            id<MTLTexture> src = op->srcTexture, dst = op->dstTexture;
            if (!src || !dst) return;
            SEL sel = @selector(copyFromTexture:sourceSlice:sourceLevel:toTexture:destinationSlice:destinationLevel:sliceCount:levelCount:);
            CopyTexSlicesIMP fn = (CopyTexSlicesIMP)bgOriginal(encoder, sel);
            if (fn) fn(encoder, sel, src, op->srcSlice, op->srcLevel, dst, op->dstSlice, op->dstLevel, op->sliceCount, op->levelCount);
            else [encoder copyFromTexture:src sourceSlice:op->srcSlice sourceLevel:op->srcLevel toTexture:dst destinationSlice:op->dstSlice destinationLevel:op->dstLevel sliceCount:op->sliceCount levelCount:op->levelCount];
            break;
        }
        case AKBGBlitTextureToTextureFull: {
            id<MTLTexture> src = op->srcTexture, dst = op->dstTexture;
            if (!src || !dst) return;
            SEL sel = @selector(copyFromTexture:toTexture:);
            CopyTexFullIMP fn = (CopyTexFullIMP)bgOriginal(encoder, sel);
            if (fn) fn(encoder, sel, src, dst);
            else [encoder copyFromTexture:src toTexture:dst];
            break;
        }
        case AKBGBlitFillBuffer: {
            id<MTLBuffer> dst = op->dstBuffer;
            if (!dst) return;
            SEL sel = @selector(fillBuffer:range:value:);
            FillBufIMP fn = (FillBufIMP)bgOriginal(encoder, sel);
            if (fn) fn(encoder, sel, dst, NSMakeRange(op->dstOffset, op->size), op->fillValue);
            else [encoder fillBuffer:dst range:NSMakeRange(op->dstOffset, op->size) value:op->fillValue];
            break;
        }
        case AKBGBlitGenerateMipmaps: {
            id<MTLTexture> dst = op->dstTexture;
            if (!dst) return;
            SEL sel = @selector(generateMipmapsForTexture:);
            GenMipIMP fn = (GenMipIMP)bgOriginal(encoder, sel);
            if (fn) fn(encoder, sel, dst);
            else [encoder generateMipmapsForTexture:dst];
            break;
        }
    }
}

static void flushPendingBlitsLocked(void) {
    if (AKMetalIsBackgrounded()) return;
    NSArray<AKBGBlitOp *> *batch = nil;
    [stateLock lock];
    if (pendingBlits.count) {
        batch = [pendingBlits copy];
        [pendingBlits removeAllObjects];
    }
    [stateLock unlock];
    if (!batch.count) return;

    NSUInteger idx = 0, totalReplayed = 0;
    while (idx < batch.count) {
        AKBGBlitOp *first = batch[idx];
        id<MTLCommandQueue> queue = first->queue;
        NSMutableArray<AKBGBlitOp *> *group = [NSMutableArray new];
        while (idx < batch.count && batch[idx]->queue == queue) {
            if ([batch[idx] destinationAlive]) [group addObject:batch[idx]];
            idx++;
        }
        if (!queue || !group.count) continue;
        id<MTLCommandBuffer> replay = [queue commandBuffer];
        if (!replay) continue;
        BlitEncIMP makeBlit = (BlitEncIMP)bgOriginal(replay, @selector(blitCommandEncoder));
        id<MTLBlitCommandEncoder> encoder = makeBlit ? makeBlit(replay, @selector(blitCommandEncoder)) : [replay blitCommandEncoder];
        if (!encoder) continue;
        NSMutableArray *keepAlive = [NSMutableArray new];
        for (AKBGBlitOp *op in group) encodeOpDirect(encoder, queue.device, op, keepAlive);
        [encoder endEncoding];
        totalReplayed += group.count;

        [stateLock lock];
        [inFlight addObject:replay];
        [stateLock unlock];
        AddCompletedIMP addDone = (AddCompletedIMP)bgOriginal(replay, @selector(addCompletedHandler:));
        MTLCommandBufferHandler handler = ^(id<MTLCommandBuffer> done) {
            (void)keepAlive;
            [stateLock lock];
            [inFlight removeObject:done];
            if (isBackgroundRefusal(done)) {
                pruneAndEnqueueLocked(group, YES);
            }
            [stateLock unlock];
        };
        if (addDone) addDone(replay, @selector(addCompletedHandler:), handler);
        else [replay addCompletedHandler:handler];

        CommitIMP realCommit = (CommitIMP)bgOriginal(replay, @selector(commit));
        if (realCommit) realCommit(replay, @selector(commit));
        else [replay commit];
    }
    if (totalReplayed) {
        atomic_fetch_add(&bgReplayedBlits, totalReplayed);
        AKLog(@"Metal: replayed %lu deferred background blit op(s) on foreground", (unsigned long)totalReplayed);
    }
}

// --- Blit encoder hooks -----------------------------------------------------------------------

static void bgCopyBufBuf(id self, SEL sel, id<MTLBuffer> src, NSUInteger srcOff, id<MTLBuffer> dst, NSUInteger dstOff, NSUInteger size) {
    if (src && dst && size) {
        AKBGBlitOp *op = [AKBGBlitOp new];
        op->kind = AKBGBlitBufferToBuffer;
        op->srcBuffer = src; op->srcOffset = srcOff;
        op->dstBuffer = dst; op->dstOffset = dstOff;
        op->size = size;
        recordBlit(self, op);
    }
    ((CopyBufBufIMP)bgOriginal(self, sel))(self, sel, src, srcOff, dst, dstOff, size);
}

static void bgCopyBufTex(id self, SEL sel, id<MTLBuffer> src, NSUInteger srcOff, NSUInteger bpr, NSUInteger bpi, MTLSize size,
                         id<MTLTexture> dst, NSUInteger slice, NSUInteger level, MTLOrigin origin) {
    if (src && dst) {
        AKBGBlitOp *op = [AKBGBlitOp new];
        op->kind = AKBGBlitBufferToTexture;
        op->srcBuffer = src; op->srcOffset = srcOff;
        op->bytesPerRow = bpr; op->bytesPerImage = bpi; op->extent = size;
        op->dstTexture = dst; op->dstSlice = slice; op->dstLevel = level; op->dstOrigin = origin;
        op->hasOptions = NO;
        recordBlit(self, op);
    }
    ((CopyBufTexIMP)bgOriginal(self, sel))(self, sel, src, srcOff, bpr, bpi, size, dst, slice, level, origin);
}

static void bgCopyBufTexOpt(id self, SEL sel, id<MTLBuffer> src, NSUInteger srcOff, NSUInteger bpr, NSUInteger bpi, MTLSize size,
                            id<MTLTexture> dst, NSUInteger slice, NSUInteger level, MTLOrigin origin, MTLBlitOption options) {
    if (src && dst) {
        AKBGBlitOp *op = [AKBGBlitOp new];
        op->kind = AKBGBlitBufferToTexture;
        op->srcBuffer = src; op->srcOffset = srcOff;
        op->bytesPerRow = bpr; op->bytesPerImage = bpi; op->extent = size;
        op->dstTexture = dst; op->dstSlice = slice; op->dstLevel = level; op->dstOrigin = origin;
        op->options = options; op->hasOptions = YES;
        recordBlit(self, op);
    }
    ((CopyBufTexOptIMP)bgOriginal(self, sel))(self, sel, src, srcOff, bpr, bpi, size, dst, slice, level, origin, options);
}

static void bgCopyTexReg(id self, SEL sel, id<MTLTexture> src, NSUInteger srcSlice, NSUInteger srcLevel, MTLOrigin srcOrigin, MTLSize size,
                         id<MTLTexture> dst, NSUInteger dstSlice, NSUInteger dstLevel, MTLOrigin dstOrigin) {
    if (src && dst) {
        AKBGBlitOp *op = [AKBGBlitOp new];
        op->kind = AKBGBlitTextureToTextureRegion;
        op->srcTexture = src; op->srcSlice = srcSlice; op->srcLevel = srcLevel; op->srcOrigin = srcOrigin; op->extent = size;
        op->dstTexture = dst; op->dstSlice = dstSlice; op->dstLevel = dstLevel; op->dstOrigin = dstOrigin;
        recordBlit(self, op);
    }
    ((CopyTexRegIMP)bgOriginal(self, sel))(self, sel, src, srcSlice, srcLevel, srcOrigin, size, dst, dstSlice, dstLevel, dstOrigin);
}

static void bgCopyTexSlices(id self, SEL sel, id<MTLTexture> src, NSUInteger srcSlice, NSUInteger srcLevel,
                            id<MTLTexture> dst, NSUInteger dstSlice, NSUInteger dstLevel, NSUInteger slices, NSUInteger levels) {
    if (src && dst) {
        AKBGBlitOp *op = [AKBGBlitOp new];
        op->kind = AKBGBlitTextureToTextureSlices;
        op->srcTexture = src; op->srcSlice = srcSlice; op->srcLevel = srcLevel;
        op->dstTexture = dst; op->dstSlice = dstSlice; op->dstLevel = dstLevel;
        op->sliceCount = slices; op->levelCount = levels;
        recordBlit(self, op);
    }
    ((CopyTexSlicesIMP)bgOriginal(self, sel))(self, sel, src, srcSlice, srcLevel, dst, dstSlice, dstLevel, slices, levels);
}

static void bgCopyTexFull(id self, SEL sel, id<MTLTexture> src, id<MTLTexture> dst) {
    if (src && dst) {
        AKBGBlitOp *op = [AKBGBlitOp new];
        op->kind = AKBGBlitTextureToTextureFull;
        op->srcTexture = src; op->dstTexture = dst;
        recordBlit(self, op);
    }
    ((CopyTexFullIMP)bgOriginal(self, sel))(self, sel, src, dst);
}

static void bgFillBuf(id self, SEL sel, id<MTLBuffer> dst, NSRange range, uint8_t value) {
    if (dst && range.length) {
        AKBGBlitOp *op = [AKBGBlitOp new];
        op->kind = AKBGBlitFillBuffer;
        op->dstBuffer = dst; op->dstOffset = range.location; op->size = range.length;
        op->fillValue = value;
        recordBlit(self, op);
    }
    ((FillBufIMP)bgOriginal(self, sel))(self, sel, dst, range, value);
}

static void bgGenMip(id self, SEL sel, id<MTLTexture> dst) {
    if (dst) {
        AKBGBlitOp *op = [AKBGBlitOp new];
        op->kind = AKBGBlitGenerateMipmaps;
        op->dstTexture = dst;
        recordBlit(self, op);
    }
    ((GenMipIMP)bgOriginal(self, sel))(self, sel, dst);
}

static void hookBlitEncoderClass(Class cls) {
    bgHook(cls, @selector(copyFromBuffer:sourceOffset:toBuffer:destinationOffset:size:), (IMP)bgCopyBufBuf);
    bgHook(cls, @selector(copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:), (IMP)bgCopyBufTex);
    bgHook(cls, @selector(copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:options:), (IMP)bgCopyBufTexOpt);
    bgHook(cls, @selector(copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:), (IMP)bgCopyTexReg);
    bgHook(cls, @selector(copyFromTexture:sourceSlice:sourceLevel:toTexture:destinationSlice:destinationLevel:sliceCount:levelCount:), (IMP)bgCopyTexSlices);
    bgHook(cls, @selector(copyFromTexture:toTexture:), (IMP)bgCopyTexFull);
    bgHook(cls, @selector(fillBuffer:range:value:), (IMP)bgFillBuf);
    bgHook(cls, @selector(generateMipmapsForTexture:), (IMP)bgGenMip);
}

// --- Drawable and CAMetalLayer hooks ----------------------------------------------------------

typedef void (^AKBGPresentedHandler)(id);
typedef void (*AddPresentedIMP)(id, SEL, AKBGPresentedHandler);
typedef id<CAMetalDrawable> (*NextDrawableIMP)(id, SEL);

static void bgAddPresentedHandler(id self, SEL sel, AKBGPresentedHandler block) {
    if (block) {
        AKBGPresentedHandler copy = [block copy];
        @synchronized (self) {
            NSMutableArray *list = objc_getAssociatedObject(self, &drawableHandlersKey);
            if (!list) {
                list = [NSMutableArray new];
                objc_setAssociatedObject(self, &drawableHandlersKey, list, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            [list addObject:copy];
        }
    }
    ((AddPresentedIMP)bgOriginal(self, sel))(self, sel, block);
}

static NSArray<AKBGPresentedHandler> *takeDrawableHandlers(id drawable) {
    if (!drawable) return nil;
    @synchronized (drawable) {
        NSMutableArray *list = objc_getAssociatedObject(drawable, &drawableHandlersKey);
        if (!list.count) return nil;
        NSArray *copy = [list copy];
        [list removeAllObjects];
        return copy;
    }
}

static id<CAMetalDrawable> bgNextDrawable(id layer, SEL sel) {
    if (AKMetalIsBackgrounded()) return nil;
    id<CAMetalDrawable> drawable = ((NextDrawableIMP)bgOriginal(layer, sel))(layer, sel);
    if (drawable) {
        SEL addPresented = sel_registerName("addPresentedHandler:");
        if ([(id)drawable respondsToSelector:addPresented]) {
            bgHook(object_getClass(drawable), addPresented, (IMP)bgAddPresentedHandler);
        }
    }
    return drawable;
}

// --- Command buffer hooks ---------------------------------------------------------------------

typedef id (*BlitEncDescIMP)(id, SEL, id);
typedef void (*PresentIMP)(id, SEL, id<MTLDrawable>);
typedef void (*PresentIntervalIMP)(id, SEL, id<MTLDrawable>, CFTimeInterval);
typedef void (*WaitIMP)(id, SEL);
typedef MTLCommandBufferStatus (*StatusIMP)(id, SEL);

static id bgBlitEncoder(id cmd, SEL sel) {
    id encoder = ((BlitEncIMP)bgOriginal(cmd, sel))(cmd, sel);
    if (encoder) {
        hookBlitEncoderClass(object_getClass(encoder));
        AKBGEncoderOwner *owner = [AKBGEncoderOwner new];
        owner.commandBuffer = cmd;
        objc_setAssociatedObject(encoder, &encoderOwnerKey, owner, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return encoder;
}

static id bgBlitEncoderWithDescriptor(id cmd, SEL sel, id descriptor) {
    id encoder = ((BlitEncDescIMP)bgOriginal(cmd, sel))(cmd, sel, descriptor);
    if (encoder) {
        hookBlitEncoderClass(object_getClass(encoder));
        AKBGEncoderOwner *owner = [AKBGEncoderOwner new];
        owner.commandBuffer = cmd;
        objc_setAssociatedObject(encoder, &encoderOwnerKey, owner, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return encoder;
}

static void bgAddCompletedHandler(id cmd, SEL sel, MTLCommandBufferHandler block) {
    if (block) {
        AKBGCommandState *state = commandState(cmd, YES);
        MTLCommandBufferHandler copy = [block copy];
        @synchronized (state) {
            if (!state.completedHandlers) state.completedHandlers = [NSMutableArray new];
            [state.completedHandlers addObject:copy];
        }
    }
    ((AddCompletedIMP)bgOriginal(cmd, sel))(cmd, sel, block);
}

static void recordPresentedDrawable(id cmd, id<MTLDrawable> drawable) {
    if (!drawable) return;
    AKBGCommandState *state = commandState(cmd, YES);
    @synchronized (state) { state.presentedDrawable = drawable; }
}

static void bgPresent(id cmd, SEL sel, id<MTLDrawable> drawable) {
    recordPresentedDrawable(cmd, drawable);
    if (AKMetalIsBackgrounded()) return;
    ((PresentIMP)bgOriginal(cmd, sel))(cmd, sel, drawable);
}

static void bgPresentAt(id cmd, SEL sel, id<MTLDrawable> drawable, CFTimeInterval time) {
    recordPresentedDrawable(cmd, drawable);
    if (AKMetalIsBackgrounded()) return;
    ((PresentIntervalIMP)bgOriginal(cmd, sel))(cmd, sel, drawable, time);
}

static void bgPresentAfter(id cmd, SEL sel, id<MTLDrawable> drawable, CFTimeInterval duration) {
    recordPresentedDrawable(cmd, drawable);
    if (AKMetalIsBackgrounded()) return;
    ((PresentIntervalIMP)bgOriginal(cmd, sel))(cmd, sel, drawable, duration);
}

static void bgWaitUntilCompleted(id cmd, SEL sel) {
    AKBGCommandState *state = commandState(cmd, NO);
    if (state.suppressed) {
        if (state.syntheticDone) dispatch_group_wait(state.syntheticDone, DISPATCH_TIME_FOREVER);
        return;
    }
    ((WaitIMP)bgOriginal(cmd, sel))(cmd, sel);
}

static void bgWaitUntilScheduled(id cmd, SEL sel) {
    AKBGCommandState *state = commandState(cmd, NO);
    if (state.suppressed) return;
    ((WaitIMP)bgOriginal(cmd, sel))(cmd, sel);
}

static MTLCommandBufferStatus bgStatus(id cmd, SEL sel) {
    AKBGCommandState *state = commandState(cmd, NO);
    if (state.suppressed) return MTLCommandBufferStatusCompleted;
    return ((StatusIMP)bgOriginal(cmd, sel))(cmd, sel);
}

static void bgCommit(id<MTLCommandBuffer> cmd, SEL sel) {
    AKBGCommandState *state = commandState(cmd, NO);
    NSArray<AKBGBlitOp *> *blits = nil;
    NSArray<MTLCommandBufferHandler> *completed = nil;
    id<MTLDrawable> drawable = nil;
    if (state) {
        @synchronized (state) {
            if (state.blits.count) { blits = [state.blits copy]; [state.blits removeAllObjects]; }
            if (state.completedHandlers.count) { completed = [state.completedHandlers copy]; [state.completedHandlers removeAllObjects]; }
            drawable = state.presentedDrawable;
            state.presentedDrawable = nil;
        }
    }

    if (AKMetalIsBackgrounded()) {
        // Never submit GPU work while in the background. Preserve all blits and fire the
        // guest's completion and presented handlers so its frame semaphores keep moving.
        atomic_fetch_add(&bgSuppressedCommits, 1);
        handleBackgroundBlits(blits);
        NSArray<AKBGPresentedHandler> *presented = takeDrawableHandlers(drawable);
        AKBGCommandState *suppressedState = commandState(cmd, YES);
        dispatch_group_t doneGroup = dispatch_group_create();
        suppressedState.syntheticDone = doneGroup;
        suppressedState.suppressed = YES;
        dispatch_group_enter(doneGroup);
        dispatch_async(completionQueue, ^{
            @autoreleasepool {
                for (MTLCommandBufferHandler h in completed) h(cmd);
                for (AKBGPresentedHandler h in presented) h(drawable);
            }
            dispatch_group_leave(doneGroup);
        });
        return;
    }

    // If the app is resigning active (approaching background), snapshot blit sources now
    // so a transition-boundary refusal still has immutable bytes if the guest reuses buffers.
    BOOL transitioning = atomic_load_explicit(&bgInactive, memory_order_acquire);
    if (transitioning && blits.count) {
        for (AKBGBlitOp *op in blits) [op snapshotSource];
    }

    [commitLock lock];
    if (AKMetalIsBackgrounded()) {
        // Entered background while waiting for commitLock: switch to background handling.
        [commitLock unlock];
        atomic_fetch_add(&bgSuppressedCommits, 1);
        handleBackgroundBlits(blits);
        NSArray<AKBGPresentedHandler> *presented = takeDrawableHandlers(drawable);
        AKBGCommandState *suppressedState = commandState(cmd, YES);
        dispatch_group_t doneGroup = dispatch_group_create();
        suppressedState.syntheticDone = doneGroup;
        suppressedState.suppressed = YES;
        dispatch_group_enter(doneGroup);
        dispatch_async(completionQueue, ^{
            @autoreleasepool {
                for (MTLCommandBufferHandler h in completed) h(cmd);
                for (AKBGPresentedHandler h in presented) h(drawable);
            }
            dispatch_group_leave(doneGroup);
        });
        return;
    }
    // Foreground path: flush any deferred background blits strictly before this commit.
    // Clear stored drawable handlers since real Metal will invoke them when presented.
    (void)takeDrawableHandlers(drawable);
    flushPendingBlitsLocked();

    BOOL simulateRefusal = atomic_load_explicit(&bgSimulateRefusal, memory_order_acquire);
    if (simulateRefusal) {
        // Host test hook: simulate a command buffer refused at the background boundary.
        [commitLock unlock];
        atomic_fetch_add(&bgRecoveredCommits, 1);
        if (blits.count) {
            for (AKBGBlitOp *op in blits) [op snapshotSource];
            [stateLock lock];
            pruneAndEnqueueLocked(blits, NO);
            [stateLock unlock];
        }
        AKBGCommandState *suppressedState = commandState(cmd, YES);
        dispatch_group_t doneGroup = dispatch_group_create();
        suppressedState.syntheticDone = doneGroup;
        suppressedState.suppressed = YES;
        dispatch_group_enter(doneGroup);
        dispatch_async(completionQueue, ^{
            @autoreleasepool {
                for (MTLCommandBufferHandler h in completed) h(cmd);
            }
            dispatch_group_leave(doneGroup);
        });
        return;
    }

    [stateLock lock];
    [inFlight addObject:cmd];
    [stateLock unlock];

    AddCompletedIMP addDone = (AddCompletedIMP)bgOriginal(cmd, @selector(addCompletedHandler:));
    MTLCommandBufferHandler tracker = ^(id<MTLCommandBuffer> done) {
        [stateLock lock];
        [inFlight removeObject:done];
        [stateLock unlock];
        if (blits.count && isBackgroundRefusal(done)) {
            atomic_fetch_add(&bgRecoveredCommits, 1);
            for (AKBGBlitOp *op in blits) [op snapshotSource];
            [stateLock lock];
            pruneAndEnqueueLocked(blits, NO);
            [stateLock unlock];
            AKLog(@"Metal: background-refused command buffer caught; queued %lu blit op(s) for foreground",
                  (unsigned long)blits.count);
        }
    };
    if (addDone) addDone(cmd, @selector(addCompletedHandler:), tracker);
    else [cmd addCompletedHandler:tracker];

    ((CommitIMP)bgOriginal(cmd, sel))(cmd, sel);
    [commitLock unlock];
}

static void hookCommandBufferClass(Class cls) {
    bgHook(cls, @selector(blitCommandEncoder), (IMP)bgBlitEncoder);
    bgHook(cls, @selector(blitCommandEncoderWithDescriptor:), (IMP)bgBlitEncoderWithDescriptor);
    bgHook(cls, @selector(addCompletedHandler:), (IMP)bgAddCompletedHandler);
    bgHook(cls, @selector(presentDrawable:), (IMP)bgPresent);
    bgHook(cls, @selector(presentDrawable:atTime:), (IMP)bgPresentAt);
    bgHook(cls, @selector(presentDrawable:afterMinimumDuration:), (IMP)bgPresentAfter);
    bgHook(cls, @selector(commit), (IMP)bgCommit);
    bgHook(cls, @selector(waitUntilCompleted), (IMP)bgWaitUntilCompleted);
    bgHook(cls, @selector(waitUntilScheduled), (IMP)bgWaitUntilScheduled);
    bgHook(cls, @selector(status), (IMP)bgStatus);
}

// --- Lifecycle transitions --------------------------------------------------------------------

static void enterBackground(void) {
    BOOL already = atomic_exchange_explicit(&bgActive, true, memory_order_acq_rel);
    atomic_store_explicit(&bgInactive, true, memory_order_release);
    if (already) return;
    // Drain in-flight foreground command buffers outside stateLock before returning to UIKit.
    [stateLock lock];
    NSArray<id<MTLCommandBuffer>> *waiting = inFlight.allObjects;
    [stateLock unlock];
    for (id<MTLCommandBuffer> cmd in waiting) {
        WaitIMP realWait = (WaitIMP)bgOriginal(cmd, @selector(waitUntilCompleted));
        if (realWait) realWait(cmd, @selector(waitUntilCompleted));
        else [cmd waitUntilCompleted];
    }
    AKLog(@"Metal: entered background (drained %lu in-flight command buffer(s))", (unsigned long)waiting.count);
}

static void enterForeground(void) {
    BOOL wasBackground = atomic_exchange_explicit(&bgActive, false, memory_order_acq_rel);
    [commitLock lock];
    flushPendingBlitsLocked();
    [commitLock unlock];
    if (wasBackground) {
        AKLog(@"Metal: returned to foreground (suppressed=%llu replayed=%llu cpu_blits=%llu recovered=%llu)",
              (unsigned long long)atomic_load(&bgSuppressedCommits),
              (unsigned long long)atomic_load(&bgReplayedBlits),
              (unsigned long long)atomic_load(&bgDirectCpuBlits),
              (unsigned long long)atomic_load(&bgRecoveredCommits));
    }
}

void AKInstallBackgroundMetalGuard(id<MTLDevice> device);
void AKInstallBackgroundMetalGuard(id<MTLDevice> device) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!device) return;
        initGlobals();
        bgHook(CAMetalLayer.class, @selector(nextDrawable), (IMP)bgNextDrawable);
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLCommandBuffer> retaining = [queue commandBuffer];
        id<MTLCommandBuffer> unretaining = [queue commandBufferWithUnretainedReferences];
        for (id<MTLCommandBuffer> cmd in @[(id)retaining ?: NSNull.null, (id)unretaining ?: NSNull.null]) {
            if ((id)cmd == NSNull.null) continue;
            hookCommandBufferClass(object_getClass(cmd));
            id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
            if (blit) {
                hookBlitEncoderClass(object_getClass(blit));
                [blit endEncoding];
            }
        }
#if TARGET_OS_IPHONE
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
            (void)n;
            atomic_store_explicit(&bgInactive, true, memory_order_release);
        }];
        [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
            (void)n;
            atomic_store_explicit(&bgInactive, false, memory_order_release);
            enterForeground();
        }];
        [center addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
            (void)n;
            enterBackground();
        }];
        [center addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
            (void)n;
            enterForeground();
        }];
        [center addObserverForName:UISceneDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
            (void)n;
            enterBackground();
        }];
        [center addObserverForName:UISceneWillEnterForegroundNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
            (void)n;
            enterForeground();
        }];
#endif
        AKLog(@"Metal: background guard installed");
    });
}

// --- Test hooks (used by host tests/background_metal_test.m) ----------------------------------

void AKMetalSetBackgroundedForTest(BOOL backgrounded) {
    initGlobals();
    if (backgrounded) enterBackground();
    else {
        atomic_store_explicit(&bgInactive, false, memory_order_release);
        enterForeground();
    }
}

void AKMetalSetInactiveForTest(BOOL inactive) {
    initGlobals();
    atomic_store_explicit(&bgInactive, inactive ? true : false, memory_order_release);
}

void AKMetalSimulateRefusedCommitForTest(BOOL refuse) {
    initGlobals();
    atomic_store_explicit(&bgSimulateRefusal, refuse ? true : false, memory_order_release);
}

NSUInteger AKMetalPendingBlitCountForTest(void) {
    initGlobals();
    [stateLock lock];
    NSUInteger count = pendingBlits.count;
    [stateLock unlock];
    return count;
}
