// Signing in to Steam on the device, before the game starts or over it (PocketSteamLaunch.h).
//
// The account's password goes to Steam's authentication service only (PocketSteamPassword.h); Steam Guard is answered
// with a code or by approving the sign-in in the Steam Mobile app. What is kept is Steam's refresh token, in this
// device's keychain (PocketSteamLogin.h), and with it each launch signs in without asking. The session is then lent to
// the game (PocketSteamSession.h).
#import "PocketSteamLaunch.h"
#import "PocketAppUpdates.h"
#import "PocketGameUpdates.h"
#import "PocketInstalledGame.h"
#import "PocketProto.h"
#import "PocketSignInViewController.h"
#import "PocketSteamClient.h"
#import "PocketSteamLogin.h"
#import "PocketSteamPassword.h"
#import "PocketSteamPlaying.h"
#import "PocketSteamSession.h"
#import "PocketTheme.h"
#include <string.h>

static NSString *const SteamProfile = @"brighter-shores";
static const NSTimeInterval ApprovalTimeout = 300;

typedef NS_ENUM(uint64_t, GuardType) {   // EAuthSessionGuardType
    GuardNone = 1,
    GuardEmailCode = 2,
    GuardDeviceCode = 3,
    GuardDeviceConfirmation = 4,
    GuardEmailConfirmation = 5,
    GuardMachineToken = 6,   // this device's earlier sign-in (guardData) stands for the code
};

// Main thread.
static BOOL launchSettled;      // signed in, or chose to play offline, this run
static NSString *menuProblem;   // why the sign-in offered at the main menu asks (an expired login)
NSString *const PocketSteamExpiredText = @"Your Steam sign-in has expired. Sign in again to keep playing online.";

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
// What Try Again does while the credentials the player typed are tried: the same once more. nil: the start again.
@property(nonatomic, copy, nullable) dispatch_block_t again;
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
        [weakSelf finishWithClient:nil];
    }];
    self.screen = screen;
    [PocketTopOf(self.presenter) presentViewController:screen animated:YES completion:nil];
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
    if (PocketSteamAnswered(error)) return [NSString stringWithFormat:@"Code for support: Steam error %ld", (long)error.code];
    return error ? [NSString stringWithFormat:@"Code for support: %@ %ld", error.domain, (long)error.code] : nil;
}

- (void)start {
    [self.client disconnect];
    self.client = nil;
#if TARGET_OS_SIMULATOR
    // tools/run_simulator.py --env POCKET_STEAM_SIGN_IN=1: the game starts signed out, and the sign-in offered at its
    // main menu goes through with the login named in the environment, as if the player had typed theirs.
    if (NSProcessInfo.processInfo.environment[@"POCKET_STEAM_SIGN_IN"].length && PocketLoginOfSimulator()) {
        if (self.resume) { [self startOffline:nil]; return; }
        self.askFirst = NO;
    }
#endif
    if (self.askFirst) {
        self.askFirst = NO;
        self.account = PocketLoginKept()[@"account"];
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
    NSDictionary *login = self.login ?: self.refused ? nil : PocketLoginOfSimulator() ?: PocketLoginKept();
    // Before the game, with nothing to sign in with: the game first, the sign-in at its main menu. (No game
    // yet: Steam is where it comes from, so the sign-in comes first.)
    if (!login && self.resume && !self.needsGame) { [self startOffline:nil]; return; }
    PocketSteamSetState(PocketSteamStateConnecting, @"Signing in to Steam…");
    if (login) [self logOnWithLogin:login];
    else [self askForCredentials:nil];
}

// Before the game: it starts offline now (a build downloaded earlier still goes in place first),
// and the sign-in is offered at its main menu, with problem saying why if there is one.
- (void)startOffline:(nullable NSString *)problem {
    menuProblem = problem;
    PocketSteamSetState(problem ? PocketSteamStateSignInNeeded : PocketSteamStateOff,
             problem ? PocketSteamSignInAgainText : @"Not signed in to Steam.");
    NSLog(@"[steam] starting the game offline; the sign-in is offered at its main menu");
    PocketGameUpdateBeforeLaunch(nil, nil, self.presenter, ^{ [self finishWithClient:nil]; });
}

// Before the game, Steam out of reach with a kept login: the game starts offline now, and the
// keepalive signs in with the login as soon as Steam answers. The game has the account from its
// start, as the login keeps it, and a login to its servers waits for Steam (PocketSteamPlaying.m).
- (void)startKeepingLogin:(NSDictionary *)login client:(nullable PocketSteamClient *)client {
    PocketGameUpdateBeforeLaunch(nil, nil, self.presenter, ^{ [self goOnWithoutSteam:login client:client]; });
}
- (void)goOnWithoutSteam:(NSDictionary *)login client:(nullable PocketSteamClient *)client {
    [client disconnect];
    // (one that is offline: PocketSteamOnlineSession makes it again)
    PocketSteamLend(client && !client.online ? client : PocketSteamNewClient(), PocketLoginKeep(login, client));
    PocketSteamSetState(PocketSteamStateUnreachable, PocketSteamUnreachableText);
    PocketSteamKeepSessionAlive();
    PocketSteamTestTicketLater();
    NSLog(@"[steam] Steam out of reach; the game starts and the kept login is tried again");
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ PocketSteamCheckSession(); });
    [self settle];
}

