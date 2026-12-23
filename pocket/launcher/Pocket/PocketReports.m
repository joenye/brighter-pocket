#import "PocketReports.h"
#import "PocketReportText.h"
#import "PocketAppUpdates.h"
#import "PocketCompanion.h"
#import "PocketGameUpdates.h"
#import "PocketLoadingView.h"
#import "PocketSteamLaunch.h"
#import "PocketTheme.h"
#include <os/proc.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <unistd.h>

static const NSUInteger LogStart = 200 * 1000, LogEnd = 800 * 1000;   // of each log, at most
static NSDate *started;          // this session, once PocketReportsStart has run
static BOOL endedBadly;          // the session before
static NSMutableString *notes;   // main thread

static NSString *InFolder(NSString *name) {
    static NSString *folder;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        folder = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"Reports"];
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    });
    return [folder stringByAppendingPathComponent:name];
}
// The runtime's log, which each start of the game begins anew (launcher/App/main.m).
static NSString *GameLog(void) { return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/native-guest.log"]; }
static NSDate *Changed(NSString *path) { return [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL].fileModificationDate; }

static void Note(NSString *state) {
    static BOOL closing;
    if (closing) return;
    closing = [state isEqualToString:@"closed"];
    [@{@"state": state, @"started": started, @"bundle": NSBundle.mainBundle.bundlePath} writeToFile:InFolder(@"session.plist") atomically:YES];
}
static void Exited(void) { @autoreleasepool { Note(@"exited"); } }

static NSString *Sysctl(const char *name) {
    char value[128] = "";
    size_t size = sizeof value;
    return sysctlbyname(name, value, &size, NULL, 0) == 0 ? @(value) : @"unknown";
}
static NSString *Megabytes(uint64_t bytes) { return [NSString stringWithFormat:@"%llu MB", bytes / 1000000]; }

void PocketReportsStart(void) {
    // Opened from the Home Screen, there are no arguments.
    BOOL player = NSProcessInfo.processInfo.arguments.count < 2;
#if TARGET_OS_SIMULATOR
    if (NSProcessInfo.processInfo.environment[@"POCKET_REPORTS"].length) player = YES;   // (tools/run_simulator.py --env POCKET_REPORTS=1)
#endif
    if (started || !player) return;
    started = [NSDate date];
    NSFileManager *files = NSFileManager.defaultManager;
    // The session before: its logs under another name, and how it ended.
    NSDictionary *before = [NSDictionary dictionaryWithContentsOfFile:InFolder(@"session.plist")];
    NSDate *beforeStarted = before[@"started"];
    [files removeItemAtPath:InFolder(@"app-before.log") error:NULL];
    [files moveItemAtPath:InFolder(@"app.log") toPath:InFolder(@"app-before.log") error:NULL];
    [files removeItemAtPath:InFolder(@"game-before.log") error:NULL];
    if (!beforeStarted || [Changed(GameLog()) compare:beforeStarted] == NSOrderedDescending)
        [files copyItemAtPath:GameLog() toPath:InFolder(@"game-before.log") error:NULL];
    struct timeval boot = {0};
    size_t size = sizeof boot;
    sysctlbyname("kern.boottime", &boot, &size, NULL, 0);
    BOOL same = beforeStarted.timeIntervalSince1970 > boot.tv_sec && [before[@"bundle"] isEqual:NSBundle.mainBundle.bundlePath];
    endedBadly = PocketReportEndedBadly(before[@"state"], same, PocketReportLog(InFolder(@"game-before.log"), 0, 8000));

    // This one's: what the app says until the game starts, whose log takes it from there. A console keeps it instead.
    if (!isatty(STDERR_FILENO) && freopen(InFolder(@"app.log").fileSystemRepresentation, "w", stderr)) setvbuf(stderr, NULL, _IOLBF, 0);
    NSLog(@"[app] Brighter Pocket %@, %@, iOS %@%@", PocketAppVersion(), Sysctl("hw.machine"), UIDevice.currentDevice.systemVersion,
          endedBadly ? @"; it closed unexpectedly last time" : @"");
    Note(@"active");
    atexit(Exited);
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(__unused NSNotification *note) { Note(@"active"); }];
    // (iOS ends an app it has put away, and the player swipes one away, as they please: no fault either way)
    for (NSNotificationName name in @[UIApplicationWillResignActiveNotification, UIApplicationWillTerminateNotification])
        [center addObserverForName:name object:nil queue:nil usingBlock:^(__unused NSNotification *note) { Note(@"away"); }];
    [center addObserverForName:UIApplicationDidReceiveMemoryWarningNotification object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
        NSLog(@"[app] iOS says memory is low: %@ left to Pocket", Megabytes(os_proc_available_memory()));
    }];
}

void PocketReportsClosing(void) { if (started) Note(@"closed"); }

void PocketReportsNote(NSString *text) {
    notes = notes ?: [NSMutableString string];
    NSString *line = [NSString stringWithFormat:@"  %@  %@\n", [NSDateFormatter localizedStringFromDate:NSDate.date dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterMediumStyle],
                      [text stringByReplacingOccurrencesOfString:@"\n" withString:@" "]];
    if (notes.length < 20000) [notes appendString:line];
}

