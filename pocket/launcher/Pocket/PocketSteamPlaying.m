// Playing with the lent session: the game's Steam library, and another device that plays (PocketSteamPlaying.h).
#import "PocketSteamPlaying.h"
#import "PocketGameUpdates.h"
#import "PocketInstalledGame.h"
#import "PocketSteamLaunch.h"
#import "PocketSteamSession.h"
#import "PocketTheme.h"
#include <string.h>

// --- playing here while another device plays (the Steam client's "playing on another computer") -----
// Steam lets one of the account's sessions play. A session that tells Steam it plays while another does is
// ended by Steam (LoggedInElsewhere); the Steam client asks first, and on confirm Steam ends the game on the
// other device. So does Brighter Pocket: before the game starts (PocketSteamLaunch.m) and,
// once it runs, when the game logs in to its servers (a web API ticket) while the session waits not playing.

// The simulator's run (tools/run_simulator.py --env POCKET_STEAM_ELSEWHERE=play-here or not-now) answers
// the question about another device itself, a few seconds after showing it: its window cannot be tapped.
NSString *PocketSimulatorElsewhereAnswer(void) {
#if TARGET_OS_SIMULATOR
    NSString *answer = NSProcessInfo.processInfo.environment[@"POCKET_STEAM_ELSEWHERE"];
    return [@[@"play-here", @"not-now"] containsObject:answer] ? answer : nil;
#else
    return nil;
#endif
}
// An alert over the game, its answer waited for: the index of the action tapped (the first is the cancel
// one), or -1 with nothing to show it over. Not on the main thread.
static NSInteger Ask(NSString *title, NSString *message, NSArray<NSString *> *actions) {
    dispatch_semaphore_t answered = dispatch_semaphore_create(0);
    __block NSInteger answer = -1;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *top = PocketTopController();
        if (!top) { dispatch_semaphore_signal(answered); return; }
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [actions enumerateObjectsUsingBlock:^(NSString *action, NSUInteger index, __unused BOOL *stop) {
            UIAlertAction *button = [UIAlertAction actionWithTitle:action
                                                             style:index == 0 && actions.count > 1 ? UIAlertActionStyleCancel : UIAlertActionStyleDefault
                                                           handler:^(__unused UIAlertAction *tapped) {
                answer = (NSInteger)index;
                dispatch_semaphore_signal(answered);
            }];
            [alert addAction:button];
            if (index == actions.count - 1) alert.preferredAction = button;
        }];
        PocketStyleAlert(alert);
        [top presentViewController:alert animated:YES completion:nil];
        NSString *simulated = actions.count > 1 ? PocketSimulatorElsewhereAnswer() : nil;
        if (simulated) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(PocketSimulatorAnswerDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSLog(@"[steam] simulator: answering %@", simulated);
            [alert dismissViewControllerAnimated:YES completion:nil];
            answer = [simulated isEqualToString:@"play-here"] ? (NSInteger)actions.count - 1 : 0;
            dispatch_semaphore_signal(answered);
        });
    });
    dispatch_semaphore_wait(answered, DISPATCH_TIME_FOREVER);
    return answer;
}
NSString *const PocketElsewhereTitle = @"Playing on Another Device";
NSString *PocketElsewhereText(uint32_t app) {
    return [NSString stringWithFormat:@"%@ is running on another device signed in to this Steam account. Playing here closes it there.",
                                      app && app != PocketGameAppID ? @"A game" : @"Brighter Shores"];
}
NSString *const PocketStillElsewhereText = @"Steam didn't close the game on your other device. Close Brighter Shores there, then try again.";

