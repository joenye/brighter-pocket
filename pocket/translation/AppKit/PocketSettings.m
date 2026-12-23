// The in-game settings (docs/architecture.md, "In-game settings"): a gear button beside
// Tolkara's on-screen controls opens a sheet in iOS's own style (an inset grouped list, as the
// Settings app shows). Every choice is kept in NSUserDefaults and takes effect at once:
//
// - Performance overlay: presented frames per second and the frame time, from the
//   drawables' presentation times (translation/Metal/Presentation.m, pocket/patches/0011),
//   with the target, in the top left corner inside the safe area.
// - Frame rate: as fast as the screen allows, or a cap among the rates the screen divides
//   into. The cap lengthens the minimum duration the game's presents ask for
//   (presentDrawable:afterMinimumDuration:, patch 0011); the game itself is not changed.
//   Above 60 Hz an iPhone needs CADisableMinimumFrameDurationOnPhone (patch 0013), and a
//   display link asking for the rate: Core Animation runs a ProMotion screen at the rate the
//   app's display links ask, and the game's presents alone left it at 60 Hz (the overlay
//   showed 13 ms waits for a drawable against 0.7 ms of GPU time).
// - Orientation: landscape, portrait, or as the device is held. The game's window takes the
//   view's size, so portrait gives the game a portrait window. The launcher keeps Info.plist's
//   orientations (patch 0012).
// - Safe-area border: the game's view inside the safe area (notch, Dynamic Island, rounded
//   corners, home indicator), black around it; UIKit gives each screen's own insets. Off by
//   default: the game uses the whole screen. The on-screen buttons go into the black then,
//   where they fit.
// - Input: touch (a finger is the mouse, where it touches) or cursor (Tolkara's touch
//   trackpad: slide to move the cursor, tap to click, double-tap or tap with two fingers to
//   right-click, two fingers to scroll); and pinch to zoom, two fingers pinching as the
//   scroll wheel in either mode (translation/AppKit, pocket/patches/0025).
// - The on-screen buttons (this one, Tolkara's trackpad and keyboard buttons) fold away
//   behind a small handle and come back with it; the choice is kept. They sit in the corner
//   the player chooses (bottom right unless chosen), in a row or a column (pocket/patches/0032),
//   the keyboard's button at the corner and the handle furthest from it. With them at the top,
//   a notice shows at the bottom instead, and with them at the top left the performance
//   overlay moves to the top right.
// - Help: Share Bug Report (launcher/Pocket/PocketReports.h), and the way to our Discord.
// - Privacy: Anonymous Usage Counts, on unless turned off (launcher/Pocket/PocketAnalytics.h
//   says what is sent and what never is).
// - About: links to Brighter Atlas and to Tolkara, and the credit to Tolkara, which the app
//   runs on. (The version, and until when the app works, are under Brighter Pocket.)
//
// The look is launcher/Pocket/PocketTheme.h's, as the launcher's own screens have it.
//
// Development: --open-settings opens the sheet when the game's window appears (--open-builds,
// its Builds screen; --open-about, scrolled to About);
// --settings-demo then closes it and changes the settings one by one over the game, three seconds apart.
#import "PocketSettings.h"
#import "../../launcher/Pocket/PocketTheme.h"
// The resolution the game is drawn at (translation/AppKit/AppKit.m, patch 0046).
CGFloat AKResolution(void);
void AKSetResolution(CGFloat share);
#import "AKSupport.h"
#import "TouchControls.h"
#import <objc/message.h>
#import <objc/runtime.h>
#include <dlfcn.h>

static NSString *const OverlayKey = @"PocketPerformanceOverlay";   // Boolean, default off
static NSString *const FrameRateKey = @"PocketFrameRate";          // frames a second; 0: as fast as the screen allows
static NSString *const OrientationKey = @"PocketOrientation";      // "landscape", "portrait" or "device"
static NSString *const SafeAreaKey = @"PocketSafeArea";            // Boolean, default off
static NSString *const ButtonsHiddenKey = @"PocketButtonsHidden";  // Boolean, default off on iPhone, on on iPad
static NSString *const ButtonsCornerKey = @"PocketButtonsCorner";  // one of Corners below, default "bottomRight"
static NSString *const ButtonsVerticalKey = @"PocketButtonsVertical";   // Boolean, default off (a row)
typedef NS_ENUM(NSUInteger, ButtonsCorner) { CornerBottomRight, CornerBottomLeft, CornerTopRight, CornerTopLeft, CornerCount };
static NSString *const Corners[] = {@"bottomRight", @"bottomLeft", @"topRight", @"topLeft"};
static NSString *const Orientations[] = {@"landscape", @"portrait", @"device"};

// The app's Steam session (launcher/Pocket/PocketSteamLaunch.h), in the app's own image: found
// by name, as the game's Steam library finds its bridge. Without them (another app) nothing shows.
typedef NS_ENUM(NSInteger, SteamState) { SteamOff, SteamConnecting, SteamSignedIn, SteamWarning, SteamUnreachable, SteamSignInNeeded };
static SteamState steamState(NSString **text) {
    static SteamState (*current)(NSString **);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ current = (SteamState (*)(NSString **))dlsym(RTLD_DEFAULT, "PocketSteamCurrentState"); });
    if (!current) { if (text) *text = nil; return SteamOff; }
    return current(text);
}
static void steamSignInAgain(UIViewController *presenter) {
    void (*again)(UIViewController *) = (void (*)(UIViewController *))dlsym(RTLD_DEFAULT, "PocketSteamSignInAgain");
    if (again) again(presenter);
}
static void steamSignOut(void) {
    void (*end)(void) = (void (*)(void))dlsym(RTLD_DEFAULT, "PocketSteamEndSession");
    if (end) end();
}
static NSString *const SteamStatusNotification = @"PocketSteamStatusDidChange";
// A newer Brighter Pocket (the launcher's PocketAppUpdates.h), found by name: its version and headline, or nil.
static NSString *appUpdate(NSString **headline) {
    NSString *(*available)(NSString **) = (NSString *(*)(NSString **))dlsym(RTLD_DEFAULT, "PocketAppUpdateAvailable");
    return available ? available(headline) : nil;
}
static NSString *const AppUpdateNotification = @"PocketAppUpdateDidChange";
// The launcher's builds (pocket/launcher/Pocket/PocketGameUpdates.h), found by name as the Steam
// session is: their screen, a summary for the row, their changes, a notice for the player, and
// the game's window being up; and the game at its main menu (PocketSteamLaunch.h).
static NSString *const BuildsNotification = @"PocketBuildsDidChange", *const NoticeNotification = @"PocketNotice";
static NSString *const GameStartedNotification = @"PocketGameStarted";
static UIViewController *buildsScreen(void) {
    UIViewController *(*screen)(void) = (UIViewController *(*)(void))dlsym(RTLD_DEFAULT, "PocketBuildsViewController");
    return screen ? screen() : nil;
}
// A game update downloaded while the game runs, which waits for a restart, and the launcher's question that does it.
static BOOL needsRestart(void) {
    BOOL (*needs)(void) = (BOOL (*)(void))dlsym(RTLD_DEFAULT, "PocketBuildsNeedsRestart");
    return needs && needs();
}
static void restartToUpdate(void) {
    void (*restart)(void) = (void (*)(void))dlsym(RTLD_DEFAULT, "PocketBuildsRestart");
    if (restart) restart();
}
static void gameReady(UIViewController *presenter) {
    void (*ready)(UIViewController *) = (void (*)(UIViewController *))dlsym(RTLD_DEFAULT, "PocketSteamGameReady");
    if (ready) ready(presenter);
}
static const NSTimeInterval MainMenuDelay = 6;   // from the game's window to its main menu, about
// The launcher's anonymous usage counts (pocket/launcher/Pocket/PocketAnalytics.h), found by name
// too: the player's choice, which the launcher keeps. Without them (another app) no row shows.
static BOOL hasUsageCounts(void) { return dlsym(RTLD_DEFAULT, "PocketAnalyticsEnabled") != NULL; }
static BOOL usageCountsOn(void) {
    BOOL (*enabled)(void) = (BOOL (*)(void))dlsym(RTLD_DEFAULT, "PocketAnalyticsEnabled");
    return enabled && enabled();
}
static void setUsageCounts(BOOL on) {
    void (*set)(BOOL) = (void (*)(BOOL))dlsym(RTLD_DEFAULT, "PocketAnalyticsSetEnabled");
    if (set) set(on);
}

// translation/Metal/Presentation.m (pocket/patches/0011), in the Metal adapter.
@protocol PocketPresentationPacing <NSObject>
+ (void)setMinimumInterval:(double)seconds;
+ (NSDictionary<NSString *, NSNumber *> *)sample;
@end
static Class<PocketPresentationPacing> pacing(void) {
    return (Class<PocketPresentationPacing>)NSClassFromString(@"AKPresentationPacing");
}

static BOOL isPhone(void) { return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone; }
static BOOL boolSetting(NSString *key, BOOL fallback) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    return [defaults objectForKey:key] ? [defaults boolForKey:key] : fallback;
}
static NSString *orientationSetting(void) {
    NSString *value = [NSUserDefaults.standardUserDefaults stringForKey:OrientationKey];
    for (NSUInteger i = 0; i < 3; i++) if ([value isEqualToString:Orientations[i]]) return value;
    return @"device";   // as the device is held, as the launcher's screens turn
}
static ButtonsCorner cornerSetting(void) {
    NSString *value = [NSUserDefaults.standardUserDefaults stringForKey:ButtonsCornerKey];
    for (NSUInteger i = 0; i < CornerCount; i++) if ([value isEqualToString:Corners[i]]) return (ButtonsCorner)i;
    return CornerBottomRight;
}
static BOOL cornerIsLeft(ButtonsCorner corner) { return corner == CornerBottomLeft || corner == CornerTopLeft; }
static BOOL cornerIsTop(ButtonsCorner corner) { return corner == CornerTopRight || corner == CornerTopLeft; }
static NSInteger frameRateSetting(void) { return MAX(0, [NSUserDefaults.standardUserDefaults integerForKey:FrameRateKey]); }

UIInterfaceOrientationMask PocketSettingsOrientations(void) {
    NSString *orientation = orientationSetting();
    if ([orientation isEqualToString:@"portrait"])
        return isPhone() ? UIInterfaceOrientationMaskPortrait : UIInterfaceOrientationMaskPortrait | UIInterfaceOrientationMaskPortraitUpsideDown;
    if ([orientation isEqualToString:@"device"])
        return isPhone() ? UIInterfaceOrientationMaskAllButUpsideDown : UIInterfaceOrientationMaskAll;
    return UIInterfaceOrientationMaskLandscape;
}