- (void)finishWithClient:(nullable PocketSteamClient *)client {
    PocketSteamLeaveSessionAlone(NO);
    [self dismissScreen];
    if (client) {
        // (the login kept only now that it works; one lent before, by a sign-in again over the game, ends)
        PocketSteamLend(client, self.login ? PocketLoginKeep(self.login, client) : nil);
        NSLog(@"[steam] signed in; the game's session is ready");
        PocketSteamSetSignedIn(client);
        PocketSteamTestTicketLater();
        PocketSteamKeepSessionAlive();
        if (!self.resume) PocketBuildsSessionReady();   // while the game runs; before it, the launch checked
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ PocketSteamRenewKeptLogin(client); });
    } else {
        [self.client disconnect];
        PocketSteamClient *current = PocketSteamLentSession();
        NSLog(@"[steam] %@", current ? @"the sign-in again was left; the session stays as it was" : @"playing offline");
        if (!current && PocketSteamCurrentState(NULL) != PocketSteamStateSignInNeeded) PocketSteamSetState(PocketSteamStateOff, @"Playing offline: not signed in to Steam.");
        else dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ PocketSteamCheckSession(); });
    }
    [self settle];
}
- (void)settle {
    self.finished = YES;
    self.again = nil;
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
    NSString *message = PocketSteamFailed(error, PocketSteamErrorTimedOut)
        ? @"Steam took too long to answer. Check that this device is online (Wi-Fi or mobile data), then try again."
        : PocketSteamFailed(error, PocketSteamErrorMalformed)
        ? @"Steam sent an answer Brighter Pocket couldn't read. Wait a moment, then try again."
        : PocketSteamAnswered(error)
        ? @"Steam couldn't finish the sign-in just now. Wait a moment, then try again."
        : @"Brighter Pocket couldn't connect to Steam. Check that this device is online (Wi-Fi or mobile data), then try again.";
    [[self shown] showProblem:@"Can't Reach Steam" message:message detail:ErrorDetail(error) action:@"Try Again" handler:^{
        self.keepsLoginOnCancel = NO;
        dispatch_block_t again = self.again;
        if (again) again();
        else [self start];
    }];
}

// The remembered login: log on, then start the game's session. A login Steam no longer accepts (it said so
// twice: PocketSteamSignInKept) is not used again by this sign-in, and the player is asked again. It stays in the keychain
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
        PocketSteamClient *client = PocketSteamSignInKept(&used, ^{ [self onMain:^{ [self say:@"Steam is slow to answer. Trying again…"]; }]; }, &error);
        [self onMain:^{
            self.client = client;
            self.playingStateAwaited = NO;   // (a new connection: Steam says again)
            self.tookOver = NO;
            if (client) {
                self.login = used;
                [self startGameSession];
                return;
            }
            if (PocketSteamLoginRefused(error)) {
                self.refused = YES;
                self.login = nil;
                self.guardData = login[@"guardData"];
                self.guardAccount = login[@"account"];
                if (self.resume && !self.needsGame) [self startOffline:PocketSteamExpiredText];
                else [self askForCredentials:PocketSteamExpiredText];
            } else if (self.resume && !self.needsGame) {
                [self startKeepingLogin:used client:nil];
            } else {
                [self offerRetry:error];
            }
        }];
    }];
}

