// A connection to Steam for the app: PocketSteam.c's session over a WebSocket to one of Steam's
// connection managers (*.steamserver.net, from Steam's directory). The waiting methods block
// their caller: call them off the main thread.
#import <Foundation/Foundation.h>
#include "PocketSteam.h"

NS_ASSUME_NONNULL_BEGIN

// Posted (object: the client, on its connection's queue) when Steam sends a playing session state: another
// device starting or stopping the game.
FOUNDATION_EXPORT NSString *const PocketSteamPlayingStateNotification;
// How the player's Steam account lists this device.
FOUNDATION_EXPORT NSString *const PocketSteamDeviceName;

// Errors: Steam's own answers (an EResult), or, from 1000 on, what became of the connection.
FOUNDATION_EXPORT NSString *const PocketSteamErrorDomain;
typedef NS_ENUM(NSInteger, PocketSteamResult) {   // the EResults the app tells apart
    PocketSteamResultNoConnection = 3,
    PocketSteamResultInvalidPassword = 5,
    PocketSteamResultLoggedInElsewhere = 6,       // another session plays
    PocketSteamResultBusy = 10,
    PocketSteamResultAccessDenied = 15,
    PocketSteamResultTimeout = 16,
    PocketSteamResultServiceUnavailable = 20,
    PocketSteamResultLogonSessionReplaced = 34,
    PocketSteamResultTryAnotherCM = 48,           // down for maintenance
    PocketSteamResultInvalidLoginAuthCode = 65,
    PocketSteamResultRateLimitExceeded = 84,
    PocketSteamResultTwoFactorCodeMismatch = 88,
};
typedef NS_ENUM(NSInteger, PocketSteamError) {
    PocketSteamErrorNoServer = 1000,      // the directory named no connection manager
    PocketSteamErrorConnection = 1001,    // the WebSocket failed or closed
    PocketSteamErrorTimedOut = 1002,
    PocketSteamErrorMalformed = 1003,     // Steam sent a frame that could not be read
    PocketSteamErrorPlayingElsewhere = 1004,   // another device plays the game (startGame:), or did not stop when asked
};
FOUNDATION_EXPORT BOOL PocketSteamFailed(NSError *_Nullable error, NSInteger code);   // a PocketSteamResult or PocketSteamError
FOUNDATION_EXPORT BOOL PocketSteamPlaysElsewhere(NSError *_Nullable error);
// Steam answered (not a connection that failed)...
FOUNDATION_EXPORT BOOL PocketSteamAnswered(NSError *_Nullable error);
// ...with trouble of its own, whatever was asked...
FOUNDATION_EXPORT BOOL PocketSteamInTrouble(NSError *_Nullable error);
// ...or no to the kept login itself: signing in again is then the way on.
FOUNDATION_EXPORT BOOL PocketSteamLoginRefused(NSError *_Nullable error);

// Every account and player name a client has used or shown this run, for what must not name anyone (PocketReports.h).
FOUNDATION_EXPORT void PocketSteamNoteName(NSString *_Nullable name);
FOUNDATION_EXPORT NSArray<NSString *> *PocketSteamNamesSeen(void);

@interface PocketSteamClient : NSObject
// Set before logging on: the same one for each of a device's sessions, so that Steam ends the one before
// (pocket_steam_set_login_id). 0: a random one.
@property(nonatomic) uint32_t loginID;
@property(nonatomic, readonly) uint64_t steamID;          // 0 until logged on
// The account, kept after Steam ends the session (another device took over); 0 until logged on.
@property(nonatomic, readonly) uint64_t accountID;
// This session plays the game (startGame: told Steam so) and is online.
@property(nonatomic, readonly, getter=isPlaying) BOOL playing;
// startGame: told Steam so, whether or not the connection has dropped since.
@property(nonatomic, readonly) BOOL startedGame;
@property(nonatomic, readonly, copy) NSString *personaName;
@property(nonatomic, readonly, getter=isOnline) BOOL online;
// Steam's reason when it ended the session (an EResult; 0 while it has not).
@property(nonatomic, readonly) int loggedOffResult;
// YES while a game runs on another session of the account, with its app ID (0 if not named).
- (BOOL)playingElsewhere:(uint32_t *_Nullable)appID;
// Wait a moment for Steam's first playing session state after logon, so that a game on another
// device is known before this one starts. NO if none came (Steam then has none to report).
- (BOOL)awaitPlayingState;
// End the game on the account's other device, as the Steam client's "playing on another computer" dialog
// does on confirm, and wait for Steam to say the account is free. NO with an error if it is still playing.
- (BOOL)takeOverPlaying:(NSError **)error;
// Online and answering: a WebSocket ping comes back within seconds. A connection that died
// quietly (the app suspended, a network change) fails here and counts as dropped from then on.
- (BOOL)checkAlive:(NSTimeInterval)seconds;

- (BOOL)connect:(NSError **)error;
// A unified service method's reply body (Steam's result must be OK).
- (nullable NSData *)call:(NSString *)method body:(NSData *)body error:(NSError **)error;
// A message Steam answers with a job (EMsg message): its replies' bodies, until last says a reply
// is the last one (nil: the first is). Steam's result must be OK.
- (nullable NSArray<NSData *> *)request:(uint32_t)message body:(NSData *)body error:(NSError **)error
                                  until:(nullable BOOL (^)(NSData *reply))last;
- (BOOL)logOnAccount:(NSString *)account refreshToken:(NSString *)token error:(NSError **)error;
// Brighter Shores' ownership ticket, and Steam told the game is running. While another device plays,
// PocketSteamErrorPlayingElsewhere and Steam is told nothing (it would end this session): takeOverPlaying: first.
- (BOOL)startGame:(uint32_t)appID error:(NSError **)error;
// A web API ticket (POCKET_STEAM_WEB_TICKET_SIZE bytes) Steam acknowledged, or nil (and the
// connection then counts as dropped).
- (nullable NSData *)webTicketForIdentity:(NSString *)identity crc:(uint32_t *)crc;
- (void)cancelTicket:(uint32_t)crc;
- (void)disconnect;
@end

NS_ASSUME_NONNULL_END