// 0 (as fast as the screen allows), then the steady rates below the screen's maximum: its
// whole fractions, and 80 on a 120 Hz screen (ProMotion's 240 Hz base), down to 30.
static NSArray<NSNumber *> *frameRates(NSInteger maximum) {
    NSMutableOrderedSet<NSNumber *> *rates = [NSMutableOrderedSet orderedSetWithObject:@0];
    if (maximum >= 120) [rates addObject:@80];
    for (NSInteger divisor = 2; maximum / divisor >= 30; divisor++)
        if (maximum % divisor == 0) [rates addObject:@(maximum / divisor)];
    return [rates.array sortedArrayUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
        if (!a.integerValue || !b.integerValue) return a.integerValue ? NSOrderedDescending : NSOrderedAscending;
        return [b compare:a];
    }];
}

// The settings sheet's navigation: no status bar, as the game has none (full screen on a
// phone, the sheet would otherwise bring it back, and on the iPhone Duo's outer screen held
// upright it takes a column at the side).
@interface PocketSheetNavigation : UINavigationController
@end
@implementation PocketSheetNavigation
- (BOOL)prefersStatusBarHidden { return YES; }
@end

static UIEditingInteractionConfiguration noEditingInteraction(__unused id self, __unused SEL selector) { return UIEditingInteractionConfigurationNone; }

// The display link's target: it only asks Core Animation for the rate (a link retains its target).
@interface PocketDisplayRate : NSObject
@end
@implementation PocketDisplayRate
- (void)tick:(CADisplayLink *)link { (void)link; }
@end

// Hands the touches over the on-screen controls to them where they lie outside the game's view, in the black
// border: a view gets no touches beyond its superview's bounds.
@interface PocketReach : UIView
@property(nonatomic, weak) UIView *target;
@end
@implementation PocketReach
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *target = self.target;
    return target.hidden ? nil : [target hitTest:[self convertPoint:point toView:target] withEvent:event];
}
@end

// Where the on-screen buttons go beside the game, in the border "Keep Clear of Notch and Corners" leaves black.
typedef struct { BOOL found, left; CGFloat center, skip; } ButtonStrip;   // center: from that side's edge; skip: past the camera, from the corner

@class PocketSettingsPanel;
@interface PocketSettings : NSObject <UIAdaptivePresentationControllerDelegate>
- (void)setOverlay:(BOOL)on;
- (void)setFrameRate:(NSInteger)rate;
- (void)setOrientation:(NSString *)orientation;
- (void)setSafeArea:(BOOL)on;
- (void)setCursor:(BOOL)cursor;
- (void)setCursorSpeed:(double)speed;
- (void)setPinch:(BOOL)on;
- (void)setButtonsCorner:(ButtonsCorner)corner;
- (void)setButtonsVertical:(BOOL)vertical;
- (void)signInToSteam;
- (void)playHere;
- (void)closePanel;
- (NSInteger)screenMaximum;
- (BOOL)cursor;
@end

// The computer whose Brighter Pocket Companion set the app up ("Mac", or "PC"), as the launcher's
// PocketCompanion.h reads it.
static NSString *CompanionComputer(void) {
    id computer = [NSBundle.mainBundle objectForInfoDictionaryKey:@"PocketCompanionComputer"];
    return [computer isKindOfClass:NSString.class] && [computer length] ? computer : @"Mac";
}

// When Apple's signature for this build runs out: embedded.mobileprovision's ExpirationDate
// (the plist inside its signed envelope), or nil without one (the simulator, an unsigned build).
static NSDate *SignatureExpiry(void) {
    static NSDate *expiry;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURL *url = [NSBundle.mainBundle URLForResource:@"embedded" withExtension:@"mobileprovision"];
        NSData *data = url ? [NSData dataWithContentsOfURL:url] : nil;
        if (!data.length) return;
        NSRange start = [data rangeOfData:[@"<?xml" dataUsingEncoding:NSASCIIStringEncoding] options:0 range:NSMakeRange(0, data.length)];
        if (start.location == NSNotFound) return;
        NSRange end = [data rangeOfData:[@"</plist>" dataUsingEncoding:NSASCIIStringEncoding] options:0
                                  range:NSMakeRange(start.location, data.length - start.location)];
        if (end.location == NSNotFound) return;
        NSData *plist = [data subdataWithRange:NSMakeRange(start.location, NSMaxRange(end) - start.location)];
        NSDictionary *profile = [NSPropertyListSerialization propertyListWithData:plist options:0 format:NULL error:NULL];
        NSDate *date = [profile isKindOfClass:NSDictionary.class] ? profile[@"ExpirationDate"] : nil;
        if ([date isKindOfClass:NSDate.class]) expiry = date;
    });
    return expiry;
}
// Two days or less before then.
static BOOL EndsSoon(void) { return SignatureExpiry() && SignatureExpiry().timeIntervalSinceNow < 2 * 86400; }

// The sheet: an inset grouped list, as the Settings app shows. Each row reads the setting it
// shows, so a reload shows what is kept; each change goes through PocketSettings.
typedef NS_ENUM(NSInteger, PanelSection) { PanelUpdate, PanelSteam, PanelGame, PanelPocket, PanelDisplay, PanelControls, PanelHelp, PanelPrivacy, PanelAbout, PanelSectionCount };
typedef NS_ENUM(NSInteger, PanelRow) {
    RowAppUpdate, RowSteamStatus, RowPlayHere, RowSignIn, RowSignOut, RowGameVersion, RowGameRestart, RowGameCheck, RowPocketVersion, RowWorksUntil, RowCheckUpdates,
    RowOverlay, RowFrameRate, RowResolution, RowOrientation, RowSafeArea,
    RowInput, RowCursorSpeed, RowPinch, RowButtonsCorner, RowButtonsDirection,
    RowUsageCounts,
    RowShareReport, RowDiscord, RowAboutSource, RowAboutAtlas, RowAboutTolkara,
};
// The About section's links.
static NSString *const SourceURL = @"https://github.com/joenye/brighter-pocket";
static NSString *const WhatsNewURL = @"https://brighteratlas.com/whats-new?for=pocket";
static NSString *const DiscordURL = @"https://discord.gg/XQeGGaBexH";
static NSString *const AtlasURL = @"https://brighteratlas.com";
static NSString *const TolkaraURL = @"https://github.com/tolkara/tolkara";

@interface PocketSettingsPanel : UITableViewController
- (instancetype)initWithSettings:(PocketSettings *)settings;
- (void)steamStatusChanged;
- (void)push:(UIViewController *)screen;
@end

@implementation PocketSettingsPanel {
    __weak PocketSettings *_settings;
    NSDate *_gameAsked, *_appAsked;   // when the player tapped each Check for Updates (its answer said a moment)
}

- (instancetype)initWithSettings:(PocketSettings *)settings {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _settings = settings;
        self.title = @"Settings";
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    PocketStyleList(self);
    [self.tableView registerClass:UITableViewCell.class forCellReuseIdentifier:@"row"];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Done" style:UIBarButtonItemStyleDone
                                                                             target:self action:@selector(done)];
    self.navigationItem.rightBarButtonItem.accessibilityIdentifier = @"pocket.settings.done";
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(buildsChanged) name:BuildsNotification object:nil];
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)done { [_settings closePanel]; }
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    PocketFitList(self);
}

- (BOOL)hasSteam { return dlsym(RTLD_DEFAULT, "PocketSteamCurrentState") != NULL; }
- (NSArray<NSNumber *> *)rowsIn:(NSInteger)section {
    switch ((PanelSection)section) {
        case PanelUpdate: return appUpdate(NULL) ? @[@(RowAppUpdate)] : @[];
        case PanelSteam:
            if (![self hasSteam]) return @[];
            // Sign Out of Steam whenever there is a sign-in to end (not while signed out already).
            // Play Here while the game runs on another device (the warning), when the launcher has it.
            // (Sign In when signed out; signed in, Sign Out: another account is a sign-out and a sign-in)
            if (steamState(NULL) == SteamWarning && dlsym(RTLD_DEFAULT, "PocketSteamPlayHere"))
                return @[@(RowSteamStatus), @(RowPlayHere), @(RowSignOut)];
            return steamState(NULL) == SteamOff || steamState(NULL) == SteamSignInNeeded
                ? @[@(RowSteamStatus), @(RowSignIn)] : @[@(RowSteamStatus), @(RowSignOut)];
        // (the game's build and Brighter Pocket's version, each with Check for Updates: the same two rows)
        // (an update that waits for a restart takes Check for Updates's place: there is nothing left to check)
        case PanelGame:
            if (!dlsym(RTLD_DEFAULT, "PocketBuildsCheckNow")) return @[];
            return needsRestart() ? @[@(RowGameVersion), @(RowGameRestart)] : @[@(RowGameVersion), @(RowGameCheck)];
        // (the app's version and its own updates, under the game's builds)
        // (and until when Apple's signature lets it open: renewed from the companion)
        case PanelPocket: {
            NSMutableArray<NSNumber *> *rows = [NSMutableArray arrayWithObject:@(RowPocketVersion)];
            if (SignatureExpiry()) [rows addObject:@(RowWorksUntil)];
            if (dlsym(RTLD_DEFAULT, "PocketAppUpdatesCheckNow")) [rows addObject:@(RowCheckUpdates)];
            return rows;
        }
        case PanelDisplay: return @[@(RowOverlay), @(RowFrameRate), @(RowResolution), @(RowOrientation), @(RowSafeArea)];
        case PanelControls:
            return [_settings cursor] ? @[@(RowInput), @(RowCursorSpeed), @(RowPinch), @(RowButtonsCorner), @(RowButtonsDirection)]
                                      : @[@(RowInput), @(RowPinch), @(RowButtonsCorner), @(RowButtonsDirection)];
        case PanelHelp: return dlsym(RTLD_DEFAULT, "PocketShareReport") ? @[@(RowShareReport), @(RowDiscord)] : @[@(RowDiscord)];
        case PanelPrivacy: return hasUsageCounts() ? @[@(RowUsageCounts)] : @[];
        case PanelAbout: return @[@(RowAboutSource), @(RowAboutAtlas), @(RowAboutTolkara)];
        default: return @[];
    }
}
- (PanelRow)rowAt:(NSIndexPath *)path { return (PanelRow)[self rowsIn:path.section][(NSUInteger)path.row].integerValue; }

