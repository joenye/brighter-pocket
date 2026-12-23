// The build of the game on the device through its updates (pocket/launcher/Pocket/PocketInstalledGame.m): an update put
// in place, the build before kept until the new one has started, and going back to it. On the host and without the
// network, with folders that stand for builds; tests/depot_live.m does the same with Steam's.
//
// usage: installed_game_test WORK_DIR
#import "PocketInstalledGame.h"

static int failures;
static void check(BOOL ok, const char *what) {
    if (!ok) { fprintf(stderr, "installed game: FAILED: %s\n", what); failures++; }
}

static NSString *documents, *updates;
static NSString *inUpdates(NSString *path) { return [updates stringByAppendingPathComponent:path]; }
static void writeFile(NSString *path, NSData *data) {
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
    [data writeToFile:path atomically:YES];
}
static void writeApp(NSString *app, NSString *version) {
    writeFile([app stringByAppendingPathComponent:@"Contents/MacOS/Brighter Shores"], [version dataUsingEncoding:NSUTF8StringEncoding]);
    writeFile([app stringByAppendingPathComponent:@"Contents/Info.plist"],
          [NSPropertyListSerialization dataWithPropertyList:@{@"CFBundleShortVersionString": version} format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL]);
}
// A build as a finished download leaves it.
static void stage(int manifest, NSString *version) {
    NSString *folder = inUpdates([NSString stringWithFormat:@"%d", manifest]);
    writeApp([folder stringByAppendingPathComponent:@"x64arm64/Brighter Shores.app"], version);
    writeFile([folder stringByAppendingPathComponent:@"staged.json"],
          [NSJSONSerialization dataWithJSONObject:@{@"manifest": @(manifest), @"build": @(manifest), @"version": version, @"started": @NO, @"attempts": @0} options:0 error:NULL]);
}
static BOOL exists(NSString *path) { return [NSFileManager.defaultManager fileExistsAtPath:path]; }

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2) { fprintf(stderr, "usage: installed_game_test WORK_DIR\n"); return 2; }
        documents = [@(argv[1]) stringByAppendingPathComponent:@"Documents"];
        updates = [@(argv[1]) stringByAppendingPathComponent:@"Updates"];
        PocketInstalledGame *game = [[PocketInstalledGame alloc] initWithDocuments:documents updates:updates];
        NSError *error = nil;

        check(!game.installed && !game.staged && ![game putStagedInPlace:&error], "nothing on the device, nothing to put in place");
        stage(1, @"1.0");
        check([game putStagedInPlace:&error] && game.installed && game.manifest == 1 && [game.version isEqualToString:@"1.0"], "the first download is the game");
        check(!exists(inUpdates(@"previous")) && !game.staged, "with nothing before it to keep");
        check(![game updateFailedToStart] && ![game updateFailedToStart], "and nothing to go back to");
        [game started];

        stage(2, @"2.0");
        check([game putStagedInPlace:&error] && [game.version isEqualToString:@"2.0"], "an update takes its place");
        check(exists(inUpdates(@"previous/Brighter Shores.app")), "the build before is kept");
        // It never starts, and Steam has a third by then: the first is still the one that worked.
        stage(3, @"3.0");
        check([game putStagedInPlace:&error] && [game.version isEqualToString:@"3.0"], "an update over one that never started");
        check(!exists(inUpdates(@"failed.app")), "the one that never started goes");
        check(![game updateFailedToStart], "its first try is its own");
        check([game updateFailedToStart], "the second offers the build before");
        check([game rollBack] && [game.version isEqualToString:@"1.0"] && game.manifest == 1, "which is the one that worked");
        check(![game updateFailedToStart] && !exists(inUpdates(@"previous")) && !exists(inUpdates(@"failed.app")), "and nothing is left over");

        stage(4, @"4.0");
        check([game putStagedInPlace:&error], "a later update takes its place too");
        NSString *stale = [documents stringByAppendingPathComponent:[NSString stringWithFormat:@"LocalSigning/%@.dylib", [@"" stringByPaddingToLength:64 withString:@"0" startingAtIndex:0]]];
        writeFile(stale, NSData.data);
        [game started];
        check([game.version isEqualToString:@"4.0"] && !exists(inUpdates(@"previous")) && !exists(stale), "once it starts, what the builds before left goes");
        check(![game updateFailedToStart] && ![game updateFailedToStart], "and there is nothing to go back to");
        if (failures) return 1;
        printf("installed game: updates, one over another that never started, and going back all pass\n");
        return 0;
    }
}
