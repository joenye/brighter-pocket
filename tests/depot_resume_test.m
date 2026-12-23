// The app's game download (pocket/launcher/Pocket/PocketDepot.m) after one that was cut short: what
// came is kept and checked, and only the rest is fetched. On the host and without the network: here
// the rest comes from an existing build, as an update takes it.
//
// usage: depot_resume_test WORK_DIR
#include "PocketDepot.m"

enum { ChunkSize = 1 << 16, Chunks = 4 };

static int check(BOOL ok, const char *what) {
    if (!ok) fprintf(stderr, "depot resume: FAILED: %s\n", what);
    return ok ? 0 : 1;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2) { fprintf(stderr, "usage: depot_resume_test WORK_DIR\n"); return 2; }
        NSFileManager *files = NSFileManager.defaultManager;
        NSString *work = @(argv[1]), *staging = [work stringByAppendingPathComponent:@"staging"], *existing = [work stringByAppendingPathComponent:@"existing"];
        for (NSString *folder in @[staging, existing]) [files createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
        NSMutableData *whole = [NSMutableData dataWithLength:Chunks * ChunkSize];
        uint8_t *bytes = whole.mutableBytes;
        for (size_t i = 0; i < whole.length; i++) bytes[i] = (uint8_t)(i * 31 + i / ChunkSize + 1);
        NSMutableArray *chunks = [NSMutableArray array];
        for (int i = 0; i < Chunks; i++) {
            DepotChunk *chunk = [DepotChunk new];
            chunk.offset = (uint64_t)i * ChunkSize;
            chunk.size = ChunkSize;
            chunk.sha = PocketSHA1(bytes + i * ChunkSize, ChunkSize);
            [chunks addObject:chunk];
        }
        DepotFile *file = [DepotFile new];
        file.path = @"game.bin";
        file.size = whole.length;
        file.sha = PocketSHA1(bytes, whole.length);
        file.chunks = chunks;
        NSString *target = [staging stringByAppendingPathComponent:file.path], *partial = [target stringByAppendingString:@".part"];

        // The attempt before: the first chunk whole, the second torn, the others not written. The existing build
        // has every chunk but the first, so the first can only come from what was kept.
        NSMutableData *begun = [NSMutableData dataWithLength:whole.length];
        memcpy(begun.mutableBytes, bytes, ChunkSize + ChunkSize / 2);
        [begun writeToFile:partial atomically:NO];
        NSMutableData *older = [whole mutableCopy];
        memset(older.mutableBytes, 0, ChunkSize);
        [older writeToFile:[existing stringByAppendingPathComponent:file.path] atomically:NO];

        PocketSteamClient *nobody = nil;   // nothing here asks Steam
        PocketDepot *depot = [[PocketDepot alloc] initWithClient:nobody appID:1 depotID:1];
        __block int64_t advanced = 0;
        NSError *error = nil;
        int failures = check([depot writeFile:file staging:staging existing:existing advance:^(int64_t size) { advanced += size; }
                                    cancelled:nil error:&error], "a download that was cut short does not go on");
        failures += check([[NSData dataWithContentsOfFile:target] isEqualToData:whole] && ![files fileExistsAtPath:partial], "the file is not whole");
        failures += check(advanced == (int64_t)whole.length, "the progress does not add up");

        // Stopped at once: what was there stays for the next time.
        [files removeItemAtPath:target error:NULL];
        [begun writeToFile:partial atomically:NO];
        error = nil;
        failures += check(![depot writeFile:file staging:staging existing:nil advance:^(__unused int64_t size) {}
                                  cancelled:^BOOL { return YES; } error:&error] && error.code == PocketDepotErrorCancelled &&
                          [[NSData dataWithContentsOfFile:partial] isEqualToData:begun], "what came before a stop is not kept");

        // Another size is another build's: begun again.
        [[NSData dataWithBytes:bytes length:ChunkSize] writeToFile:partial atomically:NO];
        [whole writeToFile:[existing stringByAppendingPathComponent:file.path] atomically:NO];
        failures += check([depot writeFile:file staging:staging existing:existing advance:^(__unused int64_t size) {} cancelled:nil error:&error] &&
                          [[NSData dataWithContentsOfFile:target] isEqualToData:whole], "a part of another size is gone on from");
        if (failures) return 1;
        printf("depot resume: what came is checked and kept, and the rest is fetched\n");
        return 0;
    }
}
