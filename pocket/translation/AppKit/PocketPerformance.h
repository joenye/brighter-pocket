// The game's frame rate, and the overlay that shows it.
//
// - The overlay: presented frames per second and the frame time, from the drawables' presentation times
//   (translation/Metal/Presentation.m, pocket/patches/0011), with the target.
// - The rate: as fast as the screen allows, or a cap among the rates the screen divides into. The cap lengthens the
//   minimum duration the game's presents ask for (presentDrawable:afterMinimumDuration:, patch 0011); the game itself is
//   not changed. Above 60 Hz an iPhone needs CADisableMinimumFrameDurationOnPhone (patch 0013), and a display link asking
//   for the rate: Core Animation runs a ProMotion screen at the rate the app's display links ask, and the game's presents
//   alone left it at 60 Hz (the overlay showed 13 ms waits for a drawable against 0.7 ms of GPU time).
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface PocketPerformance : NSObject
// The overlay goes into root, for the caller to place.
- (instancetype)initWithRoot:(UIView *)root NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@property(nonatomic, readonly) UIView *overlay;
@property(nonatomic, readonly) NSInteger screenMaximum;   // frames a second
// As chosen (PocketChoices.h), now.
- (void)applyOverlay;
- (void)applyFrameRate;
@end

NS_ASSUME_NONNULL_END
