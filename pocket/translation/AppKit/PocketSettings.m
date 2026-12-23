// The in-game settings (docs/architecture.md, "In-game settings"): a gear button beside
// Tolkara's on-screen controls opens a sheet in iOS's own style. Every choice is kept in
// NSUserDefaults (PocketChoices.h) and takes effect at once:
//
// - Performance overlay and frame rate: PocketPerformance.h. The overlay sits in the top left
//   corner inside the safe area, or the top right while the buttons are at the top left.
// - Orientation: landscape, portrait, or as the device is held. The game's window takes the
//   view's size, so portrait gives the game a portrait window. The launcher keeps Info.plist's
//   orientations (patch 0012).
// - Safe-area border: the game's view inside the safe area (notch, Dynamic Island, rounded
//   corners, home indicator), black around it; UIKit gives each screen's own insets. Off by
//   default: the game uses the whole screen.
// - Input: touch (a finger is the mouse, where it touches) or cursor (Tolkara's touch
//   trackpad: slide to move the cursor, tap to click, double-tap or tap with two fingers to
//   right-click, two fingers to scroll); and pinch to zoom, two fingers pinching as the
//   scroll wheel in either mode (translation/AppKit, pocket/patches/0025).
// - The on-screen buttons: PocketScreenButtons.h. With them at the top, a notice shows at the
//   bottom instead.
//
// The sheet itself is PocketSettingsPanel.m. What it shows of Steam and of updates is the launcher's
// (another image: PocketByName.h).
//
// Development: --open-settings opens the sheet when the game's window appears (--open-about,
// scrolled to About); --settings-demo then closes it and changes the settings one by one over the
// game, three seconds apart.
#import "PocketSettings.h"
#import "AKSupport.h"
#import "PocketPerformance.h"
#import "PocketScreenButtons.h"
#import "PocketSettingsPanel.h"
#import "../../launcher/Pocket/PocketAppUpdates.h"
#import "../../launcher/Pocket/PocketGameUpdates.h"
#import "../../launcher/Pocket/PocketSteamLaunch.h"
#import "../../launcher/Pocket/PocketSteamPlaying.h"
#import "../../launcher/Pocket/PocketSteamSession.h"
#import "../../launcher/Pocket/PocketTheme.h"
#import <objc/runtime.h>

static const NSTimeInterval MainMenuDelay = 6;   // from the game's window to its main menu, about
static const NSTimeInterval MainMenuAgain = 2;   // while something is still over the game then

