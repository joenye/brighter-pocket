// Host test for pocket/translation/Metal/BackgroundMetal.m on the Mac's real Metal GPU:
// verifies that blit uploads performed while backgrounded (or refused at the background
// boundary) are never lost, survive staging buffer reuse/deallocation, coalesce cleanly,
// prune deallocated destinations, invoke completion handlers without deadlocking, and
// compose cleanly with BCTextures.m.
#import <Metal/Metal.h>
#import <Foundation/Foundation.h>
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern void AKInstallBackgroundMetalGuard(id<MTLDevice> device);
extern void AKInstallBCTextureFallback(id<MTLDevice> device);
extern void AKMetalSetBackgroundedForTest(BOOL backgrounded);
extern void AKMetalSetInactiveForTest(BOOL inactive);
extern void AKMetalSimulateRefusedCommitForTest(BOOL refuse);
extern NSUInteger AKMetalPendingBlitCountForTest(void);

static id<MTLTexture> makePrivateRGBA(id<MTLDevice> device, NSUInteger w, NSUInteger h) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                 width:w height:h mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    d.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> t = [device newTextureWithDescriptor:d];
    assert(t != nil);
    return t;
}

static void readTexture(id<MTLDevice> device, id<MTLCommandQueue> queue, id<MTLTexture> tex, void *out, NSUInteger bpr) {
    NSUInteger size = bpr * tex.height;
    id<MTLBuffer> readback = [device newBufferWithLength:size options:MTLResourceStorageModeShared];
    assert(readback != nil);
    id<MTLCommandBuffer> cmd = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
    [blit copyFromTexture:tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
               sourceSize:MTLSizeMake(tex.width, tex.height, 1)
                 toBuffer:readback destinationOffset:0 destinationBytesPerRow:bpr destinationBytesPerImage:size];
    [blit endEncoding];
    [cmd commit];
    [cmd waitUntilCompleted];
    assert(cmd.status == MTLCommandBufferStatusCompleted);
    memcpy(out, readback.contents, size);
}