- (NSInteger)numberOfSectionsInTableView:(__unused UITableView *)table { return PanelSectionCount; }
- (NSInteger)tableView:(__unused UITableView *)table numberOfRowsInSection:(NSInteger)section { return (NSInteger)[self rowsIn:section].count; }
// (a section without rows takes no room: the list starts at its first heading)
- (CGFloat)tableView:(__unused UITableView *)table heightForHeaderInSection:(NSInteger)section {
    return [self rowsIn:section].count ? UITableViewAutomaticDimension : CGFLOAT_MIN;
}
- (CGFloat)tableView:(__unused UITableView *)table heightForFooterInSection:(NSInteger)section {
    return [self rowsIn:section].count ? UITableViewAutomaticDimension : CGFLOAT_MIN;
}
- (NSString *)tableView:(__unused UITableView *)table titleForHeaderInSection:(NSInteger)section {
    if (![self rowsIn:section].count) return nil;
    return @[@"Update", @"Steam", @"Brighter Shores", @"Brighter Pocket", @"Display", @"Controls", @"Help", @"Privacy", @"About"][(NSUInteger)section];
}
- (NSString *)tableView:(__unused UITableView *)table titleForFooterInSection:(NSInteger)section {
    switch ((PanelSection)section) {
        case PanelUpdate:
            if (![self rowsIn:section].count) return nil;
            return [CompanionComputer() isEqualToString:@"Mac"]
                ? @"To update, open Brighter Pocket Companion on your Mac and choose Install Pocket."
                : @"To update, get the new Brighter Pocket Companion on your PC and choose Renew Pocket.";
        case PanelGame:
            return [self rowsIn:section].count && needsRestart()
                ? @"An update is downloaded. Restart Pocket to install it; until then the game may not let you log in." : nil;
        case PanelPocket:
            return EndsSoon() ? [NSString stringWithFormat:@"To keep playing after that, connect to your %@ and choose Renew Pocket in Brighter Pocket Companion.", CompanionComputer()] : nil;
        case PanelHelp:
            return @"Something wrong? Share a bug report with us, on Discord for example. It has Pocket's logs, and leaves out your Steam name, password and sign-in.";
        case PanelDisplay: return @"Max is the screen's own rate; a lower cap saves battery. A lower resolution is smoother and saves battery, but looks softer. Rotate follows the way the device is held.";
        case PanelControls:
            return [_settings cursor] ? @"Slide to move the cursor, tap to click, double-tap or tap with two fingers to right-click, and drag two fingers to scroll. "
                                        @"Tap the game with three fingers to switch to Touch."
                                      : @"Tap where you want to click. Tap the game with three fingers to switch to Cursor.";
        case PanelPrivacy:
            return [self rowsIn:section].count ? @"Counts such as app opens, sign-ins and game starts, sent to Umami without your Steam account, "
                                                 @"device name or game data. Turn off to send nothing." : nil;
        case PanelAbout:
            return @"Brighter Pocket runs on Tolkara, a compatibility layer: like Wine or Proton, but for iOS. "
                   @"A Brighter Atlas project; not affiliated with Fen Research.";
        default: return nil;
    }
}

// A version row (the game's build, Brighter Pocket's own): "Version", and the release as the site writes releases,
// "17-Nov-2026 15:22 UTC (v0.104.3)".
static UIListContentConfiguration *versionContent(NSString *version) {
    UIListContentConfiguration *content = PocketRowContent([UIListContentConfiguration valueCellConfiguration]);
    content.text = @"Version";
    content.secondaryText = version;
    return content;
}

// Steam's state: the words PocketSteamCurrentState gives, and at the row's end a symbol in its colour.
static UIListContentConfiguration *steamContent(UITableViewCell *cell) {
    NSString *text = nil;
    SteamState state = steamState(&text);
    UIListContentConfiguration *content = PocketRowContent([UIListContentConfiguration cellConfiguration]);
    content.text = text ?: @"Not signed in to Steam.";
    NSString *symbol = @"person.crop.circle.badge.xmark";
    UIColor *color = PocketDimText();
    switch (state) {
        case SteamSignedIn: symbol = @"checkmark.circle.fill"; color = PocketGood(); break;
        case SteamConnecting: symbol = @"arrow.triangle.2.circlepath"; color = PocketWarn(); break;
        case SteamWarning: symbol = @"exclamationmark.triangle.fill"; color = PocketWarn(); break;
        case SteamUnreachable: symbol = @"wifi.exclamationmark"; color = PocketBad(); break;
        case SteamSignInNeeded: symbol = @"exclamationmark.circle.fill"; color = PocketBad(); break;
        case SteamOff: break;
    }
    UIImageView *mark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol]];
    mark.tintColor = color;
    cell.accessoryView = mark;
    return content;
}
- (void)steamStatusChanged {
    if (![self hasSteam] || !self.isViewLoaded) return;
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:PanelSteam] withRowAnimation:UITableViewRowAnimationNone];
}
// Check for Updates, and beside it what a check or download is doing; a check the player asked for that found nothing new
// says so for a few seconds (asked: when they tapped it); else when the last check answered.
static const NSTimeInterval UpToDateShown = 4;
- (UIListContentConfiguration *)checkContent:(BOOL)busy status:(NSString *)status checked:(NSDate *)checked asked:(NSDate *)asked
                                        cell:(UITableViewCell *)cell {
    UIListContentConfiguration *content = PocketRowContent([UIListContentConfiguration subtitleCellConfiguration]);
    content.text = @"Check for Updates";
    content.textProperties.color = busy ? PocketDimText() : PocketGold();
    BOOL answered = !busy && !status && asked && checked && [checked timeIntervalSinceDate:asked] >= -1 &&
                    -checked.timeIntervalSinceNow < UpToDateShown;
    if (answered) {
        __weak PocketSettingsPanel *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((UpToDateShown + checked.timeIntervalSinceNow + 0.1) * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [weakSelf.tableView reloadData]; });
    }
    content.secondaryText = status ?: busy ? @"Checking…" : answered ? @"You are already up to date" : checked
        ? [@"Last checked " stringByAppendingString:[[NSRelativeDateTimeFormatter new] localizedStringForDate:checked relativeToDate:NSDate.date]]
        : nil;
    cell.selectionStyle = busy ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
    cell.accessibilityTraits = UIAccessibilityTraitButton | (busy ? UIAccessibilityTraitNotEnabled : 0);
    return content;
}
- (void)buildsChanged {
    if (!self.isViewLoaded || ![self rowsIn:PanelGame].count) return;
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:PanelGame] withRowAnimation:UITableViewRowAnimationNone];
}

// A pop-up button as a row's accessory: the choice shown, the others in its menu.
- (UIButton *)popUp:(NSArray<NSString *> *)titles selected:(NSUInteger)selected choose:(void (^)(NSUInteger index))choose {
    NSMutableArray<UIAction *> *actions = [NSMutableArray array];
    for (NSUInteger i = 0; i < titles.count; i++) {
        UIAction *action = [UIAction actionWithTitle:titles[i] image:nil identifier:nil handler:^(__unused UIAction *taken) { choose(i); }];
        action.state = i == selected ? UIMenuElementStateOn : UIMenuElementStateOff;
        [actions addObject:action];
    }
    UIButtonConfiguration *configuration = [UIButtonConfiguration plainButtonConfiguration];
    configuration.indicator = UIButtonConfigurationIndicatorPopup;
    configuration.contentInsets = NSDirectionalEdgeInsetsZero;
    configuration.baseForegroundColor = PocketDimText();
    // Under larger text the choice stays at the usual size, so the row's name keeps its room.
    UIContentSizeCategory size = self.traitCollection.preferredContentSizeCategory;
    if (UIContentSizeCategoryCompareToCategory(size, UIContentSizeCategoryLarge) == NSOrderedDescending) size = UIContentSizeCategoryLarge;
    UIFont *font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody compatibleWithTraitCollection:[UITraitCollection traitCollectionWithPreferredContentSizeCategory:size]];
    configuration.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attributes) {
        NSMutableDictionary *sized = [attributes mutableCopy];
        sized[NSFontAttributeName] = font;
        return sized;
    };
    configuration.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithFont:font];
    UIButton *button = [UIButton buttonWithConfiguration:configuration primaryAction:nil];
    button.menu = [UIMenu menuWithChildren:actions];
    button.showsMenuAsPrimaryAction = YES;
    button.changesSelectionAsPrimaryAction = YES;
    [button sizeToFit];
    return button;
}
- (UISwitch *)toggle:(BOOL)on change:(void (^)(BOOL on))change {
    UISwitch *control = [UISwitch new];
    control.on = on;
    control.onTintColor = PocketGold();
    [control addAction:[UIAction actionWithHandler:^(UIAction *action) { change(((UISwitch *)action.sender).on); }]
      forControlEvents:UIControlEventValueChanged];
    return control;
}
// A row that opens a web page: its title in the tint colour, an arrow out of the app.
- (void)link:(NSString *)title content:(UIListContentConfiguration *)content cell:(UITableViewCell *)cell {
    content.text = title;
    content.textProperties.color = PocketGold();
    UIImageView *arrow = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"arrow.up.right"]];
    arrow.tintColor = PocketDimText();
    cell.accessoryView = arrow;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.accessibilityTraits = UIAccessibilityTraitLink;
}

- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [table dequeueReusableCellWithIdentifier:@"row" forIndexPath:path];
    PocketStyleRow(cell, table);
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.accessibilityTraits = UIAccessibilityTraitNone;
    UIListContentConfiguration *content = PocketRowContent([UIListContentConfiguration cellConfiguration]);
    PocketSettings *settings = _settings;
    __weak PocketSettingsPanel *weakSelf = self;
    switch ([self rowAt:path]) {
        case RowAppUpdate: {
            NSString *headline = nil, *latest = appUpdate(&headline);
            content = PocketRowContent([UIListContentConfiguration subtitleCellConfiguration]);
            content.text = [NSString stringWithFormat:@"Brighter Pocket %@ is available", latest];
            content.secondaryText = headline;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessibilityTraits = UIAccessibilityTraitButton;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            break;
        }
        case RowPocketVersion: {
            NSString *(*version)(void) = (NSString *(*)(void))dlsym(RTLD_DEFAULT, "PocketAppVersion");
            content = versionContent(version ? version() : nil);
            break;
        }
        case RowWorksUntil:
            content = PocketRowContent([UIListContentConfiguration valueCellConfiguration]);
            content.text = @"Works Until";
            content.secondaryText = [NSDateFormatter localizedStringFromDate:SignatureExpiry() dateStyle:NSDateFormatterLongStyle timeStyle:NSDateFormatterNoStyle];
            if (EndsSoon()) content.secondaryTextProperties.color = PocketWarn();
            break;
        case RowCheckUpdates: {
            BOOL (*checking)(void) = (BOOL (*)(void))dlsym(RTLD_DEFAULT, "PocketAppUpdatesChecking");
            NSDate *(*checked)(void) = (NSDate *(*)(void))dlsym(RTLD_DEFAULT, "PocketAppUpdatesLastChecked");
            // (a newer Brighter Pocket has the Update section: then not "up to date")
            content = [self checkContent:checking && checking() status:nil checked:checked ? checked() : nil
                                   asked:appUpdate(NULL) ? nil : _appAsked cell:cell];
            break;
        }
        case RowSteamStatus: content = steamContent(cell); break;
        case RowSignIn: {
            content.text = @"Sign In to Steam";
            content.textProperties.color = PocketGold();
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessibilityTraits = UIAccessibilityTraitButton;
            break;
        }
        case RowPlayHere:
            content.text = @"Play Here";
            content.secondaryText = @"Closes the game on the other device.";
            content.textProperties.color = PocketGold();
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessibilityTraits = UIAccessibilityTraitButton;
            break;
        case RowSignOut:
            content.text = @"Sign Out of Steam";
            content.textProperties.color = PocketBad();
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessibilityTraits = UIAccessibilityTraitButton;
            break;
        case RowGameVersion: {
            NSString *(*version)(void) = (NSString *(*)(void))dlsym(RTLD_DEFAULT, "PocketBuildsVersion");
            content = versionContent(version ? version() : nil);
            break;
        }
        case RowGameRestart:
            content.text = @"Restart to Update";
            content.textProperties.color = PocketGold();
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessibilityTraits = UIAccessibilityTraitButton;
            break;
        case RowGameCheck: {
            BOOL (*checking)(void) = (BOOL (*)(void))dlsym(RTLD_DEFAULT, "PocketBuildsChecking");
            NSDate *(*checked)(void) = (NSDate *(*)(void))dlsym(RTLD_DEFAULT, "PocketBuildsLastChecked");
            NSString *(*status)(void) = (NSString *(*)(void))dlsym(RTLD_DEFAULT, "PocketBuildsStatus");
            content = [self checkContent:checking && checking() status:status ? status() : nil checked:checked ? checked() : nil
                                   asked:_gameAsked cell:cell];
            break;
        }
        case RowOverlay: {
            content.text = @"Performance Overlay";
            cell.accessoryView = [self toggle:boolSetting(OverlayKey, NO) change:^(BOOL on) { [settings setOverlay:on]; }];
            break;
        }
        case RowFrameRate: {
            content.text = @"Frame Rate";
            NSInteger maximum = [settings screenMaximum], cap = frameRateSetting();
            NSArray<NSNumber *> *rates = frameRates(maximum);
            NSMutableArray<NSString *> *titles = [NSMutableArray array];
            NSUInteger selected = 0;
            for (NSUInteger i = 0; i < rates.count; i++) {
                NSInteger rate = rates[i].integerValue;
                [titles addObject:rate ? [NSString stringWithFormat:@"%ld fps", (long)rate] : [NSString stringWithFormat:@"Max (%ld fps)", (long)maximum]];
                if (rate && rate <= cap && !selected) selected = i;   // the highest at or below the kept cap
            }
            if (cap >= maximum) selected = 0;
            cell.accessoryView = [self popUp:titles selected:selected choose:^(NSUInteger i) { [settings setFrameRate:rates[i].integerValue]; }];
            break;
        }
        case RowResolution: {
            // (the game drawn at a share of the screen's resolution, stretched to fill it: patch 0046; Joe, 2026-11-19).
            // Each in pixels with its share, the screen's own first: "1320 × 2868 (100%)", then "1056 × 2294 (80%)"
            content.text = @"Resolution";
            CGSize pixels = (self.view.window.windowScene.screen ?: UIScreen.mainScreen).nativeBounds.size;
            NSArray<NSNumber *> *shares = @[@1, @0.8, @0.6, @0.5];
            NSMutableArray<NSString *> *titles = [NSMutableArray array];
            NSUInteger selected = 0;
            for (NSUInteger i = 0; i < shares.count; i++) {
                double share = shares[i].doubleValue;
                NSString *size = [NSString stringWithFormat:@"%.0f × %.0f", round(pixels.width * share), round(pixels.height * share)];
                [titles addObject:[NSString stringWithFormat:@"%@ (%.0f%%)", size, share * 100]];
                if (fabs(share - AKResolution()) < 0.01) selected = i;
            }
            cell.accessoryView = [self popUp:titles selected:selected choose:^(NSUInteger i) {
                AKSetResolution(shares[i].doubleValue);
                AKLog(@"settings: resolution %.0f%%", shares[i].doubleValue * 100);
            }];
            break;
        }
        case RowOrientation: {
            content.text = @"Orientation";
            NSUInteger selected = 0;
            for (NSUInteger i = 0; i < 3; i++) if ([orientationSetting() isEqualToString:Orientations[i]]) selected = i;
            cell.accessoryView = [self popUp:@[@"Landscape", @"Portrait", @"Rotate"] selected:selected
                                      choose:^(NSUInteger i) { [settings setOrientation:Orientations[i]]; }];
            break;
        }
        case RowSafeArea: {
            content.text = @"Keep Clear of Notch and Corners";   // (the buttons go beside the game then, where they fit: stripFor)
            cell.accessoryView = [self toggle:boolSetting(SafeAreaKey, NO) change:^(BOOL on) { [settings setSafeArea:on]; }];
            break;
        }
        case RowInput: {
            content.text = @"Input";
            UISegmentedControl *input = [[UISegmentedControl alloc] initWithItems:@[@"Touch", @"Cursor"]];
            input.selectedSegmentIndex = [settings cursor] ? 1 : 0;
            [input addAction:[UIAction actionWithHandler:^(UIAction *action) {
                [settings setCursor:((UISegmentedControl *)action.sender).selectedSegmentIndex == 1];
                [weakSelf.tableView reloadSections:[NSIndexSet indexSetWithIndex:PanelControls] withRowAnimation:UITableViewRowAnimationAutomatic];
            }] forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = input;
            break;
        }
        case RowCursorSpeed: {
            // (its value said beside it, in steps of 0.1 with a tick each: a setting found again exactly; Joe, 2026-11-19)
            content = PocketRowContent([UIListContentConfiguration valueCellConfiguration]);
            content.text = @"Cursor Speed";
            float (^step)(float) = ^float(float v) { return roundf(v * 10) / 10; };
            NSString *(^said)(float) = ^NSString *(float v) { return [NSString stringWithFormat:@"%.1f×", v]; };
            content.secondaryText = said(step((float)AKTouchTrackpadSpeed()));
            content.secondaryTextProperties.font = [UIFontMetrics.defaultMetrics scaledFontForFont:[UIFont monospacedDigitSystemFontOfSize:UIFont.labelFontSize weight:UIFontWeightRegular]];
            // (as wide as the row leaves beside its name and value: 240 points on an iPad's sheet, less on a phone's)
            CGFloat wide = MAX(150, MIN(240, table.bounds.size.width - 250));
            UISlider *speed = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, wide, 34)];
            speed.minimumValue = 0.5;
            speed.maximumValue = 3;
            speed.value = step((float)AKTouchTrackpadSpeed());
            speed.minimumValueImage = [[UIImage systemImageNamed:@"tortoise"] imageWithTintColor:PocketDimText() renderingMode:UIImageRenderingModeAlwaysOriginal];
            speed.maximumValueImage = [[UIImage systemImageNamed:@"hare"] imageWithTintColor:PocketDimText() renderingMode:UIImageRenderingModeAlwaysOriginal];
            speed.accessibilityLabel = @"Cursor Speed";
            UISelectionFeedbackGenerator *tick = [UISelectionFeedbackGenerator new];
            __weak UITableViewCell *weakCell = cell;
            [speed addAction:[UIAction actionWithHandler:^(UIAction *action) {
                UISlider *slider = (UISlider *)action.sender;
                float value = step(slider.value);
                slider.value = value;
                if (fabs(value - AKTouchTrackpadSpeed()) < 0.01) return;
                [tick selectionChanged];
                [settings setCursorSpeed:value];
                UIListContentConfiguration *shown = (UIListContentConfiguration *)weakCell.contentConfiguration;
                if ([shown isKindOfClass:UIListContentConfiguration.class]) {
                    shown = [shown copy];
                    shown.secondaryText = said(value);
                    weakCell.contentConfiguration = shown;
                }
            }] forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = speed;
            break;
        }
        case RowPinch: {
            content.text = @"Pinch to Zoom";
            cell.accessoryView = [self toggle:AKTouchPinchScrolls() change:^(BOOL on) { [settings setPinch:on]; }];
            break;
        }
        case RowButtonsCorner: {
            content.text = @"Button Position";
            cell.accessoryView = [self popUp:@[@"Bottom Right", @"Bottom Left", @"Top Right", @"Top Left"] selected:cornerSetting()
                                      choose:^(NSUInteger i) { [settings setButtonsCorner:(ButtonsCorner)i]; }];
            break;
        }
        case RowButtonsDirection: {
            content.text = @"Button Layout";
            cell.accessoryView = [self popUp:@[@"Horizontal", @"Vertical"] selected:boolSetting(ButtonsVerticalKey, NO) ? 1 : 0
                                      choose:^(NSUInteger i) { [settings setButtonsVertical:i == 1]; }];
            break;
        }
        case RowUsageCounts: {
            content.text = @"Anonymous Usage Counts";
            cell.accessoryView = [self toggle:usageCountsOn() change:^(BOOL on) { setUsageCounts(on); }];
            break;
        }
        case RowShareReport:
            content.text = @"Share Bug Report";
            content.textProperties.color = PocketGold();
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessibilityTraits = UIAccessibilityTraitButton;
            break;
        case RowDiscord: [self link:@"Get Help on Discord" content:content cell:cell]; break;
        case RowAboutSource: [self link:@"Brighter Pocket on GitHub" content:content cell:cell]; break;
        case RowAboutAtlas: [self link:@"Brighter Atlas" content:content cell:cell]; break;
        case RowAboutTolkara: [self link:@"Tolkara on GitHub" content:content cell:cell]; break;
    }
    cell.contentConfiguration = content;
    return cell;
}
- (BOOL)tableView:(__unused UITableView *)table shouldHighlightRowAtIndexPath:(NSIndexPath *)path {
    PanelRow row = [self rowAt:path];
    return row == RowAppUpdate || row == RowCheckUpdates || row == RowGameCheck || row == RowGameRestart || row == RowPlayHere || row == RowSignIn || row == RowSignOut || row == RowShareReport || row == RowDiscord || row == RowAboutSource || row == RowAboutAtlas || row == RowAboutTolkara;
}
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table deselectRowAtIndexPath:path animated:YES];
    PanelRow row = [self rowAt:path];
    if (row == RowSignIn) [_settings signInToSteam];
    if (row == RowGameRestart) restartToUpdate();
    if (row == RowPlayHere) [_settings playHere];
    if (row == RowShareReport) {
        void (*share)(UIViewController *, UIView *) = (void (*)(UIViewController *, UIView *))dlsym(RTLD_DEFAULT, "PocketShareReport");
        if (share) share(self, [table cellForRowAtIndexPath:path]);
    }
    if (row == RowCheckUpdates) {
        void (*now)(void) = (void (*)(void))dlsym(RTLD_DEFAULT, "PocketAppUpdatesCheckNow");
        _appAsked = [NSDate date];
        if (now) now();
    }
    if (row == RowSignOut) [self confirmSignOut];
    if (row == RowGameCheck) {
        void (*now)(void) = (void (*)(void))dlsym(RTLD_DEFAULT, "PocketBuildsCheckNow");
        _gameAsked = [NSDate date];
        if (now) now();
    }
    NSString *link = row == RowAppUpdate ? WhatsNewURL : row == RowDiscord ? DiscordURL : row == RowAboutSource ? SourceURL : row == RowAboutAtlas ? AtlasURL : row == RowAboutTolkara ? TolkaraURL : nil;
    if (link) [UIApplication.sharedApplication openURL:[NSURL URLWithString:link] options:@{} completionHandler:nil];
}
// Sign Out of Steam, once the player says so: the kept sign-in goes, and the next sign-in can
// be any account.
- (void)confirmSignOut {
    UIAlertController *ask = [UIAlertController alertControllerWithTitle:@"Sign Out of Steam?"
        message:@"Pocket forgets your Steam sign-in on this device. The game keeps running until you close it. "
                @"To play online again, sign in with any Steam account."
        preferredStyle:UIAlertControllerStyleAlert];
    [ask addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak PocketSettingsPanel *weakSelf = self;
    [ask addAction:[UIAlertAction actionWithTitle:@"Sign Out" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        steamSignOut();
        [weakSelf.tableView reloadData];
    }]];
    PocketStyleAlert(ask);
    [self presentViewController:ask animated:YES completion:nil];
}
// A screen over this one, with a titled way back: iOS 26 drew the icon-only back button out of
// the bar, over the list, in a full-screen sheet beside a camera (the iPhone Duo's outer screen).
- (void)push:(UIViewController *)screen {
    UINavigationController *navigation = self.navigationController;
    screen.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Settings" style:UIBarButtonItemStylePlain target:self
                                                                              action:@selector(back)];
    [navigation pushViewController:screen animated:YES];
}
- (void)back { [self.navigationController popToViewController:self animated:YES]; }
@end