static NSString *Report(NSString *shown) {
    NSMutableString *report = [NSMutableString stringWithString:@"Brighter Pocket bug report\n\n"];
    void (^fact)(NSString *, NSString *) = ^(NSString *name, NSString *value) {
        [report appendFormat:@"%@%@\n", [name stringByPaddingToLength:18 withString:@" " startingAtIndex:0], value ?: @"unknown"];
    };
    NSDateFormatter *date = [NSDateFormatter new];
    date.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    date.dateFormat = @"yyyy-MM-dd HH:mm:ss Z";
    fact(@"Made", [date stringFromDate:NSDate.date]);
    fact(@"Pocket", [NSString stringWithFormat:@"%@, set up from a %@", PocketAppVersion(), PocketCompanionComputer()]);
    fact(@"Brighter Shores", PocketGameOnDevice() ? PocketGameBuildOnDevice() : @"not on this device yet");
    fact(@"Game update", PocketBuildsNeedsRestart() ? @"downloaded, waits for a restart" : PocketBuildsStatus() ?: @"none waiting");
    fact(@"Device", [NSString stringWithFormat:@"%@, iOS %@ (%@)", Sysctl("hw.machine"), UIDevice.currentDevice.systemVersion, Sysctl("kern.osversion")]);
    NSNumber *space = nil;
    [[NSURL fileURLWithPath:NSHomeDirectory()] getResourceValue:&space forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:NULL];
    fact(@"Free space", space ? Megabytes(space.unsignedLongLongValue) : nil);
    fact(@"Memory left", Megabytes(os_proc_available_memory()));
    NSString *steam = nil;
    PocketSteamCurrentState(&steam);
    fact(@"Steam", steam ?: @"not signed in");
    NSDate *expiry = PocketSignatureExpiry();
    fact(@"Works until", expiry ? [date stringFromDate:expiry] : @"no signature date");
    if (started) {
        fact(@"This session", [@"since " stringByAppendingString:[date stringFromDate:started]]);
        fact(@"Last session", endedBadly ? @"closed unexpectedly" : @"ended as it should");
    }
    // The player's choices (translation/AppKit/PocketSettings.m), and nothing else of the defaults.
    [report appendString:@"\nSettings\n"];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    for (NSString *key in @[@"PocketPerformanceOverlay", @"PocketFrameRate", @"PocketResolution", @"PocketOrientation", @"PocketSafeArea", @"PocketButtonsHidden",
                            @"PocketButtonsCorner", @"PocketButtonsVertical", @"AKTouchTrackpadEnabled", @"AKTouchTrackpadSpeed", @"AKTouchPinchScrolls", PocketSteamBranchKey])
        if ([defaults objectForKey:key]) [report appendFormat:@"  %@ = %@\n", key, [defaults objectForKey:key]];
    if (shown.length) [report appendFormat:@"\nWhat the player was told\n%@", shown];
    void (^log)(NSString *, NSString *) = ^(NSString *title, NSString *path) {
        NSString *text = PocketReportLog(path, LogStart, LogEnd);
        if (text) [report appendFormat:@"\n\n========== %@ ==========\n\n%@", title, text];
    };
    log(@"This session: Pocket", InFolder(@"app.log"));
    if (!started || [Changed(GameLog()) compare:started] == NSOrderedDescending) log(@"This session: Brighter Shores", GameLog());
    log(@"Last session: Pocket", InFolder(@"app-before.log"));
    log(@"Last session: Brighter Shores", InFolder(@"game-before.log"));
    return PocketReportClean(report, PocketSteamPrivateNames());
}

void PocketShareReport(UIViewController *presenter, UIView *source) {
    NSString *shown = [notes copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDateFormatter *stamp = [NSDateFormatter new];
        stamp.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        stamp.dateFormat = @"yyyy-MM-dd HH.mm";
        NSURL *file = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
                                              [NSString stringWithFormat:@"Brighter Pocket Bug Report %@.txt", [stamp stringFromDate:NSDate.date]]]];
        NSError *error = nil;
        BOOL made = [Report(shown) writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            UIViewController *top = presenter;
            while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
            if (!made) {
                NSLog(@"[app] the report could not be written: %@", error);
                UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Couldn't Make the Bug Report"
                    message:@"Free some storage on this device, then try again." preferredStyle:UIAlertControllerStyleAlert];
                [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                PocketStyleAlert(alert);
                [top presentViewController:alert animated:YES completion:nil];
                return;
            }
            NSLog(@"[app] sharing a report");
            UIActivityViewController *sheet = [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
            UIView *from = source.window ? source : top.view;
            sheet.popoverPresentationController.sourceView = from;
            sheet.popoverPresentationController.sourceRect = source.window ? from.bounds : CGRectMake(CGRectGetMidX(from.bounds), CGRectGetMidY(from.bounds), 1, 1);
            if (!source.window) sheet.popoverPresentationController.permittedArrowDirections = 0;
            [top presentViewController:sheet animated:YES completion:nil];
        });
    });
}

void PocketReportsAskAboutLastTime(PocketLoadingView *screen, dispatch_block_t then) {
    static BOOL asked;
    if (!endedBadly || asked) { then(); return; }
    asked = YES;
    __weak PocketLoadingView *weakScreen = screen;
    [screen showTitle:@"Pocket closed unexpectedly"
              message:@"Sorry about that. Share a bug report to help us fix it. It leaves out your Steam name, password and sign-in."
              buttons:@[
        PocketButton(@"Play", YES, ^(__unused UIButton *button) { [weakScreen hideMessage]; then(); }),
        PocketButton(@"Share Bug Report", NO, ^(UIButton *button) {
            UIViewController *top = PocketTopController();
            if (top) PocketShareReport(top, button);
        })]];
}