UIInterfaceOrientationMask PocketSettingsOrientations(void) {
    NSString *orientation = PocketChosenOrientation();
    if ([orientation isEqualToString:@"portrait"])
        return PocketIsPhone() ? UIInterfaceOrientationMaskPortrait : UIInterfaceOrientationMaskPortrait | UIInterfaceOrientationMaskPortraitUpsideDown;
    if ([orientation isEqualToString:@"device"])
        return PocketIsPhone() ? UIInterfaceOrientationMaskAllButUpsideDown : UIInterfaceOrientationMaskAll;
    return UIInterfaceOrientationMaskLandscape;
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

@interface PocketSettings : NSObject <PocketSettingsOwner, UIAdaptivePresentationControllerDelegate>
@end

@implementation PocketSettings {
    __weak UIViewController *_controller;
    __weak UIView<PocketGameHost> *_host;
    __weak UIView *_root;
    __weak UIWindowScene *_observedScene;
    NSArray<NSLayoutConstraint *> *_insideSafeArea, *_wholeScreen, *_aroundPlace;
    PocketScreenButtons *_buttons;
    PocketPerformance *_performance;
    PocketSettingsPanel *_panel;
    UILabel *_notice;
    UIView *_badge, *_noticePill;
    PocketSteamState _shownSteamState;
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
    __weak PocketSettings *weakSelf = self;
    _buttons = [[PocketScreenButtons alloc] initWithRoot:root host:host open:^{ [weakSelf openPanel]; }];
    _performance = [[PocketPerformance alloc] initWithRoot:root];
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
    [_performance applyOverlay];
    [_performance applyFrameRate];
    [self makeSteamStatus];
    [self placeAround];
    _buttons.placed = ^{
        [weakSelf placeAround];
        [weakSelf steamStatusChanged];   // (the badge goes with the gear)
    };
    AKLog(@"settings: overlay=%d frame rate=%ld orientation=%@ safe area=%d input=%@ pinch=%d buttons %@ at %@%@",
          PocketChoice(PocketOverlayKey, NO), (long)PocketChosenFrameRate(), PocketChosenOrientation(), PocketChoice(PocketSafeAreaKey, NO),
          self.cursor ? @"cursor" : @"touch", AKTouchPinchScrolls(), _buttons.hidden ? @"hidden" : @"shown",
          PocketCorners[PocketChosenCorner()], PocketChoice(PocketButtonsVerticalKey, NO) ? @", vertical" : @"");

    // The window is shown once the controller is its root: then turn it as chosen.
    NSArray<NSString *> *arguments = NSProcessInfo.processInfo.arguments;
    BOOL demo = [arguments containsObject:@"--settings-demo"], about = [arguments containsObject:@"--open-about"];
    BOOL open = demo || about || [arguments containsObject:@"--open-settings"];
    dispatch_async(dispatch_get_main_queue(), ^{ [self applyOrientation]; });
    // The sheet once the window has turned and settled, as a tap on the gear would open it.
    if (open) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [self openPanel];
        if (about) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ [self->_panel showAbout]; });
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
        [_badge.topAnchor constraintEqualToAnchor:_buttons.gear.topAnchor constant:1],
        [_badge.trailingAnchor constraintEqualToAnchor:_buttons.gear.trailingAnchor constant:-1],
        [_noticePill.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [_noticePill.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor constant:-40],
        [_noticePill.heightAnchor constraintGreaterThanOrEqualToConstant:36],
        [_notice.leadingAnchor constraintEqualToAnchor:_noticePill.leadingAnchor constant:18],
        [_notice.trailingAnchor constraintEqualToAnchor:_noticePill.trailingAnchor constant:-18],
        [_notice.topAnchor constraintEqualToAnchor:_noticePill.topAnchor constant:8],
        [_notice.bottomAnchor constraintEqualToAnchor:_noticePill.bottomAnchor constant:-8],
    ]];
    _shownSteamState = LAUNCHER(PocketSteamCurrentState, PocketSteamStateOff, NULL);
    [self steamStatusChanged];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(steamStatusChanged) name:PocketSteamStatusDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(appUpdateChanged) name:PocketAppUpdateDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(steamStatusChanged) name:PocketBuildsDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(noticeArrived:) name:PocketNoticeNotification object:nil];
}
- (void)noticeArrived:(NSNotification *)notification {
    NSString *text = notification.userInfo[@"text"];
    if (text) [self showNotice:text];
}

- (void)steamStatusChanged {
    NSString *text = nil;
    PocketSteamState state = LAUNCHER(PocketSteamCurrentState, PocketSteamStateOff, &text);
    BOOL problem = state == PocketSteamStateUnreachable || state == PocketSteamStateSignInNeeded;
    BOOL steam = problem || state == PocketSteamStateConnecting || state == PocketSteamStateWarning, update = LAUNCHER(PocketAppUpdateAvailable, nil, NULL) != nil || LAUNCHER(PocketBuildsNeedsRestart, NO);
    _badge.hidden = !(steam || update) || _buttons.gear.hidden;   // (a Steam problem first; else a new Brighter Pocket or a game update that waits, blue)
    _badge.backgroundColor = problem ? UIColor.systemRedColor : steam ? UIColor.systemYellowColor : UIColor.systemBlueColor;
    [_panel steamStatusChanged];
    // A notice when it goes wrong, or right again after going wrong; not for every check. Another device playing
    // (the warning) has the launcher's own question (PocketSteamPlaying.h): not said twice.
    BOOL wasProblem = _shownSteamState == PocketSteamStateUnreachable || _shownSteamState == PocketSteamStateSignInNeeded;
    if (text && state != _shownSteamState && (problem || (wasProblem && state == PocketSteamStateSignedIn)))
        [self showNotice:state == PocketSteamStateSignedIn ? @"Connected to Steam again." : text];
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
    [self closePanelThen:^{ LAUNCHER(PocketSteamPlayHere, (void)0); }];
}
- (void)signInToSteam {
    // Over the game once the sheet has gone: the sign-in is a sheet of its own.
    UIViewController *controller = _controller;
    if (controller) [self closePanelThen:^{ LAUNCHER(PocketSteamSignInAgain, (void)0, controller); }];
}