@implementation PocketSettings {
    __weak UIViewController *_controller;
    __weak UIView<PocketGameHost> *_host;
    __weak UIView *_root;
    __weak UIWindowScene *_observedScene;
    UIButton *_button, *_handle;
    PocketReach *_reach;
    ButtonStrip _strip;   // where they were placed
    NSArray<NSLayoutConstraint *> *_insideSafeArea, *_wholeScreen, *_buttonPlace, *_aroundPlace;
    CADisplayLink *_displayLink;
    UIView *_overlay;
    UILabel *_overlayText;
    NSTimer *_overlayTimer;
    uint64_t _sampledFrames;
    double _sampledTime;
    PocketSettingsPanel *_panel;
    UILabel *_notice;
    UIView *_badge, *_noticePill;
    SteamState _shownSteamState;
}
static char settingsKey;

- (instancetype)initWithController:(UIViewController *)controller host:(UIView<PocketGameHost> *)host {
    if (!(self = [super init])) return nil;
    _controller = controller; _host = host;
    UIView *root = controller.view;
    _root = root;
    host.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:host];
    _wholeScreen = @[[host.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
                     [host.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
                     [host.topAnchor constraintEqualToAnchor:root.topAnchor],
                     [host.bottomAnchor constraintEqualToAnchor:root.bottomAnchor]];
    [self applySafeArea];
    // The trackpad (cursor input) lives in Tolkara's on-screen controls: they are always there,
    // folded away with the other buttons when the player hides them.
    [host pocketShowTouchControls:YES];

    // As Tolkara's on-screen buttons look (translation/AppKit/TouchControls.m).
    _button = [UIButton buttonWithType:UIButtonTypeSystem];
    [_button setImage:[UIImage systemImageNamed:@"gearshape"] forState:UIControlStateNormal];
    _button.tintColor = UIColor.whiteColor;
    _button.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.45];
    _button.layer.cornerRadius = 22;
    _button.layer.borderWidth = 0.5;
    _button.layer.borderColor = [UIColor.whiteColor colorWithAlphaComponent:0.4].CGColor;
    _button.accessibilityLabel = @"Settings";
    _button.accessibilityIdentifier = @"pocket.settings";
    _button.translatesAutoresizingMaskIntoConstraints = NO;
    [_button addTarget:self action:@selector(openPanel) forControlEvents:UIControlEventTouchUpInside];
    [root addSubview:_button];
    _handle = [UIButton buttonWithType:UIButtonTypeSystem];
    _handle.tintColor = UIColor.whiteColor;
    _handle.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.35];
    _handle.layer.cornerRadius = 10;
    _handle.accessibilityIdentifier = @"pocket.buttons";
    _handle.translatesAutoresizingMaskIntoConstraints = NO;
    [_handle addTarget:self action:@selector(toggleButtons) forControlEvents:UIControlEventTouchUpInside];
    [root addSubview:_handle];
    _reach = [PocketReach new];
    _reach.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:_reach];
    [self placeButton];

    _overlay = [UIView new];
    _overlay.userInteractionEnabled = NO;
    _overlay.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.5];
    _overlay.layer.cornerRadius = 6;
    _overlay.translatesAutoresizingMaskIntoConstraints = NO;
    _overlayText = [UILabel new];
    _overlayText.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
    _overlayText.textColor = UIColor.whiteColor;
    _overlayText.numberOfLines = 3;
    _overlayText.translatesAutoresizingMaskIntoConstraints = NO;
    _overlay.accessibilityIdentifier = @"pocket.performance";
    [_overlay addSubview:_overlayText];
    [root addSubview:_overlay];
    [NSLayoutConstraint activateConstraints:@[
        [_overlayText.leadingAnchor constraintEqualToAnchor:_overlay.leadingAnchor constant:6],
        [_overlayText.trailingAnchor constraintEqualToAnchor:_overlay.trailingAnchor constant:-6],
        [_overlayText.topAnchor constraintEqualToAnchor:_overlay.topAnchor constant:3],
        [_overlayText.bottomAnchor constraintEqualToAnchor:_overlay.bottomAnchor constant:-3],
    ]];
    controller.view.window.tintColor = PocketGold();   // (alerts over the game)
    UITapGestureRecognizer *three = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(threeFingersTapped)];
    three.numberOfTouchesRequired = 3;
    three.allowedTouchTypes = @[@(UITouchTypeDirect)];
    three.cancelsTouchesInView = NO;   // (it only watches: the game's touches come as they always did)
    three.delaysTouchesEnded = NO;
    [host addGestureRecognizer:three];
    // (iOS's own three-finger tap, for undoing typed text, not over the game)
    for (Class responder in @[host.class, AKTouchControls.class])
        class_addMethod(responder, @selector(editingInteractionConfiguration), (IMP)noEditingInteraction, "q@:");
    [self applyOverlay];
    [self applyFrameRate];
    [self makeSteamStatus];
    [self placeAround];
    AKLog(@"settings: overlay=%d frame rate=%ld orientation=%@ safe area=%d input=%@ pinch=%d buttons %@ at %@%@",
          boolSetting(OverlayKey, NO), (long)frameRateSetting(), orientationSetting(), boolSetting(SafeAreaKey, NO),
          [self trackpad].trackpadEnabled ? @"cursor" : @"touch", AKTouchPinchScrolls(), [self buttonsHidden] ? @"hidden" : @"shown",
          Corners[cornerSetting()], boolSetting(ButtonsVerticalKey, NO) ? @", vertical" : @"");

    // The window is shown once the controller is its root: then turn it as chosen.
    NSArray<NSString *> *arguments = NSProcessInfo.processInfo.arguments;
    BOOL demo = [arguments containsObject:@"--settings-demo"], builds = [arguments containsObject:@"--open-builds"];
    BOOL about = [arguments containsObject:@"--open-about"];
    BOOL open = demo || builds || about || [arguments containsObject:@"--open-settings"];
    dispatch_async(dispatch_get_main_queue(), ^{ [self applyOrientation]; });
    // The sheet once the window has turned and settled, as a tap on the gear would open it.
    if (open) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [self openPanel];
        UIViewController *screen = builds ? buildsScreen() : nil;
        if (screen) [self->_panel push:screen];
        if (about) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
            UITableView *table = self->_panel.tableView;
            [table scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:PanelAbout] atScrollPosition:UITableViewScrollPositionTop animated:NO];
        });
    });
    if (demo) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self demoStep:0]; });
    return self;
}

// --- the Steam session, as the player should see it ---------------------------------------------
// A dot on the gear while it needs attention (yellow: reconnecting or a warning; red: Steam
// cannot be reached, or wants a sign-in), a short notice at the top when that changes, and the
// whole story, with Sign In to Steam, in the sheet.
- (void)makeSteamStatus {
    UIView *root = _root;
    _badge = [UIView new];
    _badge.userInteractionEnabled = NO;
    _badge.layer.cornerRadius = 5;
    _badge.layer.borderWidth = 1;
    _badge.layer.borderColor = UIColor.blackColor.CGColor;
    _badge.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:_badge];
    // The notice: a capsule of the system's material at the top, as iOS's own banners (at the
    // bottom while the buttons are at the top: placeAround).
    UIVisualEffectView *pill = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
    pill.layer.cornerRadius = 18;
    pill.layer.cornerCurve = kCACornerCurveContinuous;
    pill.clipsToBounds = YES;
    _noticePill = pill;
    _noticePill.alpha = 0;
    _noticePill.userInteractionEnabled = NO;
    _noticePill.translatesAutoresizingMaskIntoConstraints = NO;
    _notice = [UILabel new];
    _notice.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    _notice.textColor = UIColor.labelColor;
    _notice.textAlignment = NSTextAlignmentCenter;
    _notice.numberOfLines = 2;
    _notice.translatesAutoresizingMaskIntoConstraints = NO;
    [pill.contentView addSubview:_notice];
    [root addSubview:_noticePill];
    UILayoutGuide *safe = root.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_badge.widthAnchor constraintEqualToConstant:10], [_badge.heightAnchor constraintEqualToConstant:10],
        [_badge.topAnchor constraintEqualToAnchor:_button.topAnchor constant:1],
        [_badge.trailingAnchor constraintEqualToAnchor:_button.trailingAnchor constant:-1],
        [_noticePill.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [_noticePill.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor constant:-40],
        [_noticePill.heightAnchor constraintGreaterThanOrEqualToConstant:36],
        [_notice.leadingAnchor constraintEqualToAnchor:_noticePill.leadingAnchor constant:18],
        [_notice.trailingAnchor constraintEqualToAnchor:_noticePill.trailingAnchor constant:-18],
        [_notice.topAnchor constraintEqualToAnchor:_noticePill.topAnchor constant:8],
        [_notice.bottomAnchor constraintEqualToAnchor:_noticePill.bottomAnchor constant:-8],
    ]];
    _shownSteamState = steamState(NULL);
    [self steamStatusChanged];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(steamStatusChanged) name:SteamStatusNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(appUpdateChanged) name:AppUpdateNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(steamStatusChanged) name:BuildsNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(noticeArrived:) name:NoticeNotification object:nil];
}
- (void)noticeArrived:(NSNotification *)notification {
    NSString *text = notification.userInfo[@"text"];
    if (text) [self showNotice:text];
}

