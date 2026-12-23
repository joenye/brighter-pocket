// The Steam login kept in this device's keychain: the account and Steam's refresh token, never the password. With it each
// launch signs in without asking.
//
// A login is a dictionary: "account", "refreshToken", "guardData" (Steam's, for the account's next sign-in with a password)
// and, once signed in, "steamID" and "persona".
#import <Foundation/Foundation.h>
#import "PocketSteamClient.h"

NS_ASSUME_NONNULL_BEGIN

// The kept login, or nil.
FOUNDATION_EXPORT NSDictionary *_Nullable PocketLoginKept(void);
// Keeps login, with the account client signed in to with it; returns what is kept. (The simulator's is not kept.)
FOUNDATION_EXPORT NSDictionary *PocketLoginKeep(NSDictionary *login, PocketSteamClient *_Nullable client);
FOUNDATION_EXPORT void PocketLoginForget(void);
// The login tools/run_simulator.py names in the environment, for this run only; nil on a device.
FOUNDATION_EXPORT NSDictionary *_Nullable PocketLoginOfSimulator(void);

// The names a report leaves out (PocketReports.h): every account and player name this run has seen. Not on the main thread.
FOUNDATION_EXPORT NSArray<NSString *> *PocketSteamPrivateNames(void);

NS_ASSUME_NONNULL_END
