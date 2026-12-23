// Signing in to Steam on the device, and lending the session to the game.
//
// The account's password goes to Steam's authentication service only (RSA-encrypted with the
// key Steam hands out for the account, as the Steam client sends it); Steam Guard is answered
// with a code or by approving the sign-in in the Steam Mobile app. What is kept is Steam's
// refresh token, in this device's keychain, and with it each launch logs on without asking.
// At launch the session gets Brighter Shores' ownership ticket and tells Steam the game is
// running; the game's Steam library then gets the account and its tickets from it.
#import "PocketSteamLaunch.h"
#import "PocketAnalytics.h"
#import "PocketAppUpdates.h"
#import "PocketSteamClient.h"
#import "PocketCompanion.h"
#import "PocketGameUpdates.h"
#import "PocketSignInViewController.h"
#import "PocketTheme.h"
#import <Security/Security.h>
#include "../../translation/libsteam_api/PocketSteamBridge.h"
#include <os/lock.h>
#include <stdatomic.h>
#include <string.h>

static const uint32_t BrighterShoresAppID = 2791440;
static NSString *const SteamProfile = @"brighter-shores";
static NSString *const DeviceName = @"Brighter Pocket";
static const NSTimeInterval ApprovalTimeout = 300;

typedef NS_ENUM(uint64_t, GuardType) {   // EAuthSessionGuardType
    GuardNone = 1,
    GuardEmailCode = 2,
    GuardDeviceCode = 3,
    GuardDeviceConfirmation = 4,
    GuardEmailConfirmation = 5,
    GuardMachineToken = 6,   // this device's earlier sign-in (guardData) stands for the code
};
typedef NS_ENUM(NSInteger, SteamResult) {   // the EResults the sign-in tells apart
    ResultInvalidPassword = 5,
    ResultAccessDenied = 15,
    ResultRevoked = 26,
    ResultExpired = 27,
    ResultInvalidLoginAuthCode = 65,
    ResultRateLimitExceeded = 84,
    ResultTwoFactorCodeMismatch = 88,
};

// --- the session lent to the game -------------------------------------------------------------
// The account stays lent for the whole run once signed in. Its connection may drop or die
// quietly (iOS closes the app's sockets while it is in the background, and a network change
// strands them): a ping every KeepaliveInterval, and one as the app comes back, finds that out,
// and the connection is made again with the kept login, before the game next asks for a ticket.
// A ticket Steam does not acknowledge counts as such a drop too.
static const NSTimeInterval KeepaliveInterval = 30, KeepaliveWait = 5;
// Steam says at logon whether another of the account's sessions plays (a playing session state): waited
// for this long, so a game there is known before this one tells Steam it plays.
static const NSTimeInterval PlayingStateWait = 3;
static os_unfair_lock sessionLock = OS_UNFAIR_LOCK_INIT;
static PocketSteamClient *gameSession;
static uint64_t lentSteamID;
static NSString *lentPersona;
static NSDictionary *lentLogin;   // the login the lent session signed in with: its reconnects use it
static const NSTimeInterval OwnSessionEnds = 75;   // Steam ends a session whose connection died after 60 s
static _Atomic double ownSessionUntil;   // until then, a game "on another device" is taken for this one's own last session
static _Atomic bool signingInOver;   // a sign-in again is under way over the game: the lent session is left alone meanwhile
static BOOL launchSettled;   // main thread: signed in, or chose to play offline, this run
static NSString *menuProblem;   // main thread: why the sign-in offered at the main menu asks (an expired login)
static NSDictionary *LoadLogin(void);
static NSDictionary *SimulatorLogin(void);
static void TakenOver(PocketSteamClient *client);

// This device's login ID: the same for each of its sessions, so that Steam ends the one before as a new one
// signs in. With a random one Steam kept a session whose connection had died "playing" for a minute (measured
// 2026-12-23), and told the next one that another device played. From the vendor identifier, so that a backup
// put on another device does not give both the same one.
static uint32_t DeviceLoginID(void) {
    static uint32_t identifier;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        uuid_t bytes = {0};
        [UIDevice.currentDevice.identifierForVendor getUUIDBytes:bytes];
        uint32_t hash = 2166136261u;   // FNV-1a
        for (size_t i = 0; i < sizeof bytes; i++) hash = (hash ^ bytes[i]) * 16777619u;
        identifier = UIDevice.currentDevice.identifierForVendor && hash ? hash : arc4random() | 1;
    });
    return identifier;
}
static PocketSteamClient *NewClient(void) {
    PocketSteamClient *client = [PocketSteamClient new];
    client.loginID = DeviceLoginID();
    return client;
}

static PocketSteamClient *CurrentSession(void) {
    os_unfair_lock_lock(&sessionLock);
    PocketSteamClient *client = gameSession;
    os_unfair_lock_unlock(&sessionLock);
    return client;
}

// --- what the player sees of it (the in-game settings show it; PocketSteamLaunch.h) -----------
NSString *const PocketSteamStatusDidChangeNotification = @"PocketSteamStatusDidChange";
static os_unfair_lock statusLock = OS_UNFAIR_LOCK_INIT;
static PocketSteamState sessionState = PocketSteamStateOff;
static NSString *sessionText = @"Not signed in to Steam.";

static NSString *ResultReason(int result) {
    switch (result) {
    case 6: return @"the game started on another device";   // LoggedInElsewhere: another session plays
    case 34: return @"another sign-in of the account replaced this one";   // LogonSessionReplaced
    case 48: return @"Steam is down for maintenance";   // TryAnotherCM
    default: return [NSString stringWithFormat:@"Steam ended the session (error %d)", result];
    }
}
static void SetState(PocketSteamState state, NSString *text) {
    os_unfair_lock_lock(&statusLock);
    BOOL changed = state != sessionState || ![text isEqualToString:sessionText];
    sessionState = state;
    sessionText = [text copy];
    os_unfair_lock_unlock(&statusLock);
    if (!changed) return;
    NSLog(@"[steam] status: %@", text);
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:PocketSteamStatusDidChangeNotification object:nil];
    });
}
// Signed in: who, and whether Brighter Shores (or another game) runs on another of the
// account's sessions, which the game's servers may refuse or end.
static void SetSignedIn(PocketSteamClient *client) {
    NSString *persona = client.personaName.length ? client.personaName : @"your account";
    uint32_t app = 0;
    if ([client playingElsewhere:&app] && CFAbsoluteTimeGetCurrent() >= ownSessionUntil)
        SetState(PocketSteamStateWarning, [NSString stringWithFormat:@"Signed in to Steam as %@. %@ is running on another device.",
                                           persona, app && app != BrighterShoresAppID ? @"A game" : @"Brighter Shores"]);
    else
        SetState(PocketSteamStateSignedIn, [NSString stringWithFormat:@"Signed in to Steam as %@.", persona]);
}

__attribute__((visibility("default"), used)) PocketSteamState PocketSteamCurrentState(NSString **text) {
    os_unfair_lock_lock(&statusLock);
    PocketSteamState state = sessionState;
    if (text) *text = sessionText;
    os_unfair_lock_unlock(&statusLock);
    return state;
}

// What Steam answered to a sign-in (an EResult; not a connection that failed), and whether it said no to the
// kept login itself: signing in again is then the way on.
static NSString *const ExpiredText = @"Your Steam sign-in has expired. Sign in again to keep playing online.";
static NSString *const SignInAgainText = @"Steam needs you to sign in again. Open Settings and choose Sign In to Steam.";
static NSString *const UnreachableText = @"Can't reach Steam right now. Brighter Pocket keeps trying; check the connection.";
static BOOL SteamAnswered(NSError *error) {
    return [error.domain isEqualToString:PocketSteamErrorDomain] && error.code < PocketSteamErrorNoServer;
}
// ...or trouble of its own, whatever was asked: NoConnection, Busy, Timeout, ServiceUnavailable, TryAnotherCM, RateLimitExceeded.
static BOOL SteamTrouble(NSError *error) {
    return SteamAnswered(error) && [@[@3, @10, @16, @20, @48, @84] containsObject:@(error.code)];
}
static BOOL LoginRefused(NSError *error) {
    return SteamAnswered(error) && pocket_steam_logon_answer((int)error.code) == POCKET_STEAM_LOGON_REFUSED;
}