// Questions about another device, and taking over, one at a time (a login and a takeover notice at once ask once).
static dispatch_queue_t ElsewhereQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("brighter-pocket.steam.elsewhere", DISPATCH_QUEUE_SERIAL); });
    return queue;
}
static CFAbsoluteTime elsewhereAsked;   // on ElsewhereQueue: when the player last answered about another device
// End the game on the other device and play here; says what went wrong if it could not.
static BOOL TakeOver(PocketSteamClient *client) {
    NSError *error = nil;
    BOOL started = client && (client.playing || [client startGame:PocketGameAppID error:&error] ||
                              (PocketSteamPlaysElsewhere(error) && [client takeOverPlaying:&error] &&
                               [client startGame:PocketGameAppID error:&error]));
    NSLog(@"[steam] play here: %@", started ? @"playing here" : @"could not");
    if (client) PocketSteamSetSignedIn(client);
    if (!started) Ask(PocketSteamPlaysElsewhere(error) ? @"Still Playing Elsewhere" : @"Can't Reach Steam",
                      PocketSteamPlaysElsewhere(error) ? PocketStillElsewhereText : @"Brighter Pocket couldn't reach Steam. Check that this device is online, then try again.",
                      @[@"OK"]);
    return started;
}
// The session plays here: it already does, the other device has stopped meanwhile, or the player chose Play
// Here and Steam ended the game there. Declined: the player chose Not Now, or has been told why not. Failed: Steam
// did not answer, which another try may mend. On ElsewhereQueue.
typedef NS_ENUM(NSInteger, PlayHereAnswer) { PlayHereYes, PlayHereDeclined, PlayHereFailed };
static PlayHereAnswer PlayHere(PocketSteamClient *client) {
    if (client.playing) return PlayHereYes;
    NSError *error = nil;
    if ([client startGame:PocketGameAppID error:&error]) { PocketSteamSetSignedIn(client); return PlayHereYes; }
    if (!PocketSteamPlaysElsewhere(error)) return PlayHereFailed;
    // Perhaps this device's own last session, which Steam ends within a minute: no question about another device then.
    if (PocketSteamOwnSessionLingering()) {
        NSLog(@"[steam] Steam still has this device's last session: waiting for it to end");
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSNotificationCenter.defaultCenter postNotificationName:PocketNoticeNotification object:nil
                userInfo:@{@"text": @"Steam is closing your last session. This can take up to a minute."}];
        });
        while (PocketSteamOwnSessionLingering() && client.online && [client playingElsewhere:NULL]) [NSThread sleepForTimeInterval:0.5];
        if (client.playing || [client startGame:PocketGameAppID error:&error]) { PocketSteamSetSignedIn(client); return PlayHereYes; }
        if (!PocketSteamPlaysElsewhere(error)) return PlayHereFailed;
    }
    uint32_t app = 0;
    [client playingElsewhere:&app];
    NSLog(@"[steam] the game logs in while another device plays: asking to play here");
    NSInteger answer = Ask(PocketElsewhereTitle, PocketElsewhereText(app), @[@"Not Now", @"Play Here"]);
    elsewhereAsked = CFAbsoluteTimeGetCurrent();
    if (answer != 1) {
        NSLog(@"[steam] not now: the game stays on the other device");
        return PlayHereDeclined;
    }
    return TakeOver(client) ? PlayHereYes : PlayHereDeclined;
}
// Another device took over while the game played here (Steam ended this session for it): say so at once, with
// Play Here to take it back, rather than leave the game to fail its next login.
void PocketSteamTakenOver(PocketSteamClient *client) {
    dispatch_async(ElsewhereQueue(), ^{
        // (not when the player has just answered: a login asking at the same moment)
        if (client.playing || ![client playingElsewhere:NULL] || client != PocketSteamLentSession() ||
            CFAbsoluteTimeGetCurrent() - elsewhereAsked < 30) return;
        NSLog(@"[steam] another device took over: saying so");
        NSInteger answer = Ask(PocketElsewhereTitle, @"Brighter Shores started on another device signed in to this Steam account, so it "
                                               @"stopped here. Playing here closes it there.", @[@"OK", @"Play Here"]);
        elsewhereAsked = CFAbsoluteTimeGetCurrent();
        if (answer == 1) TakeOver(client);
    });
}
// Play Here from the in-game settings (they find it with dlsym): end the game on the other device and play here.
void PocketSteamPlayHere(void) {
    dispatch_async(ElsewhereQueue(), ^{ TakeOver(PocketSteamOnlineSession()); });
}