// --- applying each setting ----------------------------------------------------------------
// Inside the safe area and clear of the corners: each edge at whichever is further in, the
// safe area's or the corner inset.
- (NSArray<NSLayoutConstraint *> *)insideConstraints {
    UIView *root = _root, *host = _host;
    UILayoutGuide *safe = root.safeAreaLayoutGuide;
    CGFloat c = PocketCornerInset(root);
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
    BOOL inside = PocketChoice(PocketSafeAreaKey, NO);
    if (_insideSafeArea) [NSLayoutConstraint deactivateConstraints:_insideSafeArea];
    [NSLayoutConstraint deactivateConstraints:_wholeScreen];
    _insideSafeArea = [self insideConstraints];
    [NSLayoutConstraint activateConstraints:inside ? _insideSafeArea : _wholeScreen];
    [_root setNeedsLayout];
    [_root layoutIfNeeded];
    if (!_buttons) return;
    [_buttons place];   // (after the layout: where the border is decides where they fit)
    [_root layoutIfNeeded];
    [_buttons settle];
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

// What shares the screen's edges with the buttons: the notice at the top, or at the bottom
// while the buttons are at the top; the performance overlay at the top left, or the top right
// while the buttons are there.
- (void)placeAround {
    UIView<PocketGameHost> *host = _host;
    UIView *overlay = _performance.overlay;
    if (!host) return;
    if (_aroundPlace) [NSLayoutConstraint deactivateConstraints:_aroundPlace];
    PocketCorner corner = PocketChosenCorner();
    UILayoutGuide *safe = host.safeAreaLayoutGuide, *rootSafe = _root.safeAreaLayoutGuide;
    _aroundPlace = @[
        corner == PocketCornerTopLeft ? [overlay.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-6]
                                      : [overlay.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:6],
        [overlay.topAnchor constraintEqualToAnchor:safe.topAnchor constant:6],
        PocketCornerIsTop(corner) ? [_noticePill.bottomAnchor constraintEqualToAnchor:rootSafe.bottomAnchor constant:-8]
                                  : [_noticePill.topAnchor constraintEqualToAnchor:rootSafe.topAnchor constant:8],
    ];
    [NSLayoutConstraint activateConstraints:_aroundPlace];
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
        AKLog(@"settings: orientation %@ not taken: %@", PocketChosenOrientation(), error.localizedDescription);
    }];
}