// Before the first download: the game is not here to be started without Steam.
- (BOOL)needsGame { return self.resume && !PocketGameOnDevice(); }

- (void)startGameSession {
    PocketSteamClient *client = self.client;
    self.keepsSessionOnCancel = NO;
    // Steam says at logon whether the account plays on another device: wait a moment for it, or a game there
    // would be found only once this one had told Steam it plays, and Steam would end this session for it.
    if (!self.playingStateAwaited) {
        self.playingStateAwaited = YES;
        [self say:@"Checking your Steam account…"];
        [self inBackground:^{
            BOOL heard = [client awaitPlayingState];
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
        [[self shown] showChoice:PocketElsewhereTitle message:PocketElsewhereText(elsewhere) action:@"Play Here" handler:playHere];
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
                if (!PocketSteamPlaysElsewhere(error)) { [self offerRetry:error]; return; }
                self.keepsSessionOnCancel = YES;
                [[self shown] showProblem:@"Still Playing Elsewhere" message:PocketStillElsewhereText detail:nil action:@"Try Again"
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
        BOOL started = [client startGame:PocketGameAppID error:&error];
        [self onMain:^{
            if (started) {
                [self proceedWithClient:client];
                return;
            }
            if (PocketSteamPlaysElsewhere(error)) {   // another device started playing meanwhile: ask
                self.playHere = NO;
                self.tookOver = NO;
                [self startGameSession];
                return;
            }
            if (!PocketSteamAnswered(error) || PocketSteamInTrouble(error)) {
                // The sign-in worked: into the game with it, tried again as it plays. Nothing to ask the player.
                if (self.resume && !self.needsGame && self.login) [self startKeepingLogin:self.login client:client];
                else [self offerRetry:error];
                return;
            }
            // (the account does not own the game)
            NSString *who = client.personaName.length ? client.personaName : @"This Steam account";
            [[self shown] showProblem:@"Not on This Account"
                              message:[NSString stringWithFormat:@"%@ doesn't own Brighter Shores. Sign in with the Steam account that has "
                                                                 @"the game%@.", who, self.needsGame ? @"" : @", or play offline"]
                               detail:ErrorDetail(error) action:@"Use Another Account" handler:^{
                [client disconnect];
                PocketLoginForget();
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
    [self proceedWithClient:self.client];
}
- (void)answerInSimulator:(dispatch_block_t)playHere {
    NSString *answer = PocketSimulatorElsewhereAnswer();
    if (!answer) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(PocketSimulatorAnswerDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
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
    if (self.login) PocketLoginKeep(self.login, client);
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
    PocketSteamClient *again = login ? PocketSteamSignInKept(&login, nil, &error) : nil;
    if (!again) {
        NSLog(@"[steam] not online again: %@ %ld", error.domain, (long)error.code);
        return nil;
    }
    // (Steam is told of the game as before; it refuses while another device plays, and the game's login asks then)
    if (played) {
        [again awaitPlayingState];
        [again startGame:PocketGameAppID error:&error];
        if (PocketSteamPlaysElsewhere(error)) PocketSteamOwnSessionLingers();
    }
    dispatch_sync(dispatch_get_main_queue(), ^{ self.client = again; self.login = login; });
    NSLog(@"[steam] online again before the game starts");
    return again;
}

- (void)askForCredentials:(nullable NSString *)problem { [self askForCredentials:problem detail:nil]; }
- (void)askForCredentials:(nullable NSString *)problem detail:(nullable NSString *)detail {
    self.again = nil;
    [self say:@"Waiting for you to sign in to Steam…"];
    [[self shown] askForAccount:self.account problem:problem detail:detail submit:^(NSString *account, NSString *password) {
        [self signInAccount:account password:password];
    }];
}

- (void)signInAccount:(NSString *)account password:(NSString *)password {
    self.account = account;
    __weak PocketSteamLaunch *weakSelf = self;
    self.again = ^{ [weakSelf signInAccount:account password:password]; };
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
        PocketSteamClient *client = PocketSteamNewClient();
        NSError *error = nil;
        if (![client connect:&error]) { [self onMain:^{ [self offerRetry:error]; }]; return; }
        PocketProto request = {0};
        pocket_proto_string(&request, 1, account.UTF8String);
        NSData *key = [client call:@"Authentication.GetPasswordRSAPublicKey#1" body:PocketProtoData(&request) error:&error];
        NSString *encrypted = key ? PocketSteamEncryptedPassword(password, PocketProtoString(key, 1), PocketProtoString(key, 2)) : nil;
        if (!encrypted) {
            [self onMain:^{
                if (!key) { [self offerRetry:error]; return; }
                [self askForCredentials:@"Steam's answer couldn't be used. Wait a moment, then try again." detail:ErrorDetail(error)];
            }];
            return;
        }
        PocketProto details = {0}, begin = {0};
        pocket_proto_string(&details, 1, PocketSteamDeviceName.UTF8String);
        pocket_proto_uint(&details, 2, 1);                       // platform_type: SteamClient
        pocket_proto_uint(&details, 3, (uint64_t)(int64_t)-600);   // os_type: iOS
        pocket_proto_string(&begin, 1, PocketSteamDeviceName.UTF8String);
        pocket_proto_string(&begin, 2, account.UTF8String);
        pocket_proto_string(&begin, 3, encrypted.UTF8String);
        pocket_proto_uint(&begin, 4, PocketProtoNumber(key, 3));       // encryption_timestamp
        pocket_proto_uint(&begin, 5, 1);                         // remember_login
        pocket_proto_uint(&begin, 7, 1);                         // persistence: persistent
        pocket_proto_string(&begin, 8, "Client");                // website_id
        pocket_proto_message(&begin, 9, &details);
        if (guardData.length) pocket_proto_string(&begin, 10, guardData.UTF8String);
        pocket_proto_free(&details);
        NSData *session = [client call:@"Authentication.BeginAuthSessionViaCredentials#1" body:PocketProtoData(&begin) error:&error];
        [self onMain:^{
            self.client = client;
            self.playingStateAwaited = NO;   // (a new connection: Steam says again)
            self.tookOver = NO;
            if (!session) { [self signInRefused:error]; return; }
            self.clientID = PocketProtoNumber(session, 1);
            PocketField field;
            self.requestID = PocketProtoBytes(session, 2);
            float interval = 5;
            if (PocketProtoFind(session, 3, &field) && field.wire == 5) { uint32_t bits = (uint32_t)field.value; memcpy(&interval, &bits, 4); }
            self.interval = MIN(MAX(interval, 1), 10);
            self.steamID = PocketProtoNumber(session, 5);
            NSMutableSet<NSNumber *> *allowed = [NSMutableSet set];
            NSString *hint = nil;
            for (NSData *confirmation in PocketProtoRepeated(session, 4)) {
                [allowed addObject:@(PocketProtoNumber(confirmation, 1))];
                hint = hint ?: PocketProtoString(confirmation, 2);
            }
            [self confirmWith:allowed hint:hint];
        }];
    }];
}

- (void)signInRefused:(NSError *)error {
    if (!PocketSteamAnswered(error)) { [self offerRetry:error]; return; }
    if (error.code == PocketSteamResultInvalidPassword)
        [self askForCredentials:@"That account name or password isn't right. Use your Steam account name, not your email address, "
                                @"then check the password and try again."];
    else if (error.code == PocketSteamResultRateLimitExceeded)
        [self askForCredentials:@"Too many sign-in attempts. Wait about 30 minutes, then try again." detail:ErrorDetail(error)];
    else if (error.code == PocketSteamResultAccessDenied)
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
    if (approve || nothingToAsk) [self pollForApproval];
    if (code) { [self askForCode:code hint:hint approve:approve problem:nil]; return; }
    if (nothingToAsk) { [self say:@"Signing in to Steam…"]; [self.screen setBusy:YES]; return; }
    [[self shown] waitForApprovalInApp:[allowed containsObject:@(GuardDeviceConfirmation)] back:^{
        self.polling = NO;
        [self askForCredentials:nil];
    }];
}

- (void)askForCode:(GuardType)type hint:(nullable NSString *)hint approve:(BOOL)approve problem:(nullable NSString *)problem {
    [self say:@"Waiting for your Steam Guard code…"];
    [[self shown] askForCodeEmailedTo:type == GuardEmailCode ? (hint ?: @"") : nil approve:approve problem:problem submit:^(NSString *code) {
        [self submitCode:code type:type hint:hint approve:approve];
    } back:^{
        self.polling = NO;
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
        NSData *accepted = [client call:@"Authentication.UpdateAuthSessionWithSteamGuardCode#1" body:PocketProtoData(&update) error:&error];
        [self onMain:^{
            if (self.finished) return;
            if (accepted) {
                [self say:@"Signing in to Steam…"];
                [self pollForApproval];
                return;
            }
            BOOL wrong = PocketSteamFailed(error, PocketSteamResultInvalidLoginAuthCode) || PocketSteamFailed(error, PocketSteamResultTwoFactorCodeMismatch);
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
            NSData *status = [client call:@"Authentication.PollAuthSessionStatus#1" body:PocketProtoData(&poll) error:&error];
            if (!status) {
                [self onMain:^{
                    if (!current()) return;
                    self.polling = NO;
                    [self askForCredentials:@"The sign-in didn't finish. Sign in again." detail:ErrorDetail(error)];
                }];
                return;
            }
            if (PocketProtoNumber(status, 1)) clientID = PocketProtoNumber(status, 1);   // new_client_id
            NSString *refreshToken = PocketProtoString(status, 3);
            if (refreshToken.length) {
                NSString *account = PocketProtoString(status, 6) ?: self.account;
                NSString *guardData = PocketProtoString(status, 7) ?: self.guardData;   // (only ever this account's: signInAccount)
                [self onMain:^{
                    if (!current()) return;
                    self.polling = NO;
                    NSMutableDictionary *login = [@{@"account": account, @"refreshToken": refreshToken} mutableCopy];
                    if (guardData.length) login[@"guardData"] = guardData;
                    self.login = login;   // kept once its session is lent (finishWithClient:)
                    self.again = nil;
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
        if (!online && (PocketSteamFailed(error, PocketSteamErrorConnection) || PocketSteamFailed(error, PocketSteamErrorTimedOut)))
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

// Main thread: the sign-in was on screen over the game, asked for or not. It is offered by itself only once.
static BOOL signInShown;

void PocketSteamGameReady(UIViewController *presenter) {
    // A new Brighter Pocket, said after any sign-in offered here (that sheet first; it waits for it).
    dispatch_async(dispatch_get_main_queue(), ^{ PocketAppUpdatesGameReady(presenter); });
    PocketSteamState state = PocketSteamCurrentState(NULL);
    // Signed in, signing in, a kept login waiting for Steam to answer, or signed out just now by choice: nothing to offer.
    if (signInShown || PocketSteamSignedOut() || PocketSteamLentAccount(NULL, NULL, 0) || state == PocketSteamStateConnecting || state == PocketSteamStateUnreachable) return;
    NSLog(@"[steam] the game is at its main menu without Steam: offering the sign-in");
    PocketSteamSignInAgain(presenter);
}

void PocketSteamSignInBecause(UIViewController *presenter, NSString *problem) {
    menuProblem = problem;
    PocketSteamSignInAgain(presenter);
}

void PocketSteamSignInAgain(UIViewController *presenter) {
    static PocketSteamLaunch *again;
    if (again) return;   // already on screen
    signInShown = YES;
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
    PocketSteamLeaveSessionAlone(YES);
    [again start];
}

NSString *PocketSteamSignOut(void) {
    BOOL kept = PocketLoginKept() != nil;
    PocketLoginForget();
    return kept ? @"Signed out of Steam. The next launch of Brighter Shores asks for a sign-in."
                : @"No Steam sign-in is kept on this device.";
}