- (void)steamStatusChanged {
    NSString *text = nil;
    SteamState state = steamState(&text);
    BOOL problem = state == SteamUnreachable || state == SteamSignInNeeded;
    BOOL steam = problem || state == SteamConnecting || state == SteamWarning, update = appUpdate(NULL) != nil || needsRestart();
    _badge.hidden = !(steam || update) || _button.hidden;   // (a Steam problem first; else a new Brighter Pocket or a game update that waits, blue)
    _badge.backgroundColor = problem ? UIColor.systemRedColor : steam ? UIColor.systemYellowColor : UIColor.systemBlueColor;
    [_panel steamStatusChanged];
    // A notice when it goes wrong, or right again after going wrong; not for every check. Another device playing
    // (the warning) has the launcher's own question when it has one (PocketSteamPlayHere): not said twice.
    BOOL wasProblem = _shownSteamState == SteamUnreachable || _shownSteamState == SteamSignInNeeded;
    BOOL warningAsked = state == SteamWarning && dlsym(RTLD_DEFAULT, "PocketSteamPlayHere");
    if (text && state != _shownSteamState && !warningAsked && (problem || state == SteamWarning || (wasProblem && state == SteamSignedIn)))
        [self showNotice:state == SteamSignedIn ? @"Connected to Steam again." : text];
    _shownSteamState = state;
}

- (void)appUpdateChanged {
    [self steamStatusChanged];   // the badge
    if (_panel.isViewLoaded) [_panel.tableView reloadData];
}

- (void)showNotice:(NSString *)text { [self showNotice:text for:5]; }
- (void)showNotice:(NSString *)text for:(NSTimeInterval)seconds {
    _notice.text = text;
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, text);
    [UIView animateWithDuration:0.25 animations:^{ self->_noticePill.alpha = 1; }];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideNotice) object:nil];
    [self performSelector:@selector(hideNotice) withObject:nil afterDelay:seconds];
}
- (void)hideNotice { [UIView animateWithDuration:0.4 animations:^{ self->_noticePill.alpha = 0; }]; }

// Play Here (the launcher ends the game on the other device), with the sheet closed so its answer shows.
- (void)playHere {
    void (*here)(void) = (void (*)(void))dlsym(RTLD_DEFAULT, "PocketSteamPlayHere");
    if (_panel.presentingViewController) [_panel dismissViewControllerAnimated:YES completion:^{ if (here) here(); }];
    else if (here) here();
    [self panelClosed];
}
- (void)signInToSteam {
    // Over the game once the sheet has gone: the sign-in is a sheet of its own.
    UIViewController *controller = _controller;
    if (_panel.presentingViewController) [_panel dismissViewControllerAnimated:YES completion:^{ steamSignInAgain(controller); }];
    else steamSignInAgain(controller);
    [self panelClosed];
}

// --- applying each setting ----------------------------------------------------------------
// The screen's corner radius (UIKit's own, read defensively: 0 if it has none). Inset by
// r(1 - 1/√2) on each side, the game's view keeps its corners inside the rounded screen, which
// the safe area alone does not do on a screen without a notch.
static CGFloat cornerInset(UIScreen *screen) {
    CGFloat radius = 0;
    @try { radius = [[screen valueForKey:@"_displayCornerRadius"] doubleValue]; } @catch (NSException *missing) { (void)missing; }
    return isfinite(radius) && radius > 0 ? ceil(radius * (1 - M_SQRT1_2)) : 0;
}

// Inside the safe area and clear of the corners: each edge at whichever is further in, the
// safe area's or the corner inset.
- (NSArray<NSLayoutConstraint *> *)insideConstraints {
    UIView *root = _root, *host = _host;
    UILayoutGuide *safe = root.safeAreaLayoutGuide;
    CGFloat c = cornerInset(root.window.windowScene.screen ?: UIScreen.mainScreen);
    NSArray<NSLayoutConstraint *> *preferred = @[[host.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:c],
                                                 [host.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-c],
                                                 [host.topAnchor constraintEqualToAnchor:root.topAnchor constant:c],
                                                 [host.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-c]];
    for (NSLayoutConstraint *constraint in preferred) constraint.priority = UILayoutPriorityDefaultLow;
    return [preferred arrayByAddingObjectsFromArray:@[
        [host.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor],
        [host.leadingAnchor constraintGreaterThanOrEqualToAnchor:root.leadingAnchor constant:c],
        [host.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor],
        [host.trailingAnchor constraintLessThanOrEqualToAnchor:root.trailingAnchor constant:-c],
        [host.topAnchor constraintGreaterThanOrEqualToAnchor:safe.topAnchor],
        [host.topAnchor constraintGreaterThanOrEqualToAnchor:root.topAnchor constant:c],
        [host.bottomAnchor constraintLessThanOrEqualToAnchor:safe.bottomAnchor],
        [host.bottomAnchor constraintLessThanOrEqualToAnchor:root.bottomAnchor constant:-c]]];
}

- (void)applySafeArea {
    BOOL inside = boolSetting(SafeAreaKey, NO);
    if (_insideSafeArea) [NSLayoutConstraint deactivateConstraints:_insideSafeArea];
    [NSLayoutConstraint deactivateConstraints:_wholeScreen];
    _insideSafeArea = [self insideConstraints];
    [NSLayoutConstraint activateConstraints:inside ? _insideSafeArea : _wholeScreen];
    [_root setNeedsLayout];
    [_root layoutIfNeeded];
    if (!_handle) return;
    [self placeButton];   // (after the layout: where the border is decides where they fit)
    [_root layoutIfNeeded];
    [self settleButtons];
}

// iOS can say where the camera is a moment after the turn itself: the buttons go where they belong then.
- (void)settleButtons {
    if (!boolSetting(SafeAreaKey, NO)) return;
    __weak PocketSettings *weakSelf = self;
    for (NSNumber *after in @[@0.4, @1.2]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(after.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            PocketSettings *settings = weakSelf;
            if (!settings) return;
            ButtonStrip now = [settings strip], placed = settings->_strip;
            if (now.found == placed.found && now.left == placed.left && fabs(now.center - placed.center) < 0.5 && fabs(now.skip - placed.skip) < 0.5) return;
            [settings placeButton];
            [settings->_root layoutIfNeeded];
        });
    }
}

// The scene's geometry (a turn, or the game moving to the other screen of an iPhone Duo, with
// its own corners): the border again.
- (void)observeScene {
    UIWindowScene *scene = _root.window.windowScene;
    if (!scene || scene == _observedScene) return;
    [_observedScene removeObserver:self forKeyPath:@"effectiveGeometry"];
    _observedScene = scene;
    [scene addObserver:self forKeyPath:@"effectiveGeometry" options:0 context:NULL];
}
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    (void)keyPath; (void)object; (void)change; (void)context;
    __weak PocketSettings *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf applySafeArea]; });
}

- (AKTouchControls *)trackpad {
    UIView *controls = _host.pocketTouchControls;
    return [controls isKindOfClass:AKTouchControls.class] ? (AKTouchControls *)controls : nil;
}
- (BOOL)buttonsHidden { return boolSetting(ButtonsHiddenKey, !isPhone()); }

// Shown: [handle][gear][trackpad][keyboard] from the chosen corner (bottom right unless chosen)
// outward, in a row or a column, the keyboard's button at the corner. Hidden: the handle alone,
// half see-through, at the corner. Over the whole screen they sit in its corner, clear of the
// rounded edge but not of the safe area's side: on a screen whose camera is at a side (an iPhone
// in landscape, the iPhone Duo's outer screen in portrait), the safe area's side inset runs the
// whole height, and the buttons stopped where the border would end. Inside the safe-area border,
// at its edge. At the bottom they keep above the keyboard; at the top, below the safe area's top
// (a notch, a Dynamic Island) and clear of the rounded corner.
//
// With the border on, the strip it leaves beside the game takes them when they fit (stripFor), in a column
// whatever the direction chosen, so that nothing covers the game: on the side of the chosen corner, or else on the
// other one (the iPhone Duo's outer screen has a strip on its camera's side only).
static const CGFloat StripWidth = 44;   // the buttons' own

// What the camera covers of a strip rect of the root view, top to bottom; CGRectNull for nothing. iOS says from 27.1
// on, exactly on some screens; on others, and before, the strip as a whole is the camera's side, and the camera is
// in its middle: a Dynamic Island in a wide one, the older and longer notch in a narrow one.
- (CGRect)cameraIn:(CGRect)strip left:(BOOL)left {
    UIView *root = _root;
    BOOL camera = NO;
    CGRect covered = CGRectNull;
    // (called by name: a build with an older SDK has it too)
    Class kinds = NSClassFromString(@"UIViewReservedRegionKind");
    SEL regions = NSSelectorFromString(@"reservedRegionsOfKind:"), occlusion = NSSelectorFromString(@"occlusionRegionKind");
    if ([kinds respondsToSelector:occlusion] && [root respondsToSelector:regions]) {
        id kind = ((id (*)(id, SEL))objc_msgSend)(kinds, occlusion);
        for (id region in ((NSArray *(*)(id, SEL, id))objc_msgSend)(root, regions, kind)) {
            CGRect part = CGRectIntersection([[region valueForKey:@"frame"] CGRectValue], strip);
            if (CGRectIsNull(part) || CGRectIsEmpty(part)) continue;
            if (part.size.height > strip.size.height * 0.9) camera = YES;
            else covered = CGRectUnion(covered, part);
        }
    } else {
        // (home button side: the camera is opposite. LandscapeRight has it on the left.)
        UIInterfaceOrientation orientation = root.window.windowScene.interfaceOrientation;
        camera = isPhone() && (left ? orientation == UIInterfaceOrientationLandscapeRight : orientation == UIInterfaceOrientationLandscapeLeft);
    }
    if (!camera) return covered;
    CGFloat half = strip.size.width >= 55 ? 70 : 112;
    return CGRectUnion(covered, CGRectMake(strip.origin.x, CGRectGetMidY(strip) - half, strip.size.width, 2 * half));
}

