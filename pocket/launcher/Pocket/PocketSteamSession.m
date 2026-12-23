// The Steam session lent to the game (PocketSteamSession.h).
#import "PocketSteamSession.h"
#import "PocketGameUpdates.h"
#import "PocketInstalledGame.h"
#import "PocketProto.h"
#import "PocketSteamLogin.h"
#import "PocketSteamPlaying.h"
#import <UIKit/UIKit.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <string.h>

// --- the session lent to the game -------------------------------------------------------------
// The account stays lent for the whole run once signed in. Its connection may drop or die
// quietly (iOS closes the app's sockets while it is in the background, and a network change
// strands them): a ping every KeepaliveInterval, and one as the app comes back, finds that out,
// and the connection is made again with the kept login, before the game next asks for a ticket.
// A ticket Steam does not acknowledge counts as such a drop too.
static const NSTimeInterval KeepaliveInterval = 30, KeepaliveWait = 5;
static os_unfair_lock sessionLock = OS_UNFAIR_LOCK_INIT;
// (these four under the lock)
static PocketSteamClient *gameSession;
static uint64_t lentSteamID;
static NSString *lentPersona;
static NSDictionary *lentLogin;   // the login the lent session signed in with: its reconnects use it
static _Atomic bool leftAlone;   // a sign-in again is under way over the game, or the app closes: the lent session is not made again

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
PocketSteamClient *PocketSteamNewClient(void) {
    PocketSteamClient *client = [PocketSteamClient new];
    client.loginID = DeviceLoginID();
    return client;
}

PocketSteamClient *PocketSteamLentSession(void) {
    os_unfair_lock_lock(&sessionLock);
    PocketSteamClient *client = gameSession;
    os_unfair_lock_unlock(&sessionLock);
    return client;
}
// Under the lock. The account from the login kept while client has not signed in yet (Steam out of reach).
static void SetLent(PocketSteamClient *client, NSDictionary *login) {
    gameSession = client;
    lentSteamID = client.accountID ?: strtoull([login[@"steamID"] UTF8String] ?: "0", NULL, 10);
    lentPersona = client.personaName.length ? client.personaName : login[@"persona"];
    lentLogin = login;
}
void PocketSteamLend(PocketSteamClient *client, NSDictionary *login) {
    os_unfair_lock_lock(&sessionLock);
    PocketSteamClient *before = gameSession;
    SetLent(client, login);
    os_unfair_lock_unlock(&sessionLock);
    if (before != client) [before disconnect];
}
void PocketSteamLeaveSessionAlone(BOOL alone) { leftAlone = alone; }

static const NSTimeInterval OwnSessionEnds = 75;   // Steam ends a session whose connection died after 60 s
static _Atomic double ownSessionUntil;
void PocketSteamOwnSessionLingers(void) { ownSessionUntil = CFAbsoluteTimeGetCurrent() + OwnSessionEnds; }
BOOL PocketSteamOwnSessionLingering(void) { return CFAbsoluteTimeGetCurrent() < ownSessionUntil; }

// --- what the player sees of it (the in-game settings show it; PocketSteamSession.h) ----------
static os_unfair_lock statusLock = OS_UNFAIR_LOCK_INIT;
static PocketSteamState sessionState = PocketSteamStateOff;
static NSString *sessionText = @"Not signed in to Steam.";

