// The settings' sheet: an inset grouped list, as the Settings app shows. Each row reads the setting it shows, so a reload
// shows what is kept; each change goes through its owner (PocketSettings.m), which applies it at once.
//
// The look is launcher/Pocket/PocketTheme.h's, as the launcher's own screens have it.
#import <UIKit/UIKit.h>
#import "PocketChoices.h"

NS_ASSUME_NONNULL_BEGIN

@protocol PocketSettingsOwner <NSObject>
@property(nonatomic, readonly) BOOL cursor;               // the input: the cursor, or touch
@property(nonatomic, readonly) NSInteger screenMaximum;   // frames a second
- (void)setOverlay:(BOOL)on;
- (void)setFrameRate:(NSInteger)rate;
- (void)setOrientation:(NSString *)orientation;
- (void)setSafeArea:(BOOL)on;
- (void)setCursor:(BOOL)cursor;
- (void)setCursorSpeed:(double)speed;
- (void)setPinch:(BOOL)on;
- (void)setButtonsCorner:(PocketCorner)corner;
- (void)setButtonsVertical:(BOOL)vertical;
- (void)signInToSteam;
- (void)playHere;
- (void)closePanel;
@end

@interface PocketSettingsPanel : UITableViewController
- (instancetype)initWithOwner:(id<PocketSettingsOwner>)owner;
- (void)steamStatusChanged;
// Development (--open-about).
- (void)showAbout;
@end

NS_ASSUME_NONNULL_END