// The game logs in and there is no ticket to give it. It says so in its own words, which do not say what to do, so
// the app does: the sign-in at once when that is what is missing, or that Steam is out of reach.
static void SayWhyNoTicket(void) {
    static BOOL saying;   // main thread: one at a time
    dispatch_async(dispatch_get_main_queue(), ^{
        PocketSteamState state = PocketSteamCurrentState(NULL);
        UIViewController *top = PocketTopController();
        if (saying || !top) return;
        if (state == PocketSteamStateOff || state == PocketSteamStateSignInNeeded) {
            PocketSteamSignInBecause(top, state == PocketSteamStateOff ? @"Sign in to Steam to play Brighter Shores online." : PocketSteamExpiredText);
            return;
        }
        saying = YES;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            Ask(@"Can't Reach Steam", @"Brighter Shores signs in through Steam, and Steam isn't answering. Check that this device is online, then "
                                      @"try again in the game. You're still signed in, and there's no need to restart Pocket.", @[@"OK"]);
            dispatch_async(dispatch_get_main_queue(), ^{ saying = NO; });
        });
    });
}

static const NSTimeInterval TicketPatience = 40;   // for one login, over its tries
static const int TicketTries = 4;
static void BridgeWebTicket(const char *identity, PocketSteamTicketDone done, void *context) {
    NSString *service = @(identity ?: "");
    // One at a time: a second login while the first asks to play here waits for that answer.
    dispatch_async(ElsewhereQueue(), ^{
        // A ticket Steam does not acknowledge means the connection had died, and PocketSteamOnlineSession makes it again for
        // the next try. A session that waits while another device plays plays here first (PlayHere), or makes none.
        uint32_t crc = 0;
        NSData *ticket = nil;
        BOOL declined = NO;
        NSDate *asked = [NSDate date];
        for (int attempt = 1; !ticket && attempt <= TicketTries; attempt++) {
            if (attempt > 1) {
                if ([NSDate.date timeIntervalSinceDate:asked] > TicketPatience) break;
                [NSThread sleepForTimeInterval:attempt - 1];
            }
            [PocketSteamLentSession() checkAlive:3];   // (a connection that died quietly: found now, not by a ticket 10 s later)
            PocketSteamClient *client = PocketSteamOnlineSession();
            if (!client) {
                PocketSteamState state = PocketSteamCurrentState(NULL);
                if (state == PocketSteamStateOff || state == PocketSteamStateSignInNeeded) break;
                continue;
            }
            PlayHereAnswer here = PlayHere(client);
            if ((declined = here == PlayHereDeclined)) break;
            if (here == PlayHereYes) ticket = [client webTicketForIdentity:service crc:&crc];
        }
        NSLog(@"[steam] web API ticket for \"%@\": %@", service, ticket ? @"made and registered with Steam" : @"none");
        done(context, ticket ? 1 : 3, ticket.bytes, (uint32_t)ticket.length, crc);   // OK, or NoConnection
        if (!ticket && !declined) SayWhyNoTicket();
    });
}
// The simulator's run (tools/run_simulator.py --env POCKET_STEAM_TEST_TICKET=SECONDS): that long after the
// session is lent, a web API ticket asked for as the game's login asks for one, since the simulator's window
// cannot be tapped. Says whether one came.
#if TARGET_OS_SIMULATOR
static void TestTicketDone(__unused void *context, int result, __unused const uint8_t *ticket, uint32_t size, __unused uint32_t crc) {
    NSLog(@"[steam] simulator: the test login's ticket: %@", result == 1 ? [NSString stringWithFormat:@"%u bytes", size] : @"none");
}
#endif
void PocketSteamTestTicketLater(void) {
#if TARGET_OS_SIMULATOR
    static dispatch_once_t once;
    double seconds = NSProcessInfo.processInfo.environment[@"POCKET_STEAM_TEST_TICKET"].doubleValue;
    if (seconds > 0) dispatch_once(&once, ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSLog(@"[steam] simulator: the test login asks for a ticket");
            BridgeWebTicket("pocket-test", TestTicketDone, NULL);
        });
    });
#endif
}
static void BridgeCancelTicket(uint32_t crc) {
    PocketSteamClient *client = PocketSteamLentSession();
    if (client.online) [client cancelTicket:crc];
}

const PocketSteamBridge *PocketSteamBridgeGet(void) {
    static const PocketSteamBridge bridge = {POCKET_STEAM_BRIDGE_VERSION, PocketSteamLentAccount, BridgeWebTicket, BridgeCancelTicket};
    return &bridge;
}
