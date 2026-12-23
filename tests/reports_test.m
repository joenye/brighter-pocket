// What a report leaves out, when Pocket says it closed unexpectedly, and the words for a failed start
// (pocket/launcher/Pocket/PocketReportText.m), on the Mac.
#import "PocketReportText.h"

static int failures;
#define CHECK(x) do { if (!(x)) { failures++; fprintf(stderr, "reports_test.m:%d: %s\n", __LINE__, #x); } } while (0)

static NSString *Clean(NSString *text) { return PocketReportClean(text, @[@"quick.fox1234", @"Al", @"Zoë (NPC)"]); }

int main(void) { @autoreleasepool {
    // Private things go, and what helps stays.
    CHECK([Clean(@"[steam] status: Signed in to Steam as Somebody Else.\nnext") isEqualToString:@"[steam] status: Signed in to Steam as [name].\nnext"]);
    CHECK([Clean(@"hello quick.fox1234, and quickXfox1234") isEqualToString:@"hello [name], and quickXfox1234"]);
    CHECK([Clean(@"Zoë (NPC) waved; Al did not") isEqualToString:@"[name] waved; Al did not"]);
    CHECK([Clean(@"id=76561197960287930;") isEqualToString:@"id=[Steam ID];"]);
    CHECK([Clean(@"mail a.b+c@example.co.uk now") isEqualToString:@"mail [email] now"]);
    CHECK([Clean(@"token eyJhbGciOi.eyJzdWIi.c2ln-_x end") isEqualToString:@"token [sign-in] end"]);
    CHECK([Clean([@"" stringByPaddingToLength:5120 withString:@"0fA9" startingAtIndex:0]) isEqualToString:@"[data]"]);
    NSString *sha = [@"" stringByPaddingToLength:64 withString:@"0fa9" startingAtIndex:0];
    CHECK([Clean(sha) isEqualToString:sha]);
    CHECK([Clean(@"at /var/mobile/Containers/Data/Application/2B49765C-27EA-4A31-AB81-B68E91ECA540/Documents/x") isEqualToString:@"at ~/Documents/x"]);
    CHECK([Clean(@"NSCursor[pointer] @2x 750x363 @3x") isEqualToString:@"NSCursor[pointer] @2x 750x363 @3x"]);

    // A crash, and what is not one.
    NSString *quit = @"line\n[native] exit(0) called from Brighter Shores preferred=0x1\n[native] exit observer registered=0 already_notified=0\n";
    CHECK(!PocketReportEndedBadly(nil, YES, nil));                                   // the first time
    CHECK(PocketReportEndedBadly(@"active", YES, @"line\nline\n"));                  // gone in front of the player
    CHECK(PocketReportEndedBadly(@"active", YES, nil));                              // before the game had a log
    CHECK(!PocketReportEndedBadly(@"active", NO, @"line\n"));                        // the device restarted, or Pocket was installed again
    CHECK(!PocketReportEndedBadly(@"away", YES, @"line\n"));                         // swiped away, or ended by iOS in the background
    CHECK(!PocketReportEndedBadly(@"exited", YES, quit));                            // Quit
    CHECK(!PocketReportEndedBadly(@"active", YES, quit));
    CHECK(PocketReportEndedBadly(@"exited", YES, [@"exception: a shader failed\n" stringByAppendingString:quit]));
    CHECK(PocketReportEndedBadly(@"exited", YES, @"[native] exit(1) called from Brighter Shores\n"));
    CHECK(PocketReportEndedBadly(@"active", YES, @"[native] _exit(134) called\n"));
    CHECK(PocketReportEndedBadly(@"away", NO, @"signal=0x000000000000000b\nfault=0x0000000000000000\n"));
    CHECK(PocketReportEndedBadly(@"active", YES, @"[native] abort() called from Brighter Shores\n"));
    CHECK(!PocketReportEndedBadly(@"closed", YES, [@"exception: x\n" stringByAppendingString:quit]));   // Close Pocket
    NSString *old = [@"exception: caught long before\n" stringByAppendingString:[@"" stringByPaddingToLength:200 withString:@"line\n" startingAtIndex:0]];
    CHECK(!PocketReportEndedBadly(@"exited", YES, [old stringByAppendingString:quit]));

    // A long log keeps its start and its end.
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"pocket-reports-test.log"];
    CHECK(!PocketReportLog([path stringByAppendingString:@".none"], 10, 10));
    [@"short é" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    CHECK([PocketReportLog(path, 10, 10) isEqualToString:@"short é"]);
    [[NSString stringWithFormat:@"START%@END", [@"" stringByPaddingToLength:50000 withString:@"é" startingAtIndex:0]] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    NSString *cut = PocketReportLog(path, 100, 100);
    CHECK([cut hasPrefix:@"START"] && [cut hasSuffix:@"END"] && cut.length < 500 && [cut containsString:@"99 KB left out"]);
    [NSFileManager.defaultManager removeItemAtPath:path error:NULL];

    // The launcher's words never reach the player as they are.
    NSString *title = nil, *text = nil;
    text = PocketPlainFailure(@"Pocket needs setting up again. Open Brighter Pocket Companion on your PC and choose Renew Pocket.", @"PC", @"Renew Pocket", &title);
    CHECK([title isEqualToString:@"Pocket needs setting up again"] && [text hasPrefix:@"Open Brighter Pocket Companion"]);
    text = PocketPlainFailure(@"Page Container Needed. Brighter Shores could not be signed on this device: the developer identity on this device has expired: install Pocket again from Brighter Pocket Companion with the device connected.",
                              @"Mac", @"Install Pocket", &title);
    CHECK([title isEqualToString:@"Pocket needs setting up again"] && [text containsString:@"your Mac"] && [text containsString:@"choose Install Pocket"]);
    for (NSString *status in @[@"Native startup stopped. See runtime log.", @"Local signing could not start: no page container\nClose and reopen", @"Execution Mode Unavailable. x",
                               @"Cannot open native runtime log.", @"Steam Cloud sync failed (x:3).", @"JIT Not Enabled. x", @""]) {
        text = PocketPlainFailure(status, @"Mac", @"Install Pocket", &title);
        CHECK(title.length && text.length && ![text containsString:@"runtime"] && ![text containsString:@"container"] && ![text containsString:@"Mode"] && [text hasSuffix:@"."]);
    }
    puts(failures ? "reports: FAILED" : "reports: all checks passed");
    return failures != 0;
} }