int main(void) {
    @autoreleasepool {
        setenv("TOLKARA_BC_FALLBACK", "on", 1);
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) {
            printf("background metal: skipped (no Metal device)\n");
            return 0;
        }
        // Install in the exact order Devices.m uses: BackgroundMetal before BCTextures.
        AKInstallBackgroundMetalGuard(device);
        AKInstallBCTextureFallback(device);
        id<MTLCommandQueue> queue = [device newCommandQueue];
        assert(queue != nil);

        // 1. Background upload to a Private texture survives staging buffer overwrite/free
        //    and replays before the first foreground command buffer reads the texture.
        enum { W = 16, H = 16, BPR = W * 4, BYTES = BPR * H };
        id<MTLTexture> privTex = makePrivateRGBA(device, W, H);
        uint8_t expected[BYTES];
        for (NSUInteger i = 0; i < BYTES; i++) expected[i] = (uint8_t)((i * 37 + 13) & 0xff);

        AKMetalSetBackgroundedForTest(YES);
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        {
            id<MTLBuffer> staging = [device newBufferWithBytes:expected length:BYTES options:MTLResourceStorageModeShared];
            id<MTLCommandBuffer> cmd = [queue commandBuffer];
            id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
            [blit copyFromBuffer:staging sourceOffset:0 sourceBytesPerRow:BPR sourceBytesPerImage:BYTES
                      sourceSize:MTLSizeMake(W, H, 1) toTexture:privTex destinationSlice:0 destinationLevel:0
               destinationOrigin:MTLOriginMake(0, 0, 0) options:MTLBlitOptionNone];
            [blit endEncoding];
            [cmd addCompletedHandler:^(id<MTLCommandBuffer> done) {
                (void)done;
                dispatch_semaphore_signal(sem);
            }];
            [cmd commit];
            [cmd waitUntilCompleted];
            assert(cmd.status == MTLCommandBufferStatusCompleted);
            // Overwrite staging immediately after commit, simulating guest buffer reuse.
            memset(staging.contents, 0xEE, BYTES);
        }
        assert(dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0);
        assert(AKMetalPendingBlitCountForTest() == 1);

        AKMetalSetBackgroundedForTest(NO);
        assert(AKMetalPendingBlitCountForTest() == 0);
        uint8_t actual[BYTES];
        memset(actual, 0, BYTES);
        readTexture(device, queue, privTex, actual, BPR);
        assert(memcmp(actual, expected, BYTES) == 0);

        // 2. Background Shared->Shared buffer copies (including chained A->B then B->C)
        //    execute coherently even when A and B are overwritten right after commit.
        AKMetalSetBackgroundedForTest(YES);
        id<MTLBuffer> bufA = [device newBufferWithLength:256 options:MTLResourceStorageModeShared];
        id<MTLBuffer> bufB = [device newBufferWithLength:256 options:MTLResourceStorageModeShared];
        id<MTLBuffer> bufC = [device newBufferWithLength:256 options:MTLResourceStorageModeShared];
        uint8_t pattern[256];
        for (int i = 0; i < 256; i++) pattern[i] = (uint8_t)(i ^ 0x5A);
        memcpy(bufA.contents, pattern, 256);
        memset(bufB.contents, 0, 256);
        memset(bufC.contents, 0, 256);

        {
            id<MTLCommandBuffer> cmd1 = [queue commandBuffer];
            id<MTLBlitCommandEncoder> blit1 = [cmd1 blitCommandEncoder];
            [blit1 copyFromBuffer:bufA sourceOffset:0 toBuffer:bufB destinationOffset:0 size:256];
            [blit1 endEncoding];
            [cmd1 commit];
            [cmd1 waitUntilCompleted];
            memset(bufA.contents, 0x11, 256);
        }
        {
            id<MTLCommandBuffer> cmd2 = [queue commandBuffer];
            id<MTLBlitCommandEncoder> blit2 = [cmd2 blitCommandEncoder];
            [blit2 copyFromBuffer:bufB sourceOffset:0 toBuffer:bufC destinationOffset:0 size:256];
            [blit2 endEncoding];
            [cmd2 commit];
            [cmd2 waitUntilCompleted];
            memset(bufB.contents, 0x22, 256);
        }
        assert(memcmp(bufC.contents, pattern, 256) == 0);

        // 3. Background Shared->Private buffer copy + Private fillBuffer replay on foreground.
        id<MTLBuffer> privBuf = [device newBufferWithLength:128 options:MTLResourceStorageModePrivate];
        {
            id<MTLBuffer> src = [device newBufferWithBytes:pattern length:64 options:MTLResourceStorageModeShared];
            id<MTLCommandBuffer> cmd = [queue commandBuffer];
            id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
            [blit copyFromBuffer:src sourceOffset:0 toBuffer:privBuf destinationOffset:0 size:64];
            [blit fillBuffer:privBuf range:NSMakeRange(64, 64) value:0x7C];
            [blit endEncoding];
            [cmd commit];
            [cmd waitUntilCompleted];
            memset(src.contents, 0x99, 64);
        }
        AKMetalSetBackgroundedForTest(NO);
        {
            id<MTLBuffer> rb = [device newBufferWithLength:128 options:MTLResourceStorageModeShared];
            id<MTLCommandBuffer> cmd = [queue commandBuffer];
            id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
            [blit copyFromBuffer:privBuf sourceOffset:0 toBuffer:rb destinationOffset:0 size:128];
            [blit endEncoding];
            [cmd commit];
            [cmd waitUntilCompleted];
            assert(memcmp(rb.contents, pattern, 64) == 0);
            for (int i = 64; i < 128; i++) assert(((const uint8_t *)rb.contents)[i] == 0x7C);
        }

        // 4. Coalescing repeated overwrites to the same texture region + weak-destination pruning.
        AKMetalSetBackgroundedForTest(YES);
        @autoreleasepool {
            id<MTLTexture> transient = makePrivateRGBA(device, W, H);
            id<MTLBuffer> staging = [device newBufferWithBytes:expected length:BYTES options:MTLResourceStorageModeShared];
            id<MTLCommandBuffer> cmd = [queue commandBuffer];
            id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
            [blit copyFromBuffer:staging sourceOffset:0 sourceBytesPerRow:BPR sourceBytesPerImage:BYTES
                      sourceSize:MTLSizeMake(W, H, 1) toTexture:transient destinationSlice:0 destinationLevel:0
               destinationOrigin:MTLOriginMake(0, 0, 0) options:MTLBlitOptionNone];
            [blit endEncoding];
            [cmd commit];
            [cmd waitUntilCompleted];
        }
        for (uint8_t step = 1; step <= 5; step++) {
            uint8_t fill[BYTES];
            memset(fill, step * 17, BYTES);
            id<MTLBuffer> staging = [device newBufferWithBytes:fill length:BYTES options:MTLResourceStorageModeShared];
            id<MTLCommandBuffer> cmd = [queue commandBuffer];
            id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
            [blit copyFromBuffer:staging sourceOffset:0 sourceBytesPerRow:BPR sourceBytesPerImage:BYTES
                      sourceSize:MTLSizeMake(W, H, 1) toTexture:privTex destinationSlice:0 destinationLevel:0
               destinationOrigin:MTLOriginMake(0, 0, 0) options:MTLBlitOptionNone];
            [blit endEncoding];
            [cmd commit];
            [cmd waitUntilCompleted];
        }
        // Only the one coalesced upload for privTex should remain (transient was pruned).
        assert(AKMetalPendingBlitCountForTest() == 1);
        AKMetalSetBackgroundedForTest(NO);
        readTexture(device, queue, privTex, actual, BPR);
        for (NSUInteger i = 0; i < BYTES; i++) assert(actual[i] == 5 * 17);

        // 5. Transition-boundary refusal recovery: a commit refused right as the app resigns active
        //    is caught and replayed on foreground without losing the upload.
        uint8_t boundary[BYTES];
        for (NSUInteger i = 0; i < BYTES; i++) boundary[i] = (uint8_t)((i * 19 + 7) & 0xff);
        AKMetalSetInactiveForTest(YES);
        AKMetalSimulateRefusedCommitForTest(YES);
        {
            id<MTLBuffer> staging = [device newBufferWithBytes:boundary length:BYTES options:MTLResourceStorageModeShared];
            id<MTLCommandBuffer> cmd = [queue commandBuffer];
            id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
            [blit copyFromBuffer:staging sourceOffset:0 sourceBytesPerRow:BPR sourceBytesPerImage:BYTES
                      sourceSize:MTLSizeMake(W, H, 1) toTexture:privTex destinationSlice:0 destinationLevel:0
               destinationOrigin:MTLOriginMake(0, 0, 0) options:MTLBlitOptionNone];
            [blit endEncoding];
            [cmd commit];
            [cmd waitUntilCompleted];
            memset(staging.contents, 0xCC, BYTES);
        }
        AKMetalSimulateRefusedCommitForTest(NO);
        assert(AKMetalPendingBlitCountForTest() == 1);
        AKMetalSetBackgroundedForTest(NO);
        readTexture(device, queue, privTex, actual, BPR);
        assert(memcmp(actual, boundary, BYTES) == 0);

        // 6. Interop with BCTextures.m: BC1 upload in background is decoded before snapshot
        //    and replayed directly without double decoding.
        MTLTextureDescriptor *bcDesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBC1_RGBA
                                                                                          width:4 height:4 mipmapped:NO];
        bcDesc.storageMode = MTLStorageModePrivate;
        bcDesc.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> bcTex = [device newTextureWithDescriptor:bcDesc];
        assert(bcTex != nil);
        // Solid red BC1 block: c0=0xF800 (pure red in RGB565), c1=0x0000, all indices=0.
        uint8_t bc1Block[8] = { 0x00, 0xF8, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
        AKMetalSetBackgroundedForTest(YES);
        {
            id<MTLBuffer> staging = [device newBufferWithBytes:bc1Block length:8 options:MTLResourceStorageModeShared];
            id<MTLCommandBuffer> cmd = [queue commandBuffer];
            id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
            [blit copyFromBuffer:staging sourceOffset:0 sourceBytesPerRow:8 sourceBytesPerImage:8
                      sourceSize:MTLSizeMake(4, 4, 1) toTexture:bcTex destinationSlice:0 destinationLevel:0
               destinationOrigin:MTLOriginMake(0, 0, 0) options:MTLBlitOptionNone];
            [blit endEncoding];
            [cmd commit];
            [cmd waitUntilCompleted];
            memset(staging.contents, 0, 8);
        }
        AKMetalSetBackgroundedForTest(NO);
        // Sample bcTex with a tiny compute kernel (BCTextures.m drops copyFromTexture:toBuffer:
        // on converted BC textures because there is no BC encoder, so sampling tests real GPU reads).
        NSString *src =
            @"#include <metal_stdlib>\n"
            @"using namespace metal;\n"
            @"kernel void sampleTex(texture2d<float, access::read> tex [[texture(0)]],\n"
            @"                      device uchar4 *out [[buffer(0)]],\n"
            @"                      uint2 gid [[thread_position_in_grid]]) {\n"
            @"    float4 c = tex.read(gid);\n"
            @"    out[gid.y * 4 + gid.x] = uchar4(round(c * 255.0));\n"
            @"}\n";
        NSError *err = nil;
        id<MTLLibrary> lib = [device newLibraryWithSource:src options:nil error:&err];
        assert(lib != nil && err == nil);
        id<MTLFunction> fn = [lib newFunctionWithName:@"sampleTex"];
        id<MTLComputePipelineState> pso = [device newComputePipelineStateWithFunction:fn error:&err];
        assert(pso != nil && err == nil);
        id<MTLBuffer> sampleOut = [device newBufferWithLength:4 * 4 * 4 options:MTLResourceStorageModeShared];
        memset(sampleOut.contents, 0, 4 * 4 * 4);
        {
            id<MTLCommandBuffer> cmd = [queue commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
            [enc setComputePipelineState:pso];
            [enc setTexture:bcTex atIndex:0];
            [enc setBuffer:sampleOut offset:0 atIndex:0];
            [enc dispatchThreads:MTLSizeMake(4, 4, 1) threadsPerThreadgroup:MTLSizeMake(4, 4, 1)];
            [enc endEncoding];
            [cmd commit];
            [cmd waitUntilCompleted];
            assert(cmd.status == MTLCommandBufferStatusCompleted);
        }
        const uint8_t *bcOut = sampleOut.contents;
        for (int p = 0; p < 16; p++) {
            assert(bcOut[p * 4 + 0] == 255);
            assert(bcOut[p * 4 + 1] == 0);
            assert(bcOut[p * 4 + 2] == 0);
            assert(bcOut[p * 4 + 3] == 255);
        }

        printf("background metal: all 6 checks passed\n");
    }
    return 0;
}
