// Signing in to Steam: before the game starts (the launcher calls it, pocket/patches/0005), at its main menu, and again
// while it runs. The session it starts is lent to the game (PocketSteamSession.h).
#import <UIKit/UIKit.h>
#import "PocketByName.h"

NS_ASSUME_NONNULL_BEGIN

// For a profile that needs Steam (Brighter Shores), before the game starts: with a kept login, signs in to Steam, gets the
// game's ownership ticket, tells Steam the game is running and brings the game to Steam's build (PocketGameUpdates.h),
// then calls resume on the main thread. Without one, or with Steam out of reach, the game starts offline at once, the
// sign-in is offered at its main menu (PocketSteamGameReady), and a kept login is tried again in the background; with no
// game on the device yet, the sign-in comes first. YES if it took the launch over, NO when there is nothing to do (another
// profile, or already done this run).
FOUNDATION_EXPORT BOOL PocketSteamPrepareLaunch(NSString *profile, UIViewController *presenter,
                                                UILabel *_Nullable status, dispatch_block_t resume);
// Forgets the kept Steam sign-in (the launcher's Diagnostics menu); says what it did.
FOUNDATION_EXPORT NSString *PocketSteamSignOut(void);

// Main thread, from the in-game settings. The game is at its main menu, over presenter: not signed in and not asked yet
// this run, the sign-in is offered now.
POCKET_BY_NAME void PocketSteamGameReady(UIViewController *presenter);
// Signs in again while the game runs (Steam refused the kept login, or another account), over presenter; the new session
// replaces the lent one.
POCKET_BY_NAME void PocketSteamSignInAgain(UIViewController *presenter);
// The same, saying why it asks.
FOUNDATION_EXPORT void PocketSteamSignInBecause(UIViewController *presenter, NSString *problem);
FOUNDATION_EXPORT NSString *const PocketSteamExpiredText;

NS_ASSUME_NONNULL_END