// The strip a column of length fits in, from the chosen corner's end; found NO when none does.
- (ButtonStrip)stripFor:(CGFloat)length corner:(ButtonsCorner)corner {
    ButtonStrip strip = {0};
    UIView *root = _root, *host = _host;
    if (!boolSetting(SafeAreaKey, NO) || CGRectIsEmpty(root.bounds)) return strip;
    CGRect whole = root.bounds, game = host.frame;
    UIEdgeInsets safe = root.safeAreaInsets;
    // The column's ends: clear of the rounded corners, and at the bottom of the home indicator, as placeButton has them.
    CGFloat first = MAX(cornerInset(root.window.windowScene.screen ?: UIScreen.mainScreen), safe.top + 8);
    CGFloat last = whole.size.height - safe.bottom - 8;
    for (int side = 0; side < 2; side++) {
        BOOL left = cornerIsLeft(corner) != (side == 1);
        CGFloat width = left ? CGRectGetMinX(game) : CGRectGetMaxX(whole) - CGRectGetMaxX(game);
        if (width < StripWidth) continue;
        CGRect camera = [self cameraIn:CGRectMake(left ? 0 : CGRectGetMaxX(game), 0, width, whole.size.height) left:left];
        CGFloat above = CGRectIsNull(camera) ? last : MIN(last, CGRectGetMinY(camera) - 8);   // the free part above the camera ends here
        CGFloat below = CGRectIsNull(camera) ? first : MAX(first, CGRectGetMaxY(camera) + 8);   // and the one below it starts here
        BOOL top = cornerIsTop(corner);
        // The chosen end first, then past the camera.
        if (top ? above - first >= length : last - below >= length) strip = (ButtonStrip){YES, left, width / 2, 0};
        else if (top && last - below >= length) strip = (ButtonStrip){YES, left, width / 2, below - first};
        else if (!top && above - first >= length) strip = (ButtonStrip){YES, left, width / 2, last - above};
        if (strip.found) return strip;
    }
    return strip;
}
// For all of them, folded away too: the handle stays on the side they come back to.
- (ButtonStrip)strip {
    return [self stripFor:(_host.pocketTouchControls ? 96 + 8 : 0) + 44 + 8 + 24 corner:cornerSetting()];
}
- (CGFloat)edgeInset {
    if (boolSetting(SafeAreaKey, NO)) return 12;
    return MAX(8, cornerInset(_root.window.windowScene.screen ?: UIScreen.mainScreen));
}
- (void)placeButton {
    UIView<PocketGameHost> *host = _host;
    if (_buttonPlace) [NSLayoutConstraint deactivateConstraints:_buttonPlace];
    UIView *controls = host.pocketTouchControls;
    // Tolkara places its controls itself (translation/AppKit/AppKit.m: 96 x 44 at the safe area's
    // bottom right); they go with the rest here instead.
    for (NSLayoutConstraint *constraint in host.constraints)
        if (controls && (constraint.firstItem == controls || constraint.secondItem == controls)) constraint.active = NO;
    for (NSLayoutConstraint *constraint in controls.constraints)
        if (constraint.firstItem == controls && !constraint.secondItem) constraint.active = NO;
    BOOL hidden = [self buttonsHidden];
    controls.hidden = hidden;
    _button.hidden = hidden;
    if (_badge) [self steamStatusChanged];
    if (hidden && [controls isKindOfClass:AKTouchControls.class]) [(AKTouchControls *)controls dismissKeyboard];

    ButtonsCorner corner = cornerSetting();
    ButtonStrip strip = _strip = [self strip];
    BOOL left = strip.found ? strip.left : cornerIsLeft(corner), top = cornerIsTop(corner);
    BOOL vertical = strip.found || boolSetting(ButtonsVerticalKey, NO);
    if ([controls isKindOfClass:AKTouchControls.class]) {
        AKTouchControls *touch = (AKTouchControls *)controls;
        touch.vertical = vertical;
        touch.keyboardFirst = vertical ? top : left;   // the keyboard's button at the corner
    }
    // The handle's chevron points the way the buttons go: into the corner to fold them away,
    // out of it to bring them back.
    NSString *into = vertical ? (top ? @"up" : @"down") : (left ? @"left" : @"right");
    NSString *outOf = vertical ? (top ? @"down" : @"up") : (left ? @"right" : @"left");
    [_handle setImage:[UIImage systemImageNamed:[@"chevron." stringByAppendingString:hidden ? outOf : into]] forState:UIControlStateNormal];
    _handle.alpha = hidden ? 0.6 : 1;
    _handle.accessibilityLabel = hidden ? @"Show the on-screen buttons" : @"Hide the on-screen buttons";

    CGFloat edge = [self edgeInset];
    NSMutableArray<NSLayoutConstraint *> *place = [NSMutableArray arrayWithArray:@[
        [_button.widthAnchor constraintEqualToConstant:44],
        [_button.heightAnchor constraintEqualToConstant:44],
        [_handle.widthAnchor constraintEqualToConstant:vertical ? 44 : 24],
        [_handle.heightAnchor constraintEqualToConstant:vertical ? 24 : 44]]];
    if (controls) [place addObjectsFromArray:@[[controls.widthAnchor constraintEqualToConstant:vertical ? 44 : 96],
                                               [controls.heightAnchor constraintEqualToConstant:vertical ? 96 : 44]]];
    // Against the corner's side (left or right) and its end (top or bottom).
    UIView *root = _root;
    void (^side)(UIView *) = ^(UIView *view) {
        if (strip.found) {
            [place addObject:strip.left ? [view.centerXAnchor constraintEqualToAnchor:root.leftAnchor constant:strip.center]
                                        : [view.centerXAnchor constraintEqualToAnchor:root.rightAnchor constant:-strip.center]];
            return;
        }
        [place addObject:left ? [view.leftAnchor constraintEqualToAnchor:host.leftAnchor constant:edge]
                              : [view.rightAnchor constraintEqualToAnchor:host.rightAnchor constant:-edge]];
    };
    void (^end)(UIView *) = ^(UIView *view) {
        if (strip.found) {
            CGFloat inset = cornerInset(root.window.windowScene.screen ?: UIScreen.mainScreen);
            [place addObject:top ? [view.topAnchor constraintEqualToAnchor:root.topAnchor constant:MAX(inset, root.safeAreaInsets.top + 8) + strip.skip]
                                 : [view.bottomAnchor constraintEqualToAnchor:root.keyboardLayoutGuide.topAnchor constant:-8 - strip.skip]];
            return;
        }
        if (!top) { [place addObject:[view.bottomAnchor constraintEqualToAnchor:host.keyboardLayoutGuide.topAnchor constant:-8]]; return; }
        NSLayoutConstraint *up = [view.topAnchor constraintEqualToAnchor:host.topAnchor];
        up.priority = UILayoutPriorityDefaultLow;
        [place addObjectsFromArray:@[[view.topAnchor constraintGreaterThanOrEqualToAnchor:host.safeAreaLayoutGuide.topAnchor constant:8],
                                     [view.topAnchor constraintGreaterThanOrEqualToAnchor:host.topAnchor constant:edge], up]];
    };
    // Each in turn from the corner: the first against it, the next beyond the one before.
    void (^next)(UIView *, UIView *) = ^(UIView *view, UIView *previous) {
        if (!previous) { side(view); end(view); return; }
        if (vertical) {
            side(view);
            [place addObject:top ? [view.topAnchor constraintEqualToAnchor:previous.bottomAnchor constant:8]
                                 : [view.bottomAnchor constraintEqualToAnchor:previous.topAnchor constant:-8]];
        } else {
            end(view);
            [place addObject:left ? [view.leftAnchor constraintEqualToAnchor:previous.rightAnchor constant:8]
                                  : [view.rightAnchor constraintEqualToAnchor:previous.leftAnchor constant:-8]];
        }
    };
    if (controls) {
        next(controls, nil);
        _reach.target = controls;
        [place addObjectsFromArray:@[[_reach.leftAnchor constraintEqualToAnchor:controls.leftAnchor],
                                     [_reach.rightAnchor constraintEqualToAnchor:controls.rightAnchor],
                                     [_reach.topAnchor constraintEqualToAnchor:controls.topAnchor],
                                     [_reach.bottomAnchor constraintEqualToAnchor:controls.bottomAnchor]]];
    }
    next(_button, controls);
    next(_handle, hidden ? nil : _button);
    _buttonPlace = place;
    [NSLayoutConstraint activateConstraints:_buttonPlace];
    [self placeAround];
}

// What shares the screen's edges with the buttons: the notice at the top, or at the bottom
// while the buttons are at the top; the performance overlay at the top left, or the top right
// while the buttons are there.
- (void)placeAround {
    UIView<PocketGameHost> *host = _host;
    if (!_overlay || !_noticePill || !host) return;
    if (_aroundPlace) [NSLayoutConstraint deactivateConstraints:_aroundPlace];
    ButtonsCorner corner = cornerSetting();
    UILayoutGuide *safe = host.safeAreaLayoutGuide, *rootSafe = _root.safeAreaLayoutGuide;
    _aroundPlace = @[
        corner == CornerTopLeft ? [_overlay.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-6]
                                : [_overlay.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:6],
        [_overlay.topAnchor constraintEqualToAnchor:safe.topAnchor constant:6],
        cornerIsTop(corner) ? [_noticePill.bottomAnchor constraintEqualToAnchor:rootSafe.bottomAnchor constant:-8]
                            : [_noticePill.topAnchor constraintEqualToAnchor:rootSafe.topAnchor constant:8],
    ];
    [NSLayoutConstraint activateConstraints:_aroundPlace];
}

- (void)toggleButtons {
    [NSUserDefaults.standardUserDefaults setBool:![self buttonsHidden] forKey:ButtonsHiddenKey];
    [UIView animateWithDuration:0.2 animations:^{
        [self placeButton];
        [self->_root layoutIfNeeded];
    }];
    AKLog(@"settings: on-screen buttons %@", [self buttonsHidden] ? @"hidden" : @"shown");
}

- (void)applyOverlay {
    BOOL shown = boolSetting(OverlayKey, NO);
    _overlay.hidden = !shown;
    [_overlayTimer invalidate];
    _overlayTimer = nil;
    if (!shown) return;
    _sampledFrames = 0; _sampledTime = 0;
    [self updateOverlay];
    __weak PocketSettings *weakSelf = self;
    _overlayTimer = [NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        (void)timer;
        [weakSelf updateOverlay];
    }];
    [NSRunLoop.mainRunLoop addTimer:_overlayTimer forMode:NSRunLoopCommonModes];
}

- (NSInteger)screenMaximum {
    UIScreen *screen = _root.window.windowScene.screen ?: UIScreen.mainScreen;
    return MAX(1, screen.maximumFramesPerSecond);
}