// Signs in with a kept login, each try on a new connection; nil with the last error if none came through.
// Trouble of Steam's own (a server busy or going down, no answer) is tried again, on another server. A refusal
// counts only once Steam repeats it, to the newest login kept (it may have been renewed since): one alone used to
// say the player was signed out, when opening the app again signed in. login: the one to use, then the one that
// worked. waiting runs before each further try. Off the main thread.
static const NSTimeInterval KeptLoginPatience = 20;
static const int KeptLoginTries = 4;
static PocketSteamClient *SignInKept(NSDictionary *_Nonnull __strong *_Nonnull login, void (^waiting)(void), NSError **error) {
    NSDate *started = [NSDate date];
    NSError *failure = nil;
    BOOL refused = NO;
    for (int attempt = 1;; attempt++) {
        PocketSteamClient *client = NewClient();
        failure = nil;
        if ([client connect:&failure] && [client logOnAccount:(*login)[@"account"] refreshToken:(*login)[@"refreshToken"] error:&failure])
            return client;
        [client disconnect];
        BOOL refusedNow = LoginRefused(failure);
        NSLog(@"[steam] sign-in with the kept login, try %d: %@ %ld", attempt, failure.domain, (long)failure.code);
        BOOL offline = [failure.domain isEqualToString:PocketSteamErrorDomain] && failure.code == PocketSteamErrorNoServer;
        BOOL wait = SteamAnswered(failure) && pocket_steam_logon_answer((int)failure.code) == POCKET_STEAM_LOGON_WAIT;
        if ((refusedNow && refused) || offline || wait || attempt == KeptLoginTries ||
            [NSDate.date timeIntervalSinceDate:started] > KeptLoginPatience) break;
        if (refusedNow) {
            refused = YES;
            NSDictionary *newest = LoadLogin();
            if ([newest[@"account"] isEqual:(*login)[@"account"]]) *login = newest;
        }
        if (waiting) waiting();
        [NSThread sleepForTimeInterval:attempt];
    }
    if (error) *error = failure;
    return nil;
}

// The lent session, signed in again first if its connection dropped; nil if it cannot be. It is tried again soon
// after, and only the second failure in a row says Steam is out of reach (the network often takes a moment as
// the app comes back). A kept login Steam refuses asks the player to sign in again (the settings, and the game's
// next login, offer it); it is still tried now and then, as opening the app again would.
static const NSTimeInterval RefusedLoginAgain = 5 * 60;
static void CheckSession(void);
static PocketSteamClient *OnlineSession(void) {
    static NSLock *reconnecting;
    static int failures;              // in a row; under the lock, as is
    static CFAbsoluteTime refusedAt;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ reconnecting = [NSLock new]; });
    [reconnecting lock];
    PocketSteamClient *client = CurrentSession();
    BOOL wasRefused = PocketSteamCurrentState(NULL) == PocketSteamStateSignInNeeded;
    if (client && !client.online && !signingInOver && (!wasRefused || CFAbsoluteTimeGetCurrent() - refusedAt > RefusedLoginAgain)) {
        int ended = client.loggedOffResult;
        BOOL played = client.startedGame;
        if (!wasRefused && failures < 2)
            SetState(PocketSteamStateConnecting, ended ? [NSString stringWithFormat:@"Signing in to Steam again: %@.", ResultReason(ended)]
                                                       : @"Reconnecting to Steam…");
        os_unfair_lock_lock(&sessionLock);
        NSDictionary *login = lentLogin;
        os_unfair_lock_unlock(&sessionLock);
        [client disconnect];   // the old connection first
        NSError *error = nil;
        PocketSteamClient *fresh = login ? SignInKept(&login, nil, &error) : nil;
        BOOL online = NO, playing = NO;
        if (fresh) {
            [fresh awaitPlayingState:PlayingStateWait];
            // Another device plays: this session waits signed in, not playing (telling Steam it plays would
            // have Steam end it again), until the game here next logs in and the player chooses Play Here.
            playing = [fresh startGame:BrighterShoresAppID error:&error];
            online = playing || ([error.domain isEqualToString:PocketSteamErrorDomain] && error.code == PocketSteamErrorPlayingElsewhere);
        }
        if (online) {
            failures = 0;
            // The game played here when the connection died, and Steam did not say that another device took over:
            // from another network, what still plays is this device's own last session, for a minute.
            if (played && !playing && !ended) ownSessionUntil = CFAbsoluteTimeGetCurrent() + OwnSessionEnds;
            // Only if nothing replaced the session meanwhile (a sign-in again from the settings).
            os_unfair_lock_lock(&sessionLock);
            BOOL current = gameSession == client;
            if (current) { gameSession = fresh; lentSteamID = fresh.accountID; lentPersona = fresh.personaName; lentLogin = login; }
            PocketSteamClient *lent = gameSession;
            os_unfair_lock_unlock(&sessionLock);
            if (!current) [fresh disconnect];
            client = lent;
            NSLog(@"[steam] signed in again with the kept login%@",
                  playing ? @"" : @" (Brighter Shores runs on another device: not playing here)");
            SetSignedIn(client);
            if (current) dispatch_async(dispatch_get_main_queue(), ^{ PocketBuildsSessionReady(); });
            if (current && !playing && ended == 6) TakenOver(client);   // LoggedInElsewhere: another device took over
        } else {
            failures++;
            NSLog(@"[steam] the session could not be made again, %d in a row (%@ %ld)", failures, error.domain ?: @"no kept login", (long)error.code);
            [fresh disconnect];
            if (!login || LoginRefused(error)) {
                refusedAt = CFAbsoluteTimeGetCurrent();
                SetState(PocketSteamStateSignInNeeded, SignInAgainText);
            } else {
                if (failures > 1) SetState(PocketSteamStateUnreachable, UnreachableText);
                // (then every KeepaliveInterval)
                if (failures < 5) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * failures * NSEC_PER_SEC)),
                                                 dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ CheckSession(); });
            }
        }
    }
    [reconnecting unlock];
    return client.online ? client : nil;
}

PocketSteamClient *PocketSteamOnlineSession(void) { return OnlineSession(); }

// Every KeepaliveInterval, and as the app comes back to the front: is the lent session still
// answering? If not, it is made again now, not when the player next signs in to the game.
static void CheckSession(void) {
    static _Atomic bool checking;
    if (atomic_exchange(&checking, true)) return;
    PocketSteamClient *client = CurrentSession();
    if (client && !signingInOver) {
        if ([client checkAlive:KeepaliveWait]) SetSignedIn(client);
        else OnlineSession();
    }
    atomic_store(&checking, false);
}
static void KeepSessionAlive(void) {
    static dispatch_source_t timer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
        timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(KeepaliveInterval * NSEC_PER_SEC)),
                                  (uint64_t)(KeepaliveInterval * NSEC_PER_SEC), NSEC_PER_SEC);
        dispatch_source_set_event_handler(timer, ^{ CheckSession(); });
        dispatch_resume(timer);
        // Another device starting or stopping the game is said at once, not at the next check.
        [NSNotificationCenter.defaultCenter addObserverForName:PocketSteamPlayingStateNotification object:nil queue:nil
                                                    usingBlock:^(NSNotification *note) {
            PocketSteamClient *client = note.object;
            if (client != CurrentSession() || !client.online) return;
            SetSignedIn(client);
            // This device's own last session has ended: this one plays now.
            if (!client.playing && ![client playingElsewhere:NULL] && CFAbsoluteTimeGetCurrent() < ownSessionUntil)
                dispatch_async(queue, ^{ if ([client startGame:BrighterShoresAppID error:NULL]) SetSignedIn(client); });
        }];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil
                                                    usingBlock:^(__unused NSNotification *note) { dispatch_async(queue, ^{ CheckSession(); }); }];
    });
}
static int BridgeAccount(uint64_t *steamID, char *name, size_t size) {
    os_unfair_lock_lock(&sessionLock);
    uint64_t account = gameSession ? lentSteamID : 0;
    NSString *persona = lentPersona;
    os_unfair_lock_unlock(&sessionLock);
    if (!account) return 0;
    if (steamID) *steamID = account;
    if (name && size) strlcpy(name, persona.UTF8String ?: "", size);
    return 1;
}
// --- playing here while another device plays (the Steam client's "playing on another computer") -----
// Steam lets one of the account's sessions play. A session that tells Steam it plays while another does is
// ended by Steam (LoggedInElsewhere); the Steam client asks first, and on confirm Steam ends the game on the
// other device. So does Brighter Pocket: before the game starts (PocketSteamLaunch's startGameSession) and,
// once it runs, when the game logs in to its servers (a web API ticket) while the session waits not playing.

// The simulator's run (tools/run_simulator.py --env POCKET_STEAM_ELSEWHERE=play-here or not-now) answers
// the question about another device itself, a few seconds after showing it: its window cannot be tapped.
static NSString *SimulatorElsewhereAnswer(void) {
#if TARGET_OS_SIMULATOR
    NSString *answer = NSProcessInfo.processInfo.environment[@"POCKET_STEAM_ELSEWHERE"];
    return [@[@"play-here", @"not-now"] containsObject:answer] ? answer : nil;
#else
    return nil;
#endif
}
static const NSTimeInterval SimulatorAnswerDelay = 4;
// The view controller on top of the key window, to present over (the game's, or the launcher's).
UIViewController *PocketTopController(void) {
    UIWindow *key = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows)
            if (window.isKeyWindow || (!key && window.rootViewController)) key = window;
    }
    UIViewController *top = key.rootViewController;
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
    return top;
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
        NSString *simulated = actions.count > 1 ? SimulatorElsewhereAnswer() : nil;
        if (simulated) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(SimulatorAnswerDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSLog(@"[steam] simulator: answering %@", simulated);
            [alert dismissViewControllerAnimated:YES completion:nil];
            answer = [simulated isEqualToString:@"play-here"] ? (NSInteger)actions.count - 1 : 0;
            dispatch_semaphore_signal(answered);
        });
    });
    dispatch_semaphore_wait(answered, DISPATCH_TIME_FOREVER);
    return answer;
}
static BOOL PlayingElsewhereError(NSError *error) {
    return [error.domain isEqualToString:PocketSteamErrorDomain] && error.code == PocketSteamErrorPlayingElsewhere;
}
static NSString *const ElsewhereTitle = @"Playing on Another Device";
static NSString *ElsewhereMessage(uint32_t app) {
    return [NSString stringWithFormat:@"%@ is running on another device signed in to this Steam account. Playing here closes it there.",
                                      app && app != BrighterShoresAppID ? @"A game" : @"Brighter Shores"];
}
static NSString *const StillElsewhereMessage = @"Steam didn't close the game on your other device. Close Brighter Shores there, then try again.";

