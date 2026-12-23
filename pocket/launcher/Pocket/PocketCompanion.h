// The companion that set the app up, and until when the app opens before it is needed again.
#import <Foundation/Foundation.h>
#import "PocketByName.h"

NS_ASSUME_NONNULL_BEGIN

// "Mac" or "PC": the computer to go back to, in the app's own text. (There, Renew Pocket installs the app again.) From the
// Info.plist: the app the companion for Windows carries says so (tools/build_ios.py --companion windows).
POCKET_BY_NAME NSString *PocketCompanionComputer(void);

// When Apple's signature for this build runs out, or nil without one (the simulator, an unsigned build); and two days or
// less before then.
POCKET_BY_NAME NSDate *_Nullable PocketSignatureExpiry(void);
POCKET_BY_NAME BOOL PocketSignatureEndsSoon(void);

NS_ASSUME_NONNULL_END
