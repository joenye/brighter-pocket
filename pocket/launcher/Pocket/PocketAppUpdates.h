// Brighter Pocket's own updates: whether a newer version of the app is out. The app cannot update itself (it is installed
// from the player's computer), so it says so: in the in-game settings, and once for each new version in a popup at the
// game's main menu, with the way to update (the newest Brighter Pocket Companion, then Renew Pocket).
//
// It reads the appcast the companion for Mac reads, from GitHub's latest release
// (releases/latest/download/appcast.xml): the newest version and its headline. Nothing is sent but the request
// itself. At most every few hours; the last answer is kept (NSUserDefaults) for the next launch.
#import <UIKit/UIKit.h>
#import "PocketByName.h"

NS_ASSUME_NONNULL_BEGIN

// Starts the check (at launch; again later only when the last is old). Any thread.
FOUNDATION_EXPORT void PocketAppUpdatesCheck(void);
// The game is at its main menu, over presenter: a new version not yet told of is told now. Main thread.
FOUNDATION_EXPORT void PocketAppUpdatesGameReady(UIViewController *presenter);

// --- for the in-game settings -------------------------------------------------------------------
// Posted on the main thread when a check starts or ends (and so what PocketAppUpdateAvailable says may change).
static NSString *const PocketAppUpdateDidChangeNotification = @"PocketAppUpdateDidChange";
// The newer version, with its headline, or nil when this one is the newest (or none is known yet).
POCKET_BY_NAME NSString *_Nullable PocketAppUpdateAvailable(NSString *_Nullable __autoreleasing *_Nullable headline);
// This app's version, a check under way, when the last check answered (nil: never), and a check now whenever the last
// was (its answer is notified).
POCKET_BY_NAME NSString *PocketAppVersion(void);
POCKET_BY_NAME BOOL PocketAppUpdatesChecking(void);
POCKET_BY_NAME NSDate *_Nullable PocketAppUpdatesLastChecked(void);
POCKET_BY_NAME void PocketAppUpdatesCheckNow(void);

NS_ASSUME_NONNULL_END
