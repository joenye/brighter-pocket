// The Steam session lent to the game: made again when its connection drops, and its state as the player should see it. The
// sign-in (PocketSteamLaunch.h) hands it over; the game's Steam library gets the account and its tickets from it
// (PocketSteamPlaying.h).
#import <Foundation/Foundation.h>
#import "PocketByName.h"
#import "PocketSteamClient.h"

NS_ASSUME_NONNULL_BEGIN

// --- what the player sees of it -----------------------------------------------------------------
typedef NS_ENUM(NSInteger, PocketSteamState) {
    PocketSteamStateOff,           // not signed in (playing offline, or not yet)
    PocketSteamStateConnecting,    // signing in, or again after the connection dropped
    PocketSteamStateSignedIn,
    PocketSteamStateWarning,       // signed in, with something to know (a game running on another device)
    PocketSteamStateUnreachable,   // the connection could not be made again; it is tried again
    PocketSteamStateSignInNeeded,  // Steam refused the kept login: the player signs in again
};
// Posted on the main thread whenever the state or its text changes.
static NSString *const PocketSteamStatusDidChangeNotification = @"PocketSteamStatusDidChange";
POCKET_BY_NAME PocketSteamState PocketSteamCurrentState(NSString *_Nullable __autoreleasing *_Nullable text);
// Signs out now, from the in-game settings: forgets the kept sign-in and ends the session, so the next sign-in starts clean
// with any account. The game keeps running; what it already holds from its servers stays until it next asks Steam.
POCKET_BY_NAME void PocketSteamEndSession(void);

// --- for the rest of the app --------------------------------------------------------------------
// YES once the player has signed out in this run.
BOOL PocketSteamSignedOut(void);
// The session, online: signed in again first if its connection dropped; nil if there is none or it cannot be. Blocks while
// it signs in again: not on the main thread.
FOUNDATION_EXPORT PocketSteamClient *_Nullable PocketSteamOnlineSession(void);
// The app is about to close: the session ends with Steam now, not when Steam finds it gone.
FOUNDATION_EXPORT void PocketSteamCloseSession(void);

// --- for the sign-in and for playing ------------------------------------------------------------
FOUNDATION_EXPORT NSString *const PocketSteamSignInAgainText, *const PocketSteamUnreachableText;
FOUNDATION_EXPORT void PocketSteamSetState(PocketSteamState state, NSString *text);
// Signed in: who, and whether a game runs on another of the account's sessions.
FOUNDATION_EXPORT void PocketSteamSetSignedIn(PocketSteamClient *client);

// A client of this device's, not connected yet.
FOUNDATION_EXPORT PocketSteamClient *PocketSteamNewClient(void);
// Signs in with a kept login, each try on a new connection; nil with the last error if none came through. login: the one to
// use, then the one that worked. waiting runs before each further try. Not on the main thread.
FOUNDATION_EXPORT PocketSteamClient *_Nullable PocketSteamSignInKept(NSDictionary *_Nonnull __strong *_Nonnull login,
                                                                    void (^_Nullable waiting)(void), NSError **error);

// Lends client to the game, with the login it signed in with (its reconnects use it), and ends the one lent before.
FOUNDATION_EXPORT void PocketSteamLend(PocketSteamClient *_Nullable client, NSDictionary *_Nullable login);
FOUNDATION_EXPORT PocketSteamClient *_Nullable PocketSteamLentSession(void);
// The account lent, as the game's Steam library asks for it: 0 without one.
FOUNDATION_EXPORT int PocketSteamLentAccount(uint64_t *_Nullable steamID, char *_Nullable name, size_t size);
// A session that drops meanwhile is not made again (a sign-in again over the game, or the app closing).
FOUNDATION_EXPORT void PocketSteamLeaveSessionAlone(BOOL alone);
// Checks it now, off the main thread, and every KeepaliveInterval from the first PocketSteamKeepSessionAlive on.
FOUNDATION_EXPORT void PocketSteamCheckSession(void);
FOUNDATION_EXPORT void PocketSteamKeepSessionAlive(void);
// Asks Steam for a fresh login for client's, and keeps it. Not on the main thread.
FOUNDATION_EXPORT void PocketSteamRenewKeptLogin(PocketSteamClient *client);

// This device's connection died while it played: for a minute, a game "on another device" is taken for its own last session.
FOUNDATION_EXPORT void PocketSteamOwnSessionLingers(void);
FOUNDATION_EXPORT BOOL PocketSteamOwnSessionLingering(void);

NS_ASSUME_NONNULL_END