static NSString *ResultReason(int result) {
    switch (result) {
    case PocketSteamResultLoggedInElsewhere: return @"the game started on another device";
    case PocketSteamResultLogonSessionReplaced: return @"another sign-in of the account replaced this one";
    case PocketSteamResultTryAnotherCM: return @"Steam is down for maintenance";
    default: return [NSString stringWithFormat:@"Steam ended the session (error %d)", result];
    }
}
void PocketSteamSetState(PocketSteamState state, NSString *text) {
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
void PocketSteamSetSignedIn(PocketSteamClient *client) {
    NSString *persona = client.personaName.length ? client.personaName : @"your account";
    uint32_t app = 0;
    if ([client playingElsewhere:&app] && !PocketSteamOwnSessionLingering())
        PocketSteamSetState(PocketSteamStateWarning, [NSString stringWithFormat:@"Signed in to Steam as %@. %@ is running on another device.",
                                           persona, app && app != PocketGameAppID ? @"A game" : @"Brighter Shores"]);
    else
        PocketSteamSetState(PocketSteamStateSignedIn, [NSString stringWithFormat:@"Signed in to Steam as %@.", persona]);
}

PocketSteamState PocketSteamCurrentState(NSString **text) {
    os_unfair_lock_lock(&statusLock);
    PocketSteamState state = sessionState;
    if (text) *text = sessionText;
    os_unfair_lock_unlock(&statusLock);
    return state;
}

// What Steam answered to a sign-in (an EResult; not a connection that failed), and whether it said no to the

NSString *const PocketSteamSignInAgainText = @"Steam needs you to sign in again. Open Settings and choose Sign In to Steam.";
NSString *const PocketSteamUnreachableText = @"Can't reach Steam right now. Brighter Pocket keeps trying; check the connection.";


// Signs in with a kept login, each try on a new connection; nil with the last error if none came through.
// Trouble of Steam's own (a server busy or going down, no answer) is tried again, on another server. A refusal
// counts only once Steam repeats it, to the newest login kept (it may have been renewed since): one alone used to
// say the player was signed out, when opening the app again signed in. login: the one to use, then the one that
// worked. waiting runs before each further try. Off the main thread.
static const NSTimeInterval KeptLoginPatience = 20;
static const int KeptLoginTries = 4;
PocketSteamClient *PocketSteamSignInKept(NSDictionary *__strong *login, void (^waiting)(void), NSError **error) {
    NSDate *started = [NSDate date];
    NSError *failure = nil;
    BOOL refused = NO;
    for (int attempt = 1;; attempt++) {
        PocketSteamClient *client = PocketSteamNewClient();
        failure = nil;
        if ([client connect:&failure] && [client logOnAccount:(*login)[@"account"] refreshToken:(*login)[@"refreshToken"] error:&failure])
            return client;
        [client disconnect];
        BOOL refusedNow = PocketSteamLoginRefused(failure);
        NSLog(@"[steam] sign-in with the kept login, try %d: %@ %ld", attempt, failure.domain, (long)failure.code);
        BOOL offline = PocketSteamFailed(failure, PocketSteamErrorNoServer);
        BOOL wait = PocketSteamAnswered(failure) && pocket_steam_logon_answer((int)failure.code) == POCKET_STEAM_LOGON_WAIT;
        if ((refusedNow && refused) || offline || wait || attempt == KeptLoginTries ||
            [NSDate.date timeIntervalSinceDate:started] > KeptLoginPatience) break;
        if (refusedNow) {
            refused = YES;
            NSDictionary *newest = PocketLoginKept();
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
PocketSteamClient *PocketSteamOnlineSession(void) {
    static NSLock *reconnecting;
    static int failures;              // in a row; under the lock, as is
    static CFAbsoluteTime refusedAt;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ reconnecting = [NSLock new]; });
    [reconnecting lock];
    PocketSteamClient *client = PocketSteamLentSession();
    BOOL wasRefused = PocketSteamCurrentState(NULL) == PocketSteamStateSignInNeeded;
    if (client && !client.online && !leftAlone && (!wasRefused || CFAbsoluteTimeGetCurrent() - refusedAt > RefusedLoginAgain)) {
        int ended = client.loggedOffResult;
        BOOL played = client.startedGame;
        if (!wasRefused && failures < 2)
            PocketSteamSetState(PocketSteamStateConnecting, ended ? [NSString stringWithFormat:@"Signing in to Steam again: %@.", ResultReason(ended)]
                                                       : @"Reconnecting to Steam…");
        os_unfair_lock_lock(&sessionLock);
        NSDictionary *login = lentLogin;
        os_unfair_lock_unlock(&sessionLock);
        [client disconnect];   // the old connection first
        NSError *error = nil;
        PocketSteamClient *fresh = login ? PocketSteamSignInKept(&login, nil, &error) : nil;
        BOOL online = NO, playing = NO;
        if (fresh) {
            [fresh awaitPlayingState];
            // Another device plays: this session waits signed in, not playing (telling Steam it plays would
            // have Steam end it again), until the game here next logs in and the player chooses Play Here.
            playing = [fresh startGame:PocketGameAppID error:&error];
            online = playing || PocketSteamFailed(error, PocketSteamErrorPlayingElsewhere);
        }
        if (online) {
            failures = 0;
            // The game played here when the connection died, and Steam did not say that another device took over:
            // from another network, what still plays is this device's own last session, for a minute.
            if (played && !playing && !ended) PocketSteamOwnSessionLingers();
            // Only if nothing replaced the session meanwhile (a sign-in again from the settings).
            os_unfair_lock_lock(&sessionLock);
            BOOL current = gameSession == client;
            if (current) SetLent(fresh, login);
            PocketSteamClient *lent = gameSession;
            os_unfair_lock_unlock(&sessionLock);
            if (!current) [fresh disconnect];
            client = lent;
            NSLog(@"[steam] signed in again with the kept login%@",
                  playing ? @"" : @" (Brighter Shores runs on another device: not playing here)");
            PocketSteamSetSignedIn(client);
            if (current) dispatch_async(dispatch_get_main_queue(), ^{ PocketBuildsSessionReady(); });
            if (current && !playing && ended == PocketSteamResultLoggedInElsewhere) PocketSteamTakenOver(client);
        } else {
            failures++;
            NSLog(@"[steam] the session could not be made again, %d in a row (%@ %ld)", failures, error.domain ?: @"no kept login", (long)error.code);
            [fresh disconnect];
            if (!login || PocketSteamLoginRefused(error)) {
                refusedAt = CFAbsoluteTimeGetCurrent();
                PocketSteamSetState(PocketSteamStateSignInNeeded, PocketSteamSignInAgainText);
            } else {
                if (failures > 1) PocketSteamSetState(PocketSteamStateUnreachable, PocketSteamUnreachableText);
                // (then every KeepaliveInterval)
                if (failures < 5) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * failures * NSEC_PER_SEC)),
                                                 dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ PocketSteamCheckSession(); });
            }
        }
    }
    [reconnecting unlock];
    return client.online ? client : nil;
}