// --- the settings, as the sheet and the demo change them ----------------------------------------
- (BOOL)cursor { return PocketTouchControlsOf(_host).trackpadEnabled; }
- (NSInteger)screenMaximum { return _performance.screenMaximum; }
- (void)setOverlay:(BOOL)on {
    [NSUserDefaults.standardUserDefaults setBool:on forKey:PocketOverlayKey];
    [_performance applyOverlay];
    AKLog(@"settings: performance overlay %@", on ? @"on" : @"off");
}
- (void)setFrameRate:(NSInteger)rate {
    [NSUserDefaults.standardUserDefaults setInteger:rate forKey:PocketFrameRateKey];
    [_performance applyFrameRate];
}
- (void)setOrientation:(NSString *)orientation {
    [NSUserDefaults.standardUserDefaults setObject:orientation forKey:PocketOrientationKey];
    AKLog(@"settings: orientation %@", orientation);
    [self applyOrientation];
}
- (void)setSafeArea:(BOOL)on {
    [NSUserDefaults.standardUserDefaults setBool:on forKey:PocketSafeAreaKey];
    AKLog(@"settings: safe-area border %@", on ? @"on" : @"off");
    [self applySafeArea];
}
- (void)setCursor:(BOOL)cursor {
    PocketTouchControlsOf(_host).trackpadEnabled = cursor;
    [NSUserDefaults.standardUserDefaults setBool:cursor forKey:AKTouchTrackpadDefaultsKey];
    [_host pocketInputChanged];
    AKLog(@"settings: input %@", cursor ? @"cursor" : @"touch");
}
// Three fingers tapped the game: the other input, without a trip to the settings. (With three fingers down neither input
// clicks: touch takes them for a pinch, and patch 0025 keeps the touch trackpad's middle click to its button's menu.)
- (void)threeFingersTapped {
    // (after the fingers' last events, which belong to the input they began in)
    dispatch_async(dispatch_get_main_queue(), ^{
        BOOL cursor = !self.cursor;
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

- (void)setButtonsCorner:(PocketCorner)corner {
    [NSUserDefaults.standardUserDefaults setObject:PocketCorners[corner] forKey:PocketButtonsCornerKey];
    AKLog(@"settings: on-screen buttons at %@", PocketCorners[corner]);
    [_buttons placeAnimated];
}
- (void)setButtonsVertical:(BOOL)vertical {
    [NSUserDefaults.standardUserDefaults setBool:vertical forKey:PocketButtonsVerticalKey];
    AKLog(@"settings: on-screen buttons %@", vertical ? @"in a column" : @"in a row");
    [_buttons placeAnimated];
}

- (void)openPanel {
    UIViewController *controller = _controller;
    if (_panel || !controller || controller.presentedViewController) return;
    [PocketTouchControlsOf(_host) dismissKeyboard];
    _noticePill.hidden = YES;   // the sheet says it all; the notice comes back with the game
    _panel = [[PocketSettingsPanel alloc] initWithOwner:self];
    UINavigationController *sheet = [[PocketSheetNavigation alloc] initWithRootViewController:_panel];
    sheet.modalPresentationStyle = UIModalPresentationFormSheet;
    sheet.view.tintColor = PocketGold();
    sheet.presentationController.delegate = self;
    sheet.view.accessibilityIdentifier = @"pocket.settings.panel";
    [controller presentViewController:sheet animated:YES completion:nil];
    AKLog(@"settings: sheet open");
}
- (void)closePanel { [self closePanelThen:nil]; }
- (void)closePanelThen:(dispatch_block_t)then {
    if (_panel.presentingViewController) [_panel dismissViewControllerAnimated:YES completion:then];
    else if (then) then();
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
    NSArray<NSNumber *> *rates = PocketFrameRates(self.screenMaximum);
    switch (step) {
        case 0: {   // from the defaults, so each step below shows its change
            [self closePanel];
            [self setOverlay:NO];
            [self setFrameRate:0];
            [self setSafeArea:NO];
            [self setCursor:NO];
            [self setOrientation:@"device"];
            if (_buttons.hidden) [_buttons toggle];
            break;
        }
        case 1: [self setOverlay:YES]; break;
        case 2: if ([rates containsObject:@30]) [self setFrameRate:30]; break;
        case 3: [self setFrameRate:0]; break;
        case 4: [self setSafeArea:!PocketChoice(PocketSafeAreaKey, NO)]; break;
        case 5: [self setSafeArea:!PocketChoice(PocketSafeAreaKey, NO)]; break;
        case 6: [self setCursor:!self.cursor]; break;
        case 7: [self setCursor:!self.cursor]; break;
        case 8: [_buttons toggle]; break;
        case 9: [_buttons toggle]; break;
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
}
@end

// At the main menu, about: the sign-in is offered there if the game started without Steam, once
// nothing else is over the game (a question of the launcher's, an update).
static void atMainMenu(UIViewController *controller, NSTimeInterval after) {
    __weak UIViewController *weakController = controller;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(after * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIViewController *presenter = weakController;
        if (!presenter) return;
        if (presenter.presentedViewController) atMainMenu(presenter, MainMenuAgain);
        else LAUNCHER(PocketSteamGameReady, (void)0, presenter);
    });
}

void PocketSettingsAttach(UIViewController *controller, UIView<PocketGameHost> *host) {
    PocketSettings *settings = [[PocketSettings alloc] initWithController:controller host:host];
    objc_setAssociatedObject(controller, &settingsKey, settings, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [NSNotificationCenter.defaultCenter postNotificationName:PocketGameStartedNotification object:nil];
    // (not in a development run that opens the settings itself)
    for (NSString *argument in NSProcessInfo.processInfo.arguments)
        if ([@[@"--open-settings", @"--open-about", @"--settings-demo"] containsObject:argument]) return;
    atMainMenu(controller, MainMenuDelay);
}