// The session plays here: it already does, the other device has stopped meanwhile, or the player chose Play
// Here and Steam ended the game there. NO if the player chose Not Now, or it could not be done.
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
    BOOL started = client && (client.playing || [client startGame:BrighterShoresAppID error:&error] ||
                              (PlayingElsewhereError(error) && [client takeOverPlaying:&error] &&
                               [client startGame:BrighterShoresAppID error:&error]));
    NSLog(@"[steam] play here: %@", started ? @"playing here" : @"could not");
    if (client) SetSignedIn(client);
    if (!started) Ask(PlayingElsewhereError(error) ? @"Still Playing Elsewhere" : @"Can't Reach Steam",
                      PlayingElsewhereError(error) ? StillElsewhereMessage : @"Brighter Pocket couldn't reach Steam. Check that this device is online, then try again.",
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
    if ([client startGame:BrighterShoresAppID error:&error]) { SetSignedIn(client); return PlayHereYes; }
    if (!PlayingElsewhereError(error)) return PlayHereFailed;
    // Perhaps this device's own last session, which Steam ends within a minute: no question about another device then.
    if (CFAbsoluteTimeGetCurrent() < ownSessionUntil) {
        NSLog(@"[steam] Steam still has this device's last session: waiting for it to end");
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSNotificationCenter.defaultCenter postNotificationName:PocketNoticeNotification object:nil
                userInfo:@{@"text": @"Steam is closing your last session. This can take up to a minute."}];
        });
        while (CFAbsoluteTimeGetCurrent() < ownSessionUntil && client.online && [client playingElsewhere:NULL]) [NSThread sleepForTimeInterval:0.5];
        if (client.playing || [client startGame:BrighterShoresAppID error:&error]) { SetSignedIn(client); return PlayHereYes; }
        if (!PlayingElsewhereError(error)) return PlayHereFailed;
    }
    uint32_t app = 0;
    [client playingElsewhere:&app];
    NSLog(@"[steam] the game logs in while another device plays: asking to play here");
    NSInteger answer = Ask(ElsewhereTitle, ElsewhereMessage(app), @[@"Not Now", @"Play Here"]);
    elsewhereAsked = CFAbsoluteTimeGetCurrent();
    if (answer != 1) {
        NSLog(@"[steam] not now: the game stays on the other device");
        return PlayHereDeclined;
    }
    return TakeOver(client) ? PlayHereYes : PlayHereDeclined;
}
// Another device took over while the game played here (Steam ended this session for it): say so at once, with
// Play Here to take it back, rather than leave the game to fail its next login.
static void TakenOver(PocketSteamClient *client) {
    dispatch_async(ElsewhereQueue(), ^{
        // (not when the player has just answered: a login asking at the same moment)
        if (client.playing || ![client playingElsewhere:NULL] || client != CurrentSession() ||
            CFAbsoluteTimeGetCurrent() - elsewhereAsked < 30) return;
        NSLog(@"[steam] another device took over: saying so");
        NSInteger answer = Ask(ElsewhereTitle, @"Brighter Shores started on another device signed in to this Steam account, so it "
                                               @"stopped here. Playing here closes it there.", @[@"OK", @"Play Here"]);
        elsewhereAsked = CFAbsoluteTimeGetCurrent();
        if (answer == 1) TakeOver(client);
    });
}
// Play Here from the in-game settings (they find it with dlsym): end the game on the other device and play here.
__attribute__((visibility("default"), used)) void PocketSteamPlayHere(void) {
    dispatch_async(ElsewhereQueue(), ^{ TakeOver(OnlineSession()); });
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
            menuProblem = state == PocketSteamStateOff ? @"Sign in to Steam to play Brighter Shores online." : ExpiredText;
            PocketSteamSignInAgain(top);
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
        // A ticket Steam does not acknowledge means the connection had died, and OnlineSession makes it again for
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
            [CurrentSession() checkAlive:3];   // (a connection that died quietly: found now, not by a ticket 10 s later)
            PocketSteamClient *client = OnlineSession();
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
static void TestTicketLater(void) {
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
    PocketSteamClient *client = CurrentSession();
    if (client.online) [client cancelTicket:crc];
}

__attribute__((visibility("default"), used)) const PocketSteamBridge *PocketSteamBridgeGet(void) {
    static const PocketSteamBridge bridge = {POCKET_STEAM_BRIDGE_VERSION, BridgeAccount, BridgeWebTicket, BridgeCancelTicket};
    return &bridge;
}

// --- the remembered login (keychain) --------------------------------------------------------------
static NSDictionary *LoginQuery(void) {
    return @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
             (__bridge id)kSecAttrService: @"brighter-pocket.steam", (__bridge id)kSecAttrAccount: @"login"};
}
static NSDictionary *LoadLogin(void) {
    NSMutableDictionary *query = [LoginQuery() mutableCopy];
    query[(__bridge id)kSecReturnData] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus status = errSecSuccess;
    // (the keychain not answering for a moment is not "no login kept")
    for (int attempt = 0; attempt < 5; attempt++) {
        if (attempt) [NSThread sleepForTimeInterval:0.1];
        status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
        if (status == errSecSuccess || status == errSecItemNotFound) break;
        NSLog(@"[steam] the keychain could not be read (%d)", (int)status);
    }
    if (status != errSecSuccess) return nil;
    NSData *data = CFBridgingRelease(result);
    NSDictionary *login = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [login isKindOfClass:NSDictionary.class] && [login[@"account"] isKindOfClass:NSString.class] &&
           [login[@"refreshToken"] isKindOfClass:NSString.class] ? login : nil;
}
// In the iOS Simulator, tools/run_simulator.py may name the login in the app's environment
// (POCKET_STEAM_ACCOUNT and POCKET_STEAM_REFRESH_TOKEN, a token Steam issued for the account),
// so a run on the Mac signs in without the sign-in screens. It is used for this run only, never
// kept, and dropped with the kept login (ForgetLogin) when Steam rejects it or the player signs
// out; a device build has no such route.
static _Atomic bool simulatorLoginForgotten;
static NSDictionary *SimulatorLogin(void) {
#if TARGET_OS_SIMULATOR
    static dispatch_once_t once;
    static NSDictionary *login;
    dispatch_once(&once, ^{
        NSDictionary *environment = NSProcessInfo.processInfo.environment;
        NSString *account = environment[@"POCKET_STEAM_ACCOUNT"], *token = environment[@"POCKET_STEAM_REFRESH_TOKEN"];
        if (account.length && token.length) {
            login = @{@"account": account, @"refreshToken": token};
            NSLog(@"[steam] simulator: signing in with the login named in the environment");
        }
    });
    return simulatorLoginForgotten ? nil : login;
#else
    return nil;
#endif
}
static void SaveLogin(NSDictionary *login) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:login options:0 error:nil];
    NSDictionary *attributes = @{(__bridge id)kSecValueData: data,
                                 (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly};
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)LoginQuery(), (__bridge CFDictionaryRef)attributes);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *add = [LoginQuery() mutableCopy];
        [add addEntriesFromDictionary:attributes];
        status = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
    }
    if (status != errSecSuccess) NSLog(@"[steam] the login could not be kept in the keychain (%d)", (int)status);
}
// The account in the kept login, so that the game has it from its start while Steam is still out of reach.
static NSDictionary *WithAccount(NSDictionary *login, PocketSteamClient *client) {
    if (!client.accountID) return login;
    NSMutableDictionary *kept = [login mutableCopy];
    kept[@"steamID"] = [NSString stringWithFormat:@"%llu", client.accountID];
    if (client.personaName.length) kept[@"persona"] = client.personaName;
    return kept;
}
NSArray<NSString *> *PocketSteamPrivateNames(void) {
    os_unfair_lock_lock(&sessionLock);
    NSDictionary *lent = lentLogin;
    NSString *persona = lentPersona;
    os_unfair_lock_unlock(&sessionLock);
    NSMutableOrderedSet<NSString *> *names = [NSMutableOrderedSet orderedSet];
    if (persona) [names addObject:persona];
    for (NSDictionary *login in @[lent ?: @{}, LoadLogin() ?: @{}])
        for (NSString *key in @[@"account", @"persona"]) if ([login[key] isKindOfClass:NSString.class]) [names addObject:login[key]];
    return names.array;
}
static void ForgetLogin(void) {
    SecItemDelete((__bridge CFDictionaryRef)LoginQuery());
    simulatorLoginForgotten = true;
}