// Frames presented since the last look, over the time between their presentations.
- (void)updateOverlay {
    NSDictionary<NSString *, NSNumber *> *sample = [pacing() sample];
    uint64_t frames = sample[@"frames"].unsignedLongLongValue;
    double last = sample[@"lastPresented"].doubleValue, longest = sample[@"longestGap"].doubleValue;
    double asked = sample[@"gameInterval"].doubleValue;
    NSString *rate = @"-- fps", *time = @"--";
    if (_sampledTime > 0 && frames > _sampledFrames && last > _sampledTime) {
        double fps = (frames - _sampledFrames) / (last - _sampledTime);
        rate = [NSString stringWithFormat:@"%.0f fps", fps];
        time = [NSString stringWithFormat:@"%.1f", 1000 / fps];
    } else if (_sampledTime > 0 && CACurrentMediaTime() - _sampledTime > 1) {
        rate = @"0 fps";
    }
    if (frames != _sampledFrames) { _sampledFrames = frames; _sampledTime = last; }
    if (!_sampledTime && last > 0) _sampledTime = last;
    NSInteger cap = frameRateSetting(), maximum = [self screenMaximum], target = cap && cap < maximum ? cap : maximum;
    // The game's own rate, when it differs: below the target, the game holds the rate there.
    long game = asked > 0 ? lround(1 / asked) : 0;
    // What holds a frame back: the GPU's time for a frame, and the wait for a drawable (the
    // display, or the GPU still on earlier frames).
    _overlayText.text = [NSString stringWithFormat:@"%@  %@ ms\ntarget %@%ld%@  worst %.0f ms\ngpu %.1f ms  wait %.1f ms", rate, time,
                         target == maximum ? @"max " : @"", (long)target,
                         game && game != target ? [NSString stringWithFormat:@" (game %ld)", game] : @"", longest * 1000,
                         sample[@"gpuTime"].doubleValue * 1000, sample[@"drawableWait"].doubleValue * 1000];
}

- (void)applyFrameRate {
    NSInteger rate = frameRateSetting();
    Class<PocketPresentationPacing> presentation = pacing();
    if (!presentation) { AKLog(@"settings: no presentation pacing in the Metal adapter; frame rate unchanged"); return; }
    [presentation setMinimumInterval:rate ? 1.0 / rate : 0];
    // The screen at the target rate: a ProMotion screen runs at what the app's display links ask.
    NSInteger maximum = [self screenMaximum];
    float target = rate && rate < maximum ? (float)rate : (float)maximum;
    if (!_displayLink) {
        _displayLink = [CADisplayLink displayLinkWithTarget:[PocketDisplayRate new] selector:@selector(tick:)];
        [_displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
    _displayLink.preferredFrameRateRange = CAFrameRateRangeMake(target > 60 ? 60 : target, target, target);
    AKLog(@"settings: frame rate %@", rate ? [NSString stringWithFormat:@"capped at %ld", (long)rate] : @"as fast as the screen allows");
    if (!_overlay.hidden) [self updateOverlay];
}

- (void)applyOrientation {
    [self observeScene];
    [self applySafeArea];
    UIViewController *controller = _controller;
    [controller setNeedsUpdateOfSupportedInterfaceOrientations];
    UIWindowScene *scene = controller.viewIfLoaded.window.windowScene;
    if (!scene) return;
    UIWindowSceneGeometryPreferencesIOS *preferences =
        [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:PocketSettingsOrientations()];
    [scene requestGeometryUpdateWithPreferences:preferences errorHandler:^(NSError *error) {
        AKLog(@"settings: orientation %@ not taken: %@", orientationSetting(), error.localizedDescription);
    }];
}

// --- the settings, as the sheet and the demo change them ----------------------------------------
- (BOOL)cursor { return [self trackpad].trackpadEnabled; }
- (void)setOverlay:(BOOL)on {
    [NSUserDefaults.standardUserDefaults setBool:on forKey:OverlayKey];
    [self applyOverlay];
    AKLog(@"settings: performance overlay %@", on ? @"on" : @"off");
}
- (void)setFrameRate:(NSInteger)rate {
    [NSUserDefaults.standardUserDefaults setInteger:rate forKey:FrameRateKey];
    [self applyFrameRate];
}
- (void)setOrientation:(NSString *)orientation {
    [NSUserDefaults.standardUserDefaults setObject:orientation forKey:OrientationKey];
    AKLog(@"settings: orientation %@", orientation);
    [self applyOrientation];
}
- (void)setSafeArea:(BOOL)on {
    [NSUserDefaults.standardUserDefaults setBool:on forKey:SafeAreaKey];
    AKLog(@"settings: safe-area border %@", on ? @"on" : @"off");
    [self applySafeArea];
}
- (void)setCursor:(BOOL)cursor {
    [self trackpad].trackpadEnabled = cursor;
    [NSUserDefaults.standardUserDefaults setBool:cursor forKey:AKTouchTrackpadDefaultsKey];
    [_host pocketInputChanged];
    AKLog(@"settings: input %@", cursor ? @"cursor" : @"touch");
}
// Three fingers tapped the game: the other input, without a trip to the settings. (With three fingers down neither input
// clicks: touch takes them for a pinch, and patch 0025 keeps the touch trackpad's middle click to its button's menu.)
- (void)threeFingersTapped {
    // (after the fingers' last events, which belong to the input they began in)
    dispatch_async(dispatch_get_main_queue(), ^{
        BOOL cursor = ![self cursor];
        [self setCursor:cursor];
        [[UIImpactFeedbackGenerator new] impactOccurred];
        [self showNotice:cursor ? @"Cursor: slide to move it, tap to click" : @"Touch: tap where you want to click" for:2.5];
    });
}
- (void)setCursorSpeed:(double)speed { [NSUserDefaults.standardUserDefaults setDouble:speed forKey:AKTouchSpeedDefaultsKey]; }
- (void)setPinch:(BOOL)on {
    [NSUserDefaults.standardUserDefaults setBool:on forKey:AKTouchPinchDefaultsKey];
    [_host pocketInputChanged];
    AKLog(@"settings: pinch to zoom %@", on ? @"on" : @"off");
}

- (void)setButtonsCorner:(ButtonsCorner)corner {
    [NSUserDefaults.standardUserDefaults setObject:Corners[corner] forKey:ButtonsCornerKey];
    AKLog(@"settings: on-screen buttons at %@", Corners[corner]);
    [self movedButtons];
}
- (void)setButtonsVertical:(BOOL)vertical {
    [NSUserDefaults.standardUserDefaults setBool:vertical forKey:ButtonsVerticalKey];
    AKLog(@"settings: on-screen buttons %@", vertical ? @"in a column" : @"in a row");
    [self movedButtons];
}
- (void)movedButtons {
    [UIView animateWithDuration:0.2 animations:^{
        [self placeButton];
        [self->_root layoutIfNeeded];
    }];
}

- (void)openPanel {
    UIViewController *controller = _controller;
    if (_panel || !controller || controller.presentedViewController) return;
    UIView *controls = _host.pocketTouchControls;
    if ([controls isKindOfClass:AKTouchControls.class]) [(AKTouchControls *)controls dismissKeyboard];
    _noticePill.hidden = YES;   // the sheet says it all; the notice comes back with the game
    _panel = [[PocketSettingsPanel alloc] initWithSettings:self];
    UINavigationController *sheet = [[PocketSheetNavigation alloc] initWithRootViewController:_panel];
    sheet.modalPresentationStyle = UIModalPresentationFormSheet;
    sheet.view.tintColor = PocketGold();
    sheet.presentationController.delegate = self;
    sheet.view.accessibilityIdentifier = @"pocket.settings.panel";
    [controller presentViewController:sheet animated:YES completion:nil];
    AKLog(@"settings: sheet open");
}
- (void)closePanel {
    if (!_panel) return;
    [_panel dismissViewControllerAnimated:YES completion:nil];
    [self panelClosed];
}
// Done, or the sheet swiped away.
- (void)presentationControllerDidDismiss:(__unused UIPresentationController *)presentation { [self panelClosed]; }
- (void)panelClosed {
    if (!_panel) return;
    _panel = nil;
    _noticePill.hidden = NO;
    [_host becomeFirstResponder];   // the keyboard's keys go to the game again
    AKLog(@"settings: sheet closed");
}

// --settings-demo: the sheet closes, then each setting changes in turn over the game, where its
// effect shows (the sheet covers the whole game on a phone), three seconds apart.
- (void)demoStep:(NSUInteger)step {
    NSArray<NSNumber *> *rates = frameRates([self screenMaximum]);
    switch (step) {
        case 0: {   // from the defaults, so each step below shows its change
            [self closePanel];
            [self setOverlay:NO];
            [self setFrameRate:0];
            [self setSafeArea:NO];
            [self setCursor:NO];
            [self setOrientation:@"device"];
            if ([self buttonsHidden]) [self toggleButtons];
            break;
        }
        case 1: [self setOverlay:YES]; break;
        case 2: if ([rates containsObject:@30]) [self setFrameRate:30]; break;
        case 3: [self setFrameRate:0]; break;
        case 4: [self setSafeArea:!boolSetting(SafeAreaKey, NO)]; break;
        case 5: [self setSafeArea:!boolSetting(SafeAreaKey, NO)]; break;
        case 6: [self setCursor:![self cursor]]; break;
        case 7: [self setCursor:![self cursor]]; break;
        case 8: [self toggleButtons]; break;
        case 9: [self toggleButtons]; break;
        case 10: [self setOverlay:NO]; break;
        case 11: [self setOrientation:@"portrait"]; break;
        case 12: [self setOrientation:@"device"]; break;
        default: return;
    }
    AKLog(@"settings demo: step %lu done", (unsigned long)step);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self demoStep:step + 1]; });
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_observedScene removeObserver:self forKeyPath:@"effectiveGeometry"];
    [_overlayTimer invalidate];
    [_displayLink invalidate];
}
@end

void PocketSettingsAttach(UIViewController *controller, UIView<PocketGameHost> *host) {
    PocketSettings *settings = [[PocketSettings alloc] initWithController:controller host:host];
    objc_setAssociatedObject(controller, &settingsKey, settings, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [NSNotificationCenter.defaultCenter postNotificationName:GameStartedNotification object:nil];
    // At the main menu, about: the sign-in is offered there if the game started without Steam;
    // not in a development run that opens the settings itself.
    for (NSString *argument in NSProcessInfo.processInfo.arguments)
        if ([@[@"--open-settings", @"--open-builds", @"--open-about", @"--settings-demo"] containsObject:argument]) return;
    __weak UIViewController *weakController = controller;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MainMenuDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIViewController *presenter = weakController;
        if (presenter && !presenter.presentedViewController) gameReady(presenter);
    });
}