// Every KeepaliveInterval, and as the app comes back to the front: is the lent session still
// answering? If not, it is made again now, not when the player next signs in to the game.
void PocketSteamCheckSession(void) {
    static _Atomic bool checking;
    if (atomic_exchange(&checking, true)) return;
    PocketSteamClient *client = PocketSteamLentSession();
    if (client && !leftAlone) {
        if ([client checkAlive:KeepaliveWait]) PocketSteamSetSignedIn(client);
        else PocketSteamOnlineSession();
    }
    atomic_store(&checking, false);
}
void PocketSteamKeepSessionAlive(void) {
    static dispatch_source_t timer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
        timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(KeepaliveInterval * NSEC_PER_SEC)),
                                  (uint64_t)(KeepaliveInterval * NSEC_PER_SEC), NSEC_PER_SEC);
        dispatch_source_set_event_handler(timer, ^{ PocketSteamCheckSession(); });
        dispatch_resume(timer);
        // Another device starting or stopping the game is said at once, not at the next check.
        [NSNotificationCenter.defaultCenter addObserverForName:PocketSteamPlayingStateNotification object:nil queue:nil
                                                    usingBlock:^(NSNotification *note) {
            PocketSteamClient *client = note.object;
            if (client != PocketSteamLentSession() || !client.online) return;
            PocketSteamSetSignedIn(client);
            // This device's own last session has ended: this one plays now.
            if (!client.playing && ![client playingElsewhere:NULL] && PocketSteamOwnSessionLingering())
                dispatch_async(queue, ^{ if ([client startGame:PocketGameAppID error:NULL]) PocketSteamSetSignedIn(client); });
        }];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil
                                                    usingBlock:^(__unused NSNotification *note) { dispatch_async(queue, ^{ PocketSteamCheckSession(); }); }];
    });
}
int PocketSteamLentAccount(uint64_t *steamID, char *name, size_t size) {
    os_unfair_lock_lock(&sessionLock);
    uint64_t account = gameSession ? lentSteamID : 0;
    NSString *persona = lentPersona;
    os_unfair_lock_unlock(&sessionLock);
    if (!account) return 0;
    if (steamID) *steamID = account;
    if (name && size) strlcpy(name, persona.UTF8String ?: "", size);
    return 1;
}

// A refresh token lasts months, not for ever: on each sign-in Steam is asked for a fresh one, as
// the Steam client asks (Authentication.GenerateAccessTokenForApp with renewal allowed); it
// replaces the kept one when Steam gives one, so a kept login does not go stale unseen. The
// environment's login (the simulator) is never kept.
void PocketSteamRenewKeptLogin(PocketSteamClient *client) {
    os_unfair_lock_lock(&sessionLock);
    NSDictionary *login = gameSession == client ? lentLogin : nil;
    os_unfair_lock_unlock(&sessionLock);
    if (!login || login == PocketLoginOfSimulator() || !client.steamID) return;
    PocketProto request = {0};
    pocket_proto_string(&request, 1, [login[@"refreshToken"] UTF8String]);
    pocket_proto_fixed64(&request, 2, client.steamID);
    pocket_proto_uint(&request, 3, 1);   // renewal_type: allow
    NSError *error = nil;
    NSData *reply = [client call:@"Authentication.GenerateAccessTokenForApp#1" body:PocketProtoData(&request) error:&error];
    NSString *renewed = PocketProtoString(reply, 2);
    if (renewed.length && ![renewed isEqualToString:login[@"refreshToken"]]) {
        NSMutableDictionary *kept = [login mutableCopy];
        kept[@"refreshToken"] = renewed;
        NSDictionary *saved = PocketLoginKeep(kept, client);
        os_unfair_lock_lock(&sessionLock);
        if (lentLogin == login) lentLogin = saved;
        os_unfair_lock_unlock(&sessionLock);
        NSLog(@"[steam] the kept login was renewed");
    } else if (!reply) {
        NSLog(@"[steam] the kept login was not renewed (%@ %ld)", error.domain, (long)error.code);
    }
}

// --- its end ------------------------------------------------------------------------------------
static _Atomic BOOL signedOut;

BOOL PocketSteamSignedOut(void) { return signedOut; }

void PocketSteamEndSession(void) {
    signedOut = YES;
    PocketLoginForget();
    PocketSteamLend(nil, nil);
    NSLog(@"[steam] signed out by the player; the kept login is forgotten");
    PocketSteamSetState(PocketSteamStateOff, @"Signed out of Steam.");
}
void PocketSteamCloseSession(void) {
    PocketSteamLeaveSessionAlone(YES);
    [PocketSteamLentSession() disconnect];
}