// --- the authentication service's messages --------------------------------------------------------
static NSData *ProtoData(PocketProto *proto) {
    NSData *data = proto->failed ? nil : [NSData dataWithBytes:proto->data length:proto->size];
    pocket_proto_free(proto);
    return data;
}
static BOOL ProtoField(NSData *message, unsigned number, PocketField *field) {
    return message && pocket_proto_find(message.bytes, message.length, number, field);
}
static NSString *ProtoString(NSData *message, unsigned number) {
    PocketField field;
    if (!ProtoField(message, number, &field) || field.wire != 2) return nil;
    return [[NSString alloc] initWithBytes:field.data length:field.size encoding:NSUTF8StringEncoding];
}
static uint64_t ProtoNumber(NSData *message, unsigned number) {
    PocketField field;
    return ProtoField(message, number, &field) && field.wire != 2 ? field.value : 0;
}

// A refresh token lasts months, not for ever: on each sign-in Steam is asked for a fresh one, as
// the Steam client asks (Authentication.GenerateAccessTokenForApp with renewal allowed); it
// replaces the kept one when Steam gives one, so a kept login does not go stale unseen. The
// environment's login (the simulator) is never kept.
static void RenewKeptLogin(PocketSteamClient *client) {
    os_unfair_lock_lock(&sessionLock);
    NSDictionary *login = gameSession == client ? lentLogin : nil;
    os_unfair_lock_unlock(&sessionLock);
    if (!login || login == SimulatorLogin() || !client.steamID) return;
    PocketProto request = {0};
    pocket_proto_string(&request, 1, [login[@"refreshToken"] UTF8String]);
    pocket_proto_fixed64(&request, 2, client.steamID);
    pocket_proto_uint(&request, 3, 1);   // renewal_type: allow
    NSError *error = nil;
    NSData *reply = [client call:@"Authentication.GenerateAccessTokenForApp#1" body:ProtoData(&request) error:&error];
    NSString *renewed = ProtoString(reply, 2);
    if (renewed.length && ![renewed isEqualToString:login[@"refreshToken"]]) {
        NSMutableDictionary *kept = [login mutableCopy];
        kept[@"refreshToken"] = renewed;
        SaveLogin(kept);
        os_unfair_lock_lock(&sessionLock);
        if (lentLogin == login) lentLogin = [kept copy];
        os_unfair_lock_unlock(&sessionLock);
        NSLog(@"[steam] the kept login was renewed");
    } else if (!reply) {
        NSLog(@"[steam] the kept login was not renewed (%@ %ld)", error.domain, (long)error.code);
    }
}

// The password, encrypted with the account's RSA key as the Steam client encrypts it (PKCS #1 v1.5).
static NSData *HexData(NSString *hex) {
    if (hex.length % 2) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:hex.length / 2];
    uint8_t *bytes = data.mutableBytes;
    for (NSUInteger i = 0; i < data.length; i++) {
        unsigned value;
        if (sscanf([hex substringWithRange:NSMakeRange(i * 2, 2)].UTF8String, "%2x", &value) != 1) return nil;
        bytes[i] = (uint8_t)value;
    }
    return data;
}
static NSData *DER(uint8_t tag, NSData *content) {
    NSMutableData *der = [NSMutableData dataWithBytes:&tag length:1];
    NSUInteger length = content.length;
    if (length < 128) {
        uint8_t small = (uint8_t)length;
        [der appendBytes:&small length:1];
    } else {
        uint8_t bytes[sizeof(NSUInteger)], count = 0;
        for (NSUInteger rest = length; rest; rest >>= 8) bytes[count++] = (uint8_t)rest;
        uint8_t prefix = 0x80 | count;
        [der appendBytes:&prefix length:1];
        for (int i = count - 1; i >= 0; i--) [der appendBytes:&bytes[i] length:1];
    }
    [der appendData:content];
    return der;
}
static NSData *DERInteger(NSData *magnitude) {
    NSMutableData *value = [NSMutableData data];
    if (magnitude.length && ((const uint8_t *)magnitude.bytes)[0] & 0x80) [value appendBytes:"\0" length:1];
    [value appendData:magnitude];
    return DER(0x02, value);
}
// Steam's own sign-in fields take at most 64 characters, so a longer password (a password
// manager's) is set and checked as its first 64: Steam refuses the whole of it as a wrong
// password (EResult 5; Joe's 100-character password, 2026-11-13). Cut at a whole character.
static const NSUInteger SteamPasswordLength = 64;
static NSString *SteamPassword(NSString *password) {
    if (password.length <= SteamPasswordLength) return password;
    // (the last character that fits, whole: one that crosses the 64th place is left out)
    NSRange last = [password rangeOfComposedCharacterSequenceAtIndex:SteamPasswordLength - 1];
    return [password substringToIndex:NSMaxRange(last) > SteamPasswordLength ? last.location : SteamPasswordLength];
}
static NSString *EncryptedPassword(NSString *password, NSString *modulusHex, NSString *exponentHex) {
    NSData *modulus = HexData(modulusHex), *exponent = HexData(exponentHex);
    if (!modulus.length || !exponent.length) return nil;
    NSMutableData *pair = [DERInteger(modulus) mutableCopy];
    [pair appendData:DERInteger(exponent)];
    NSDictionary *attributes = @{(__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeRSA,
                                 (__bridge id)kSecAttrKeyClass: (__bridge id)kSecAttrKeyClassPublic};
    SecKeyRef key = SecKeyCreateWithData((__bridge CFDataRef)DER(0x30, pair), (__bridge CFDictionaryRef)attributes, NULL);
    if (!key) return nil;
    NSData *encrypted = CFBridgingRelease(SecKeyCreateEncryptedData(key, kSecKeyAlgorithmRSAEncryptionPKCS1,
        (__bridge CFDataRef)[password dataUsingEncoding:NSUTF8StringEncoding], NULL));
    CFRelease(key);
    return [encrypted base64EncodedStringWithOptions:0];
}

// --- the launch -------------------------------------------------------------------------------------
@interface PocketSteamLaunch : NSObject
@property(nonatomic, strong) UIViewController *presenter;
@property(nonatomic, strong, nullable) UILabel *status;
@property(nonatomic, copy, nullable) dispatch_block_t resume;   // before the game: on to it. nil for a sign-in again while it runs
@property(nonatomic, copy, nullable) dispatch_block_t closed;   // a sign-in again: it is over
@property(nonatomic) BOOL refused;   // Steam refused the kept login: not used again by this sign-in
// "Not Now" before the game (the menus without Steam) and for a sign-in again while it runs.
@property(nonatomic, copy) NSString *cancelTitle;
// The login this sign-in uses: kept (in the keychain) once its session is lent, not before.
@property(nonatomic, copy, nullable) NSDictionary *login;
// A sign-in again from the settings asks for the account first, rather than reusing the kept login.
@property(nonatomic) BOOL askFirst;
@property(nonatomic) BOOL playHere;   // the player chose to play here while the account plays elsewhere
@property(nonatomic) BOOL playingStateAwaited;   // Steam's first playing session state waited for
@property(nonatomic) BOOL tookOver;              // the game on the other device ended at this one's asking
// The step shown says Steam is out of reach, with a login that works: Not Now goes on into the game, the login kept and tried again.
@property(nonatomic) BOOL keepsLoginOnCancel;
// The step shown is about another device playing: Not Now goes on into the game with the session, not offline.
@property(nonatomic) BOOL keepsSessionOnCancel;
@property(nonatomic, strong, nullable) PocketSignInViewController *screen;   // the sign-in's sheet, while it is up
@property(nonatomic, strong, nullable) PocketSteamClient *client;
// The sign-in under way (Authentication.BeginAuthSessionViaCredentials's answer).
@property(nonatomic, copy, nullable) NSString *account;
@property(nonatomic, copy, nullable) NSString *guardData;
// The account guardData was Steam's for: sent only with that account, never another's (a sign-in
// with another account after one Steam refused would carry it, and Steam turned it down as a
// wrong password).
@property(nonatomic, copy, nullable) NSString *guardAccount;
@property(nonatomic) uint64_t clientID, steamID;
@property(nonatomic, copy, nullable) NSData *requestID;
@property(nonatomic) NSTimeInterval interval;
@property(atomic) BOOL polling, finished;
@property(atomic) NSUInteger attempt;   // which sign-in a poll belongs to
// Usage counts (PocketAnalytics.h): the sign-in form shown yet; an account and password sent
// and not yet counted; and the Steam Guard way that sign-in takes (none, email, app or code).
@property(nonatomic) BOOL formCounted, signInOpen;
@property(nonatomic, copy, nullable) NSString *guardWay, *approvalWay;
@end

@implementation PocketSteamLaunch

- (void)onMain:(dispatch_block_t)block { dispatch_async(dispatch_get_main_queue(), block); }
- (void)inBackground:(dispatch_block_t)block { dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), block); }
- (void)say:(NSString *)text { if (self.status) self.status.text = text; }

