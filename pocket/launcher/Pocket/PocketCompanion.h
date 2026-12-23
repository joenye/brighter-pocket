// Which companion set the app up, from its Info.plist: the Mac's (which builds the app and copies the game
// over, and sets neither key) or the one for Windows (docs/windows.md; tools/build_ios.py --companion windows).
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// "Mac" or "PC": the computer to go back to, in the app's own text.
FOUNDATION_EXPORT NSString *PocketCompanionComputer(void);
// What to choose in that companion to install the app again, by its button's name.
FOUNDATION_EXPORT NSString *PocketCompanionInstallName(void);
// The app gets the game from Steam itself the first time too: no computer copies it here.
FOUNDATION_EXPORT BOOL PocketGetsGameFromSteam(void);

NS_ASSUME_NONNULL_END
