// The player's choices in the in-game settings, as NSUserDefaults keeps them: their keys, and each with its default. In a
// header, as the launcher (another image) lists them in a bug report (launcher/Pocket/PocketReports.m).
#pragma once
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

static NSString *const PocketOverlayKey = @"PocketPerformanceOverlay";   // Boolean, default off
static NSString *const PocketFrameRateKey = @"PocketFrameRate";          // frames a second; 0: as fast as the screen allows
static NSString *const PocketOrientationKey = @"PocketOrientation";      // one of PocketOrientations below, default "device"
static NSString *const PocketSafeAreaKey = @"PocketSafeArea";            // Boolean, default off
static NSString *const PocketButtonsHiddenKey = @"PocketButtonsHidden";  // Boolean, default off on iPhone, on on iPad
static NSString *const PocketButtonsCornerKey = @"PocketButtonsCorner";  // one of PocketCorners below, default "bottomRight"
static NSString *const PocketButtonsVerticalKey = @"PocketButtonsVertical";   // Boolean, default off (a row)
// With those the adapter itself keeps (AppKit.m's resolution, TouchControls.h's input).
static inline NSArray<NSString *> *PocketChoiceKeys(void) {
    return @[PocketOverlayKey, PocketFrameRateKey, @"PocketResolution", PocketOrientationKey, PocketSafeAreaKey, PocketButtonsHiddenKey,
             PocketButtonsCornerKey, PocketButtonsVerticalKey, @"AKTouchTrackpadEnabled", @"AKTouchTrackpadSpeed", @"AKTouchPinchScrolls"];
}

static inline BOOL PocketIsPhone(void) { return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone; }
static inline BOOL PocketChoice(NSString *key, BOOL fallback) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    return [defaults objectForKey:key] ? [defaults boolForKey:key] : fallback;
}

static NSString *_Nonnull const PocketOrientations[] = {@"landscape", @"portrait", @"device"};
static inline NSString *PocketChosenOrientation(void) {
    NSString *value = [NSUserDefaults.standardUserDefaults stringForKey:PocketOrientationKey];
    for (NSUInteger i = 0; i < 3; i++) if ([value isEqualToString:PocketOrientations[i]]) return value;
    return @"device";   // as the device is held, as the launcher's screens turn
}

typedef NS_ENUM(NSUInteger, PocketCorner) { PocketCornerBottomRight, PocketCornerBottomLeft, PocketCornerTopRight, PocketCornerTopLeft, PocketCornerCount };
static NSString *_Nonnull const PocketCorners[] = {@"bottomRight", @"bottomLeft", @"topRight", @"topLeft"};
static inline PocketCorner PocketChosenCorner(void) {
    NSString *value = [NSUserDefaults.standardUserDefaults stringForKey:PocketButtonsCornerKey];
    for (NSUInteger i = 0; i < PocketCornerCount; i++) if ([value isEqualToString:PocketCorners[i]]) return (PocketCorner)i;
    return PocketCornerBottomRight;
}
static inline BOOL PocketCornerIsLeft(PocketCorner corner) { return corner == PocketCornerBottomLeft || corner == PocketCornerTopLeft; }
static inline BOOL PocketCornerIsTop(PocketCorner corner) { return corner == PocketCornerTopRight || corner == PocketCornerTopLeft; }

static inline NSInteger PocketChosenFrameRate(void) { return MAX(0, [NSUserDefaults.standardUserDefaults integerForKey:PocketFrameRateKey]); }
// The frame rates to choose among: 0 (as fast as the screen allows), then the steady rates below the screen's maximum: its
// whole fractions, and 80 on a 120 Hz screen (ProMotion's 240 Hz base), down to 30.
static inline NSArray<NSNumber *> *PocketFrameRates(NSInteger maximum) {
    NSMutableOrderedSet<NSNumber *> *rates = [NSMutableOrderedSet orderedSetWithObject:@0];
    if (maximum >= 120) [rates addObject:@80];
    for (NSInteger divisor = 2; maximum / divisor >= 30; divisor++)
        if (maximum % divisor == 0) [rates addObject:@(maximum / divisor)];
    return [rates.array sortedArrayUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
        if (!a.integerValue || !b.integerValue) return a.integerValue ? NSOrderedDescending : NSOrderedAscending;
        return [b compare:a];
    }];
}

NS_ASSUME_NONNULL_END