// The sign-in's sheet, presented over whatever the launcher has on screen (the presenter may
// itself be presenting) the first time a step is shown; each step then changes it in place.
- (PocketSignInViewController *)shown {
    if (self.screen) return self.screen;
    __weak PocketSteamLaunch *weakSelf = self;
    PocketSignInViewController *screen = [[PocketSignInViewController alloc] initWithCancelTitle:self.cancelTitle cancel:^{
        PocketSteamLaunch *launch = weakSelf;
        if (launch.keepsSessionOnCancel && launch.client) { [launch goOnNotPlaying]; return; }
        if (launch.keepsLoginOnCancel && launch.resume && launch.login && !launch.needsGame) {
            [launch dismissScreen];
            [launch startKeepingLogin:launch.login client:launch.client];
            return;
        }
        PocketAnalyticsEvent(@"app-signin-later", nil);
        [weakSelf countSignIn:@"cancelled" error:nil];
        [weakSelf finishWithClient:nil];
    }];
    self.screen = screen;
    UIViewController *top = self.presenter;
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
    [top presentViewController:screen animated:YES completion:nil];
    return screen;
}
- (void)dismissScreen {
    PocketSignInViewController *screen = self.screen;
    self.screen = nil;
    // Before the game (the launcher's status shows): at once, as the game holds the main thread
    // next, which an animation's end waits for. Over the game: animated.
    if (screen.presentingViewController) [screen dismissViewControllerAnimated:self.status == nil completion:nil];
}
// An error's code, small, for support.
static NSString *ErrorDetail(NSError *error) {
    if ([error.domain isEqualToString:PocketSteamErrorDomain])
        return [NSString stringWithFormat:error.code >= PocketSteamErrorNoServer ? @"Code for support: PocketSteam %ld" : @"Code for support: Steam error %ld",
                                          (long)error.code];
    return error ? [NSString stringWithFormat:@"Code for support: %@ %ld", error.domain, (long)error.code] : nil;
}
// An error as a usage count gives it: Steam's EResult as a number, or a short word for the
// rest. Never the error's text, which can carry what the player typed.
static id CountedError(NSError *error) {
    if (![error.domain isEqualToString:PocketSteamErrorDomain]) return error ? @"network" : @"unknown";
    switch (error.code) {
        case PocketSteamErrorNoServer: return @"no-server";
        case PocketSteamErrorConnection: return @"connection";
        case PocketSteamErrorTimedOut: return @"timeout";
        case PocketSteamErrorMalformed: return @"malformed";
        case PocketSteamErrorPlayingElsewhere: return @"playing-elsewhere";
        default: return error.code < PocketSteamErrorNoServer ? @(error.code) : @"pocket";
    }
}
// The sign-in with an account and password under way ends: counted once, with how it ended.
// A kept login's sign-in (each launch's) is no such sign-in and is not counted here.
- (void)countSignIn:(NSString *)result error:(nullable id)error {
    if (!self.signInOpen) return;
    self.signInOpen = NO;
    NSMutableDictionary *data = [@{@"result": result, @"guard": self.guardWay ?: @"none"} mutableCopy];
    if (error) data[@"error"] = error;
    PocketAnalyticsEvent(@"app-signin", data);
}

- (void)start {
    [self.client disconnect];
    self.client = nil;
#if TARGET_OS_SIMULATOR
    // tools/run_simulator.py --env POCKET_STEAM_SIGN_IN=1: the game starts signed out, and the sign-in offered at its
    // main menu goes through with the login named in the environment, as if the player had typed theirs.
    if (NSProcessInfo.processInfo.environment[@"POCKET_STEAM_SIGN_IN"].length && SimulatorLogin()) {
        if (self.resume) { [self startOffline:nil]; return; }
        self.askFirst = NO;
    }
#endif
    if (self.askFirst) {
        self.askFirst = NO;
        self.account = LoadLogin()[@"account"];
        NSString *problem = menuProblem;
        menuProblem = nil;
        [self askForCredentials:problem];
        return;
    }
#if TARGET_OS_SIMULATOR
    // tools/run_simulator.py --offline: straight into the game, as Not Now would.
    if (self.resume && NSProcessInfo.processInfo.environment[@"POCKET_STEAM_OFFLINE"].length) {
        [self startOffline:nil];
        return;
    }
#endif
    NSDictionary *login = self.login ?: self.refused ? nil : SimulatorLogin() ?: LoadLogin();
    // Before the game, with nothing to sign in with: the game first, the sign-in at its main menu. (No game
    // yet: Steam is where it comes from, so the sign-in comes first.)
    if (!login && self.resume && !self.needsGame) { [self startOffline:nil]; return; }
    SetState(PocketSteamStateConnecting, @"Signing in to Steam…");
    if (login) [self logOnWithLogin:login];
    else [self askForCredentials:nil];
}

// Before the game: it starts offline now (a build downloaded earlier still goes in place first),
// and the sign-in is offered at its main menu, with problem saying why if there is one.
- (void)startOffline:(nullable NSString *)problem {
    menuProblem = problem;
    SetState(problem ? PocketSteamStateSignInNeeded : PocketSteamStateOff,
             problem ? SignInAgainText : @"Not signed in to Steam.");
    NSLog(@"[steam] starting the game offline; the sign-in is offered at its main menu");
    PocketGameUpdateBeforeLaunch(nil, nil, self.presenter, ^{ [self finishWithClient:nil]; });
}

// Before the game, Steam out of reach with a kept login: the game starts offline now, and the
// keepalive signs in with the login as soon as Steam answers (OnlineSession). The game has the account from its
// start, as the login keeps it, and a login to its servers waits for Steam (BridgeWebTicket).
- (void)startKeepingLogin:(NSDictionary *)login client:(nullable PocketSteamClient *)client {
    PocketGameUpdateBeforeLaunch(nil, nil, self.presenter, ^{ [self goOnWithoutSteam:login client:client]; });
}
- (void)goOnWithoutSteam:(NSDictionary *)login client:(nullable PocketSteamClient *)client {
    [client disconnect];
    if (login != SimulatorLogin()) {
        login = WithAccount(login, client);
        SaveLogin(login);
    }
    os_unfair_lock_lock(&sessionLock);
    gameSession = client && !client.online ? client : NewClient();   // (one that is offline: OnlineSession makes it again)
    lentSteamID = client.accountID ?: strtoull([login[@"steamID"] UTF8String] ?: "0", NULL, 10);
    lentPersona = client.personaName.length ? client.personaName : login[@"persona"];
    lentLogin = login;
    os_unfair_lock_unlock(&sessionLock);
    SetState(PocketSteamStateUnreachable, UnreachableText);
    KeepSessionAlive();
    TestTicketLater();
    NSLog(@"[steam] Steam out of reach; the game starts and the kept login is tried again");
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ CheckSession(); });
    [self settle];
}

- (void)finishWithClient:(nullable PocketSteamClient *)client {
    signingInOver = NO;
    [self dismissScreen];
    if (client) {
        uint64_t steamID = client.accountID;   // (kept if Steam has ended the session meanwhile: made again on use)
        NSString *persona = client.personaName;
        NSDictionary *login = self.login;
        if (login && login != SimulatorLogin()) {   // kept only now it works
            login = WithAccount(login, client);
            SaveLogin(login);
        }
        os_unfair_lock_lock(&sessionLock);
        PocketSteamClient *previous = gameSession == client ? nil : gameSession;
        gameSession = client;
        lentSteamID = steamID;
        lentPersona = persona;
        lentLogin = login;
        os_unfair_lock_unlock(&sessionLock);
        [previous disconnect];   // a sign-in again from the game's settings replaces the session
        NSLog(@"[steam] signed in; the game's session is ready");
        SetSignedIn(client);
        TestTicketLater();
        KeepSessionAlive();
        if (!self.resume) PocketBuildsSessionReady();   // while the game runs; before it, the launch checked
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ RenewKeptLogin(client); });
    } else {
        [self.client disconnect];
        PocketSteamClient *current = CurrentSession();
        NSLog(@"[steam] %@", current ? @"the sign-in again was left; the session stays as it was" : @"playing offline");
        if (!current && PocketSteamCurrentState(NULL) != PocketSteamStateSignInNeeded) SetState(PocketSteamStateOff, @"Playing offline: not signed in to Steam.");
        else dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ CheckSession(); });
    }
    [self settle];
}
- (void)settle {
    self.finished = YES;
    // (the first download put off: there is no game to go on to, and the launcher offers the sign-in again)
    launchSettled = !self.needsGame;
    // Back to the launcher from a run-loop timer callout, never from a main-queue block (this
    // runs in one): the launcher enters the game there, and Developer service's memory
    // preparation waits on the main thread for replies the main queue delivers, which a
    // main-queue block would hold back for good (the platform's launcher enters guest code
    // from timer callouts for the same reason). A sign-in again from the game has no resume.
    dispatch_block_t resume = self.resume, closed = self.closed;
    self.closed = nil;
    if (resume) [NSTimer scheduledTimerWithTimeInterval:0 repeats:NO block:^(__unused NSTimer *timer) { resume(); }];
    if (closed) closed();
}

