// The on-screen buttons over the game: the gear (the settings), Tolkara's trackpad and keyboard buttons, and a small handle
// that folds them away and brings them back. They sit in the corner the player chooses (PocketChoices.h), in a row or a
// column (pocket/patches/0032), the keyboard's button at the corner and the handle furthest from it; or, with the game kept
// clear of the notch, in the black strip beside it.
#import <UIKit/UIKit.h>
#import "PocketSettings.h"
#import "TouchControls.h"

NS_ASSUME_NONNULL_BEGIN

// The screen view is on.
static inline UIScreen *PocketScreenOf(UIView *_Nullable view) { return view.window.windowScene.screen ?: UIScreen.mainScreen; }
// How far in from its edges a rectangle stays inside the screen's rounded corners.
extern CGFloat PocketCornerInset(UIView *_Nullable view);
// Tolkara's controls over the game, while they are there.
extern AKTouchControls *_Nullable PocketTouchControlsOf(UIView<PocketGameHost> *_Nullable host);

@interface PocketScreenButtons : NSObject
// In root, over host. open: the gear was tapped.
- (instancetype)initWithRoot:(UIView *)root host:(UIView<PocketGameHost> *)host open:(dispatch_block_t)open NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@property(nonatomic, readonly) UIButton *gear;
@property(nonatomic, readonly) BOOL hidden;   // folded away
@property(nonatomic, copy, nullable) dispatch_block_t placed;   // after each placing: what shares the screen's edges with them
// Where they belong now, once the layout is done.
- (void)place;
- (void)placeAnimated;
// iOS can say where the camera is a moment after a turn: they are placed again if that moves them.
- (void)settle;
- (void)toggle;
@end

NS_ASSUME_NONNULL_END