- (void)offerRetry:(NSError *)error {
    self.keepsSessionOnCancel = NO;
    self.keepsLoginOnCancel = YES;
    [self countSignIn:@"failed" error:CountedError(error)];
    BOOL ours = [error.domain isEqualToString:PocketSteamErrorDomain];
    NSString *message = ours && error.code == PocketSteamErrorTimedOut
        ? @"Steam took too long to answer. Check that this device is online (Wi-Fi or mobile data), then try again."
        : ours && error.code == PocketSteamErrorMalformed
        ? @"Steam sent an answer Brighter Pocket couldn't read. Wait a moment, then try again."
        : ours && error.code < PocketSteamErrorNoServer
        ? @"Steam couldn't finish the sign-in just now. Wait a moment, then try again."
        : @"Brighter Pocket couldn't connect to Steam. Check that this device is online (Wi-Fi or mobile data), then try again.";
    [[self shown] showProblem:@"Can't Reach Steam" message:message detail:ErrorDetail(error) action:@"Try Again" handler:^{
        self.keepsLoginOnCancel = NO;
        [self start];
    }];
}

// The remembered login: log on, then start the game's session. A login Steam no longer accepts (it said so
// twice: SignInKept) is not used again by this sign-in, and the player is asked again. It stays in the keychain
// until another takes its place: if Steam was wrong about it, the next opening signs in.
- (void)logOnWithLogin:(NSDictionary *)login {
    [self say:@"Signing in to Steam…"];
    self.account = login[@"account"];
    self.login = login;
    // Over the game (no status line): the sheet at once, so the tap shows that it works.
    if (!self.status) [[self shown] showWaiting:@"Steam" text:@"Signing in with your kept sign-in…"];
    [self inBackground:^{
        NSDictionary *used = login;
        NSError *error = nil;
        PocketSteamClient *client = SignInKept(&used, ^{ [self onMain:^{ [self say:@"Steam is slow to answer. Trying again…"]; }]; }, &error);
        [self onMain:^{
            self.client = client;
            self.playingStateAwaited = NO;   // (a new connection: Steam says again)
            self.tookOver = NO;
            if (client) {
                self.login = used;
                [self startGameSession];
                return;
            }
            if (LoginRefused(error)) {
                self.refused = YES;
                self.login = nil;
                self.guardData = login[@"guardData"];
                self.guardAccount = login[@"account"];
                if (self.resume && !self.needsGame) [self startOffline:ExpiredText];
                else [self askForCredentials:ExpiredText];
            } else if (self.resume && !self.needsGame) {
                [self startKeepingLogin:used client:nil];
            } else {
                [self offerRetry:error];
            }
        }];
    }];
}

// Before the first download: the game is not here to be started without Steam.
- (BOOL)needsGame { return self.resume && PocketGetsGameFromSteam() && !PocketGameOnDevice(); }

- (void)startGameSession {
    PocketSteamClient *client = self.client;
    self.keepsSessionOnCancel = NO;
    // Steam says at logon whether the account plays on another device: wait a moment for it, or a game there
    // would be found only once this one had told Steam it plays, and Steam would end this session for it.
    if (!self.playingStateAwaited) {
        self.playingStateAwaited = YES;
        [self say:@"Checking your Steam account…"];
        [self inBackground:^{
            BOOL heard = [client awaitPlayingState:PlayingStateWait];
            uint32_t app = 0;
            BOOL elsewhere = [client playingElsewhere:&app];
            NSLog(@"[steam] before starting: %@%@", heard ? @"" : @"(no playing state from Steam) ",
                  elsewhere ? [NSString stringWithFormat:@"app %u runs on another device", app] : @"no other device plays");
            [self onMain:^{ [self startGameSession]; }];
        }];
        return;
    }
    // Another device plays on this account: starting here ends that game there, so ask first, as the Steam
    // client does. Not Now goes on into the game signed in, not playing: the game's login asks again.
    uint32_t elsewhere = 0;
    if (!self.playHere && [client playingElsewhere:&elsewhere]) {
        [self say:@"Brighter Shores is running on another device."];
        self.keepsSessionOnCancel = YES;
        dispatch_block_t playHere = ^{
            self.playHere = YES;
            [self startGameSession];
        };
        [[self shown] showChoice:ElsewhereTitle message:ElsewhereMessage(elsewhere) action:@"Play Here" handler:playHere];
        [self answerInSimulator:playHere];
        return;
    }
    // The player chose to play here: end the game on the other device as the Steam client does on confirm, and
    // wait until Steam says the account is free. Telling Steam this device plays is not enough: Steam keeps the
    // other device's game and ends this session.
    if (self.playHere && !self.tookOver && [client playingElsewhere:NULL]) {
        [self say:@"Closing the game on your other device…"];
        if (self.screen) [self.screen setBusy:YES];
        [self inBackground:^{
            NSError *error = nil;
            BOOL free = [client takeOverPlaying:&error];
            NSLog(@"[steam] play here: %@", free ? @"the other device's game ended" : @"the other device still plays");
            [self onMain:^{
                if (self.screen) [self.screen setBusy:NO];
                if (free) {
                    self.tookOver = YES;
                    [self startGameSession];
                    return;
                }
                if (!PlayingElsewhereError(error)) { [self offerRetry:error]; return; }
                self.keepsSessionOnCancel = YES;
                [[self shown] showProblem:@"Still Playing Elsewhere" message:StillElsewhereMessage detail:nil action:@"Try Again"
                                  handler:^{
                    self.tookOver = NO;
                    [self startGameSession];
                }];
            }];
        }];
        return;
    }
    [self say:@"Checking your Steam account…"];
    [self inBackground:^{
        NSError *error = nil;
        BOOL started = [client startGame:BrighterShoresAppID error:&error];
        [self onMain:^{
            if (started) {
                [self countSignIn:@"ok" error:nil];
                [self proceedWithClient:client];
                return;
            }
            if (PlayingElsewhereError(error)) {   // another device started playing meanwhile: ask
                self.playHere = NO;
                self.tookOver = NO;
                [self startGameSession];
                return;
            }
            if (!SteamAnswered(error) || SteamTrouble(error)) {
                // The sign-in worked: into the game with it, tried again as it plays. Nothing to ask the player.
                if (self.resume && !self.needsGame && self.login) [self startKeepingLogin:self.login client:client];
                else [self offerRetry:error];
                return;
            }
            [self countSignIn:@"failed" error:CountedError(error)];   // the account does not own the game
            NSString *who = client.personaName.length ? client.personaName : @"This Steam account";
            [[self shown] showProblem:@"Not on This Account"
                              message:[NSString stringWithFormat:@"%@ doesn't own Brighter Shores. Sign in with the Steam account that has "
                                                                 @"the game%@.", who, self.needsGame ? @"" : @", or play offline"]
                               detail:ErrorDetail(error) action:@"Use Another Account" handler:^{
                [client disconnect];
                ForgetLogin();
                self.login = nil;
                [self askForCredentials:nil];
            }];
        }];
    }];
}

// Not Now while another device plays: into the game signed in, not playing; its login asks again.
- (void)goOnNotPlaying {
    self.keepsSessionOnCancel = NO;
    NSLog(@"[steam] not now: the game stays on the other device; signed in here, not playing");
    [self countSignIn:@"ok" error:nil];
    [self proceedWithClient:self.client];
}
- (void)answerInSimulator:(dispatch_block_t)playHere {
    NSString *answer = SimulatorElsewhereAnswer();
    if (!answer) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(SimulatorAnswerDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!self.keepsSessionOnCancel) return;   // answered meanwhile
        NSLog(@"[steam] simulator: answering %@", answer);
        if ([answer isEqualToString:@"play-here"]) {
            self.keepsSessionOnCancel = NO;
            playHere();
        } else {
            [self goOnNotPlaying];
        }
    });
}

// Into the game with the session lent (playing here, or waiting while another device plays): before the game
// starts, brought to Steam's build first.
- (void)proceedWithClient:(PocketSteamClient *)client {
    if (!self.resume) { [self finishWithClient:client]; return; }
    [self dismissScreen];
    // The first download takes minutes, and the app may be closed in the middle of it: the sign-in works, so it is
    // kept now, not asked for again.
    NSDictionary *login = self.login;
    if (login && login != SimulatorLogin()) SaveLogin(WithAccount(login, client));
    PocketGameUpdateBeforeLaunch(client, ^PocketSteamClient *{ return [self onlineAgain]; }, self.presenter, ^{
        // An update takes minutes, and the phone may have been locked or another app in front meanwhile: iOS closes the
        // app's connections then. The game gets one that answers, or it would find itself signed out at its first login.
        [self inBackground:^{
            PocketSteamClient *online = [self onlineAgain];
            [self onMain:^{
                if (online) [self finishWithClient:online];
                else [self goOnWithoutSteam:self.login client:self.client];
            }];
        }];
    });
}

// Off the main thread: the client signed in for this start, or, when its connection has gone (the app left for a
// while, the network lost), a new one with the same login. nil while Steam is out of reach.
- (nullable PocketSteamClient *)onlineAgain {
    __block PocketSteamClient *client;
    __block NSDictionary *login;
    dispatch_sync(dispatch_get_main_queue(), ^{ client = self.client; login = self.login; });
    if ([client checkAlive:5]) return client;
    [self onMain:^{ [self say:@"Reconnecting to Steam…"]; }];
    BOOL played = client.startedGame;
    [client disconnect];   // the old connection first
    NSError *error = nil;
    PocketSteamClient *again = login ? SignInKept(&login, nil, &error) : nil;
    if (!again) {
        NSLog(@"[steam] not online again: %@ %ld", error.domain, (long)error.code);
        return nil;
    }
    // (Steam is told of the game as before; it refuses while another device plays, and the game's login asks then)
    if (played) {
        [again awaitPlayingState:PlayingStateWait];
        [again startGame:BrighterShoresAppID error:&error];
        if (PlayingElsewhereError(error)) ownSessionUntil = CFAbsoluteTimeGetCurrent() + OwnSessionEnds;
    }
    dispatch_sync(dispatch_get_main_queue(), ^{ self.client = again; self.login = login; });
    NSLog(@"[steam] online again before the game starts");
    return again;
}

- (void)askForCredentials:(nullable NSString *)problem { [self askForCredentials:problem detail:nil]; }
- (void)askForCredentials:(nullable NSString *)problem detail:(nullable NSString *)detail {
    if (!self.formCounted) {
        self.formCounted = YES;
        PocketAnalyticsEvent(@"app-signin-shown", nil);
    }
    [self say:@"Waiting for you to sign in to Steam…"];
    [[self shown] askForAccount:self.account problem:problem detail:detail submit:^(NSString *account, NSString *password) {
        [self signInAccount:account password:password];
    }];
}

- (void)signInAccount:(NSString *)account password:(NSString *)password {
    [self countSignIn:@"cancelled" error:nil];   // one still open is left for this one
    self.signInOpen = YES;
    self.guardWay = @"none";
    self.approvalWay = nil;
    self.account = account;
    if (self.guardAccount && [self.guardAccount caseInsensitiveCompare:account] != NSOrderedSame) {
        self.guardData = nil;   // another account's: this one gets its own
        self.guardAccount = nil;
    }
    [self say:@"Signing in to Steam…"];
    NSString *guardData = self.guardData;
    [self.client disconnect];
    self.client = nil;
    self.attempt++;   // a poll from an earlier sign-in stops
    self.polling = NO;
    [self inBackground:^{
        PocketSteamClient *client = NewClient();
        NSError *error = nil;
        if (![client connect:&error]) { [self onMain:^{ [self offerRetry:error]; }]; return; }
        PocketProto request = {0};
        pocket_proto_string(&request, 1, account.UTF8String);
        NSData *key = [client call:@"Authentication.GetPasswordRSAPublicKey#1" body:ProtoData(&request) error:&error];
        NSString *encrypted = key ? EncryptedPassword(SteamPassword(password), ProtoString(key, 1), ProtoString(key, 2)) : nil;
        if (!encrypted) {
            [self onMain:^{
                if (!key) { [self offerRetry:error]; return; }
                [self countSignIn:@"failed" error:@"key"];
                [self askForCredentials:@"Steam's answer couldn't be used. Wait a moment, then try again." detail:ErrorDetail(error)];
            }];
            return;
        }
        PocketProto details = {0}, begin = {0};
        pocket_proto_string(&details, 1, DeviceName.UTF8String);
        pocket_proto_uint(&details, 2, 1);                       // platform_type: SteamClient
        pocket_proto_uint(&details, 3, (uint64_t)(int64_t)-600);   // os_type: iOS
        pocket_proto_string(&begin, 1, DeviceName.UTF8String);
        pocket_proto_string(&begin, 2, account.UTF8String);
        pocket_proto_string(&begin, 3, encrypted.UTF8String);
        pocket_proto_uint(&begin, 4, ProtoNumber(key, 3));       // encryption_timestamp
        pocket_proto_uint(&begin, 5, 1);                         // remember_login
        pocket_proto_uint(&begin, 7, 1);                         // persistence: persistent
        pocket_proto_string(&begin, 8, "Client");                // website_id
        pocket_proto_message(&begin, 9, &details);
        if (guardData.length) pocket_proto_string(&begin, 10, guardData.UTF8String);
        pocket_proto_free(&details);
        NSData *session = [client call:@"Authentication.BeginAuthSessionViaCredentials#1" body:ProtoData(&begin) error:&error];
        [self onMain:^{
            self.client = client;
            self.playingStateAwaited = NO;   // (a new connection: Steam says again)
            self.tookOver = NO;
            if (!session) { [self signInRefused:error]; return; }
            self.clientID = ProtoNumber(session, 1);
            PocketField field;
            self.requestID = ProtoField(session, 2, &field) && field.wire == 2 ? [NSData dataWithBytes:field.data length:field.size] : nil;
            float interval = 5;
            if (ProtoField(session, 3, &field) && field.wire == 5) { uint32_t bits = (uint32_t)field.value; memcpy(&interval, &bits, 4); }
            self.interval = MIN(MAX(interval, 1), 10);
            self.steamID = ProtoNumber(session, 5);
            NSMutableSet<NSNumber *> *allowed = [NSMutableSet set];
            NSString *hint = nil;
            const uint8_t *position = session.bytes, *end = position + session.length;
            while (pocket_proto_next(&position, end, &field) == 1) {
                if (field.field != 4 || field.wire != 2) continue;
                NSData *confirmation = [NSData dataWithBytes:field.data length:field.size];
                [allowed addObject:@(ProtoNumber(confirmation, 1))];
                hint = hint ?: ProtoString(confirmation, 2);
            }
            [self confirmWith:allowed hint:hint];
        }];
    }];
}

- (void)signInRefused:(NSError *)error {
    [self countSignIn:@"failed" error:CountedError(error)];
    if (![error.domain isEqualToString:PocketSteamErrorDomain] || error.code >= PocketSteamErrorNoServer) { [self offerRetry:error]; return; }
    if (error.code == ResultInvalidPassword)
        [self askForCredentials:@"That account name or password isn't right. Use your Steam account name, not your email address, "
                                @"then check the password and try again."];
    else if (error.code == ResultRateLimitExceeded)
        [self askForCredentials:@"Too many sign-in attempts. Wait about 30 minutes, then try again." detail:ErrorDetail(error)];
    else if (error.code == ResultAccessDenied)
        [self askForCredentials:@"Steam turned this sign-in down. Check the account name, then try again." detail:ErrorDetail(error)];
    else [self askForCredentials:@"Steam didn't accept the sign-in. Try again in a moment." detail:ErrorDetail(error)];
}

// Steam Guard: a code typed here, or the sign-in approved in the Steam Mobile app (or by email),
// whichever Steam allows; approval is polled for while a code may still be typed.
- (void)confirmWith:(NSSet<NSNumber *> *)allowed hint:(nullable NSString *)hint {
    BOOL approve = [allowed containsObject:@(GuardDeviceConfirmation)] || [allowed containsObject:@(GuardEmailConfirmation)];
    GuardType code = [allowed containsObject:@(GuardDeviceCode)] ? GuardDeviceCode
                   : [allowed containsObject:@(GuardEmailCode)] ? GuardEmailCode : 0;
    BOOL nothingToAsk = [allowed containsObject:@(GuardNone)] || [allowed containsObject:@(GuardMachineToken)] || !allowed.count;
    // Approved rather than typed (the counts' guard): in the Steam Mobile app, or by email.
    self.approvalWay = nothingToAsk ? nil : [allowed containsObject:@(GuardDeviceConfirmation)] ? @"app"
                     : [allowed containsObject:@(GuardEmailConfirmation)] ? @"email" : nil;
    if (approve || nothingToAsk) [self pollForApproval];
    if (code) { [self askForCode:code hint:hint approve:approve problem:nil]; return; }
    if (nothingToAsk) { [self say:@"Signing in to Steam…"]; [self.screen setBusy:YES]; return; }
    [[self shown] waitForApprovalInApp:[allowed containsObject:@(GuardDeviceConfirmation)] back:^{
        self.polling = NO;
        [self countSignIn:@"cancelled" error:nil];
        [self askForCredentials:nil];
    }];
}

- (void)askForCode:(GuardType)type hint:(nullable NSString *)hint approve:(BOOL)approve problem:(nullable NSString *)problem {
    [self say:@"Waiting for your Steam Guard code…"];
    [[self shown] askForCodeEmailedTo:type == GuardEmailCode ? (hint ?: @"") : nil approve:approve problem:problem submit:^(NSString *code) {
        [self submitCode:code type:type hint:hint approve:approve];
    } back:^{
        self.polling = NO;
        [self countSignIn:@"cancelled" error:nil];
        [self askForCredentials:nil];
    }];
}

- (void)submitCode:(NSString *)code type:(GuardType)type hint:(nullable NSString *)hint approve:(BOOL)approve {
    [self say:@"Checking the code…"];
    PocketSteamClient *client = self.client;
    uint64_t clientID = self.clientID, steamID = self.steamID;
    [self inBackground:^{
        PocketProto update = {0};
        pocket_proto_uint(&update, 1, clientID);
        pocket_proto_fixed64(&update, 2, steamID);
        pocket_proto_string(&update, 3, code.UTF8String);
        pocket_proto_uint(&update, 4, type);
        NSError *error = nil;
        NSData *accepted = [client call:@"Authentication.UpdateAuthSessionWithSteamGuardCode#1" body:ProtoData(&update) error:&error];
        [self onMain:^{
            if (self.finished) return;
            if (accepted) {
                self.guardWay = type == GuardEmailCode ? @"email" : @"code";
                [self say:@"Signing in to Steam…"];
                [self pollForApproval];
                return;
            }
            BOOL wrong = [error.domain isEqualToString:PocketSteamErrorDomain] &&
                         (error.code == ResultInvalidLoginAuthCode || error.code == ResultTwoFactorCodeMismatch);
            if (wrong) {
                // Counted as a failure, and the same sign-in goes on with another code.
                self.guardWay = type == GuardEmailCode ? @"email" : @"code";
                [self countSignIn:@"failed" error:@(error.code)];
                self.signInOpen = YES;
            }
            if (wrong) [self askForCode:type hint:hint approve:approve problem:type == GuardDeviceCode
                ? @"That code isn't right. Type the code the Steam Mobile app shows now; it changes every 30 seconds."
                : @"That code isn't right. Check the latest email from Steam and type its code."];
            else [self signInRefused:error];
        }];
    }];
}

// Ask Steam whether the sign-in is done, every interval it named, until it hands out the tokens.
- (void)pollForApproval {
    if (self.polling) return;
    self.polling = YES;
    PocketSteamClient *client = self.client;
    NSData *requestID = self.requestID;
    NSTimeInterval interval = self.interval;
    NSUInteger attempt = self.attempt;
    BOOL (^current)(void) = ^BOOL { return self.attempt == attempt && self.polling && !self.finished; };
    [self inBackground:^{
        uint64_t clientID = self.clientID;
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:ApprovalTimeout];
        while (current() && deadline.timeIntervalSinceNow > 0) {
            PocketProto poll = {0};
            pocket_proto_uint(&poll, 1, clientID);
            pocket_proto_bytes(&poll, 2, requestID.bytes, requestID.length);
            NSError *error = nil;
            NSData *status = [client call:@"Authentication.PollAuthSessionStatus#1" body:ProtoData(&poll) error:&error];
            if (!status) {
                [self onMain:^{
                    if (!current()) return;
                    self.polling = NO;
                    [self countSignIn:@"failed" error:CountedError(error)];
                    [self askForCredentials:@"The sign-in didn't finish. Sign in again." detail:ErrorDetail(error)];
                }];
                return;
            }
            if (ProtoNumber(status, 1)) clientID = ProtoNumber(status, 1);   // new_client_id
            NSString *refreshToken = ProtoString(status, 3);
            if (refreshToken.length) {
                NSString *account = ProtoString(status, 6) ?: self.account;
                NSString *guardData = ProtoString(status, 7) ?: self.guardData;   // (only ever this account's: signInAccount)
                [self onMain:^{
                    if (!current()) return;
                    self.polling = NO;
                    if ([self.guardWay isEqualToString:@"none"] && self.approvalWay) self.guardWay = self.approvalWay;
                    NSMutableDictionary *login = [@{@"account": account, @"refreshToken": refreshToken} mutableCopy];
                    if (guardData.length) login[@"guardData"] = guardData;
                    self.login = login;   // kept once its session is lent (finishWithClient:)
                    [self.screen setBusy:YES];
                    [self logOnSignedIn:login];
                }];
                return;
            }
            [NSThread sleepForTimeInterval:interval];
        }
        [self onMain:^{
            if (!current()) return;
            self.polling = NO;
            [self countSignIn:@"failed" error:@"approval-timeout"];
            [self askForCredentials:@"The sign-in waited too long for your approval. Sign in again, then approve it within 5 minutes."];
        }];
    }];
}

// Freshly signed in: log on with the new token on the connection already open, or on a new
// one if that one dropped (iOS closes it while the app is in the background, as when the
// player fetched the Steam Guard code from another app).
- (void)logOnSignedIn:(NSDictionary *)login {
    [self say:@"Signing in to Steam…"];
    PocketSteamClient *client = self.client;
    [self inBackground:^{
        NSError *error = nil;
        BOOL online = [client logOnAccount:login[@"account"] refreshToken:login[@"refreshToken"] error:&error];
        if (!online && [error.domain isEqualToString:PocketSteamErrorDomain] &&
            (error.code == PocketSteamErrorConnection || error.code == PocketSteamErrorTimedOut))
            online = [client connect:&error] && [client logOnAccount:login[@"account"] refreshToken:login[@"refreshToken"] error:&error];
        [self onMain:^{
            if (online) [self startGameSession];
            else [self offerRetry:error];
        }];
    }];
}
@end

BOOL PocketSteamPrepareLaunch(NSString *profile, UIViewController *presenter, UILabel *status, dispatch_block_t resume) {
    static PocketSteamLaunch *running;
    PocketAppUpdatesCheck();   // Brighter Pocket's own: said at the main menu (PocketSteamGameReady)
    if (![profile isEqualToString:SteamProfile] || launchSettled) return NO;
    if (running) return YES;   // a sign-in is already on screen
    running = [PocketSteamLaunch new];
    running.presenter = presenter;
    running.status = status;
    running.cancelTitle = @"Not Now";
    running.resume = ^{
        running = nil;
        resume();
    };
    [running start];
    return YES;
}

__attribute__((visibility("default"), used)) void PocketSteamGameReady(UIViewController *presenter) {
    static BOOL offered;
    // A new Brighter Pocket, said after any sign-in offered here (that sheet first; it waits for it).
    dispatch_async(dispatch_get_main_queue(), ^{ PocketAppUpdatesGameReady(presenter); });
    PocketSteamState state = PocketSteamCurrentState(NULL);
    // Signed in, signing in, or a kept login waiting for Steam to answer: nothing to offer.
    if (offered || BridgeAccount(NULL, NULL, 0) || state == PocketSteamStateConnecting || state == PocketSteamStateUnreachable) return;
    offered = YES;
    NSLog(@"[steam] the game is at its main menu without Steam: offering the sign-in");
    PocketSteamSignInAgain(presenter);
}

__attribute__((visibility("default"), used)) void PocketSteamSignInAgain(UIViewController *presenter) {
    static PocketSteamLaunch *again;
    if (again) return;   // already on screen
    again = [PocketSteamLaunch new];
    again.presenter = presenter;
    again.cancelTitle = @"Not Now";
    // Unreachable: the kept login again (Try again); otherwise the account is asked for, so
    // another one can be chosen.
    again.askFirst = PocketSteamCurrentState(NULL) != PocketSteamStateUnreachable;
    // No resume: that is for before the game. With one (up to 0.9.7), a sign-in over the running game went the way of
    // a launch: the session waited until a game update had downloaded, unseen, and the update took the place of the
    // game that ran.
    again.closed = ^{ again = nil; };
    signingInOver = YES;
    [again start];
}

// Signs out now (the in-game settings' Sign Out of Steam): the kept login is forgotten and the
// lent session ends, so the next sign-in starts clean, with any account. The game keeps running;
// what it already holds from its servers stays until it next asks Steam. Main thread.
__attribute__((visibility("default"), used)) void PocketSteamEndSession(void) {
    ForgetLogin();
    os_unfair_lock_lock(&sessionLock);
    PocketSteamClient *client = gameSession;
    gameSession = nil;
    lentSteamID = 0;
    lentPersona = nil;
    lentLogin = nil;
    os_unfair_lock_unlock(&sessionLock);
    [client disconnect];
    NSLog(@"[steam] signed out by the player; the kept login is forgotten");
    PocketAnalyticsEvent(@"app-signout", nil);
    SetState(PocketSteamStateOff, @"Signed out of Steam.");
}

void PocketSteamCloseSession(void) {
    signingInOver = YES;   // (not made again)
    [CurrentSession() disconnect];
}

NSString *PocketSteamSignOut(void) {
    BOOL kept = LoadLogin() != nil;
    ForgetLogin();
    return kept ? @"Signed out of Steam. The next launch of Brighter Shores asks for a sign-in."
                : @"No Steam sign-in is kept on this device.";
}
