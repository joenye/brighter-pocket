#import "PocketSettingsPanel.h"
#import "AKSupport.h"
#import "PocketScreenButtons.h"
#import "TouchControls.h"
#import "../../launcher/Pocket/PocketAppUpdates.h"
#import "../../launcher/Pocket/PocketCompanion.h"
#import "../../launcher/Pocket/PocketGameUpdates.h"
#import "../../launcher/Pocket/PocketReports.h"
#import "../../launcher/Pocket/PocketSteamSession.h"
#import "../../launcher/Pocket/PocketTheme.h"
// The resolution the game is drawn at (translation/AppKit/AppKit.m, patch 0046).
CGFloat AKResolution(void);
void AKSetResolution(CGFloat share);

typedef NS_ENUM(NSInteger, PanelSection) { PanelUpdate, PanelSteam, PanelGame, PanelPocket, PanelDisplay, PanelControls, PanelHelp, PanelAbout, PanelSectionCount };
typedef NS_ENUM(NSInteger, PanelRow) {
    RowAppUpdate, RowSteamStatus, RowPlayHere, RowSignIn, RowSignOut, RowGameVersion, RowGameRestart, RowGameCheck, RowPocketVersion, RowWorksUntil, RowCheckUpdates,
    RowOverlay, RowFrameRate, RowResolution, RowOrientation, RowSafeArea,
    RowInput, RowCursorSpeed, RowPinch, RowButtonsCorner, RowButtonsDirection,
    RowShareReport, RowDiscord, RowAboutSource, RowAboutAtlas, RowAboutTolkara,
};
// The About section's links.
static NSString *const SourceURL = @"https://github.com/joenye/brighter-pocket";
static NSString *const WhatsNewURL = @"https://brighteratlas.com/whats-new?for=pocket";
static NSString *const DiscordURL = @"https://discord.gg/XQeGGaBexH";
static NSString *const AtlasURL = @"https://brighteratlas.com";
static NSString *const TolkaraURL = @"https://github.com/tolkara/tolkara";

@implementation PocketSettingsPanel {
    __weak id<PocketSettingsOwner> _owner;
    NSDate *_gameAsked, *_appAsked;   // when the player tapped each Check for Updates (its answer said a moment)
}

- (instancetype)initWithOwner:(id<PocketSettingsOwner>)owner {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _owner = owner;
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
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(buildsChanged) name:PocketBuildsDidChangeNotification object:nil];
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)done { [_owner closePanel]; }
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    PocketFitList(self);
}

- (NSArray<NSNumber *> *)rowsIn:(NSInteger)section {
    switch ((PanelSection)section) {
        case PanelUpdate: return LAUNCHER(PocketAppUpdateAvailable, nil, NULL) ? @[@(RowAppUpdate)] : @[];
        case PanelSteam:
            if (!LAUNCHER_HAS(PocketSteamCurrentState)) return @[];
            // Sign Out of Steam whenever there is a sign-in to end (not while signed out already).
            // Play Here while the game runs on another device (the warning).
            // (Sign In when signed out; signed in, Sign Out: another account is a sign-out and a sign-in)
            switch (LAUNCHER(PocketSteamCurrentState, PocketSteamStateOff, NULL)) {
                case PocketSteamStateOff: case PocketSteamStateSignInNeeded: return @[@(RowSteamStatus), @(RowSignIn)];
                case PocketSteamStateWarning: return @[@(RowSteamStatus), @(RowPlayHere), @(RowSignOut)];
                default: return @[@(RowSteamStatus), @(RowSignOut)];
            }
        // (the game's build and Brighter Pocket's version, each with Check for Updates: the same two rows)
        // (an update that waits for a restart takes Check for Updates's place: there is nothing left to check)
        case PanelGame:
            if (!LAUNCHER_HAS(PocketBuildsCheckNow)) return @[];
            return LAUNCHER(PocketBuildsNeedsRestart, NO) ? @[@(RowGameVersion), @(RowGameRestart)] : @[@(RowGameVersion), @(RowGameCheck)];
        // (the app's version and its own updates, under the game's builds)
        // (and until when Apple's signature lets it open: renewed from the companion)
        case PanelPocket: {
            NSMutableArray<NSNumber *> *rows = [NSMutableArray arrayWithObject:@(RowPocketVersion)];
            if (LAUNCHER(PocketSignatureExpiry, nil)) [rows addObject:@(RowWorksUntil)];
            if (LAUNCHER_HAS(PocketAppUpdatesCheckNow)) [rows addObject:@(RowCheckUpdates)];
            return rows;
        }
        case PanelDisplay: return @[@(RowOverlay), @(RowFrameRate), @(RowResolution), @(RowOrientation), @(RowSafeArea)];
        case PanelControls:
            return [_owner cursor] ? @[@(RowInput), @(RowCursorSpeed), @(RowPinch), @(RowButtonsCorner), @(RowButtonsDirection)]
                                      : @[@(RowInput), @(RowPinch), @(RowButtonsCorner), @(RowButtonsDirection)];
        case PanelHelp: return LAUNCHER_HAS(PocketShareReport) ? @[@(RowShareReport), @(RowDiscord)] : @[@(RowDiscord)];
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
    return @[@"Update", @"Steam", @"Brighter Shores", @"Brighter Pocket", @"Display", @"Controls", @"Help", @"About"][(NSUInteger)section];
}
- (NSString *)tableView:(__unused UITableView *)table titleForFooterInSection:(NSInteger)section {
    switch ((PanelSection)section) {
        case PanelUpdate:
            if (![self rowsIn:section].count) return nil;
            return [NSString stringWithFormat:@"To update, get the newest Brighter Pocket Companion on your %@, then choose Renew Pocket.", LAUNCHER(PocketCompanionComputer, @"Mac")];
        case PanelGame:
            return [self rowsIn:section].count && LAUNCHER(PocketBuildsNeedsRestart, NO)
                ? @"An update is downloaded. Restart Pocket to install it; until then the game may not let you log in." : nil;
        case PanelPocket:
            return LAUNCHER(PocketSignatureEndsSoon, NO) ? [NSString stringWithFormat:@"To keep playing after that, connect to your %@ and choose Renew Pocket in Brighter Pocket Companion.", LAUNCHER(PocketCompanionComputer, @"Mac")] : nil;
        case PanelHelp:
            return @"Something wrong? Share a bug report with us, on Discord for example. It has Pocket's logs, and leaves out your Steam name, password and sign-in.";
        case PanelDisplay: return @"Max is the screen's own rate; a lower cap saves battery. A lower resolution is smoother and saves battery, but looks softer. Rotate follows the way the device is held.";
        case PanelControls:
            return [_owner cursor] ? @"Slide to move the cursor, tap to click, double-tap or tap with two fingers to right-click, and drag two fingers to scroll. "
                                        @"Tap the game with three fingers to switch to Touch."
                                      : @"Tap where you want to click. Tap the game with three fingers to switch to Cursor.";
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
    PocketSteamState state = LAUNCHER(PocketSteamCurrentState, PocketSteamStateOff, &text);
    UIListContentConfiguration *content = PocketRowContent([UIListContentConfiguration cellConfiguration]);
    content.text = text ?: @"Not signed in to Steam.";
    NSString *symbol = @"person.crop.circle.badge.xmark";
    UIColor *color = PocketDimText();
    switch (state) {
        case PocketSteamStateSignedIn: symbol = @"checkmark.circle.fill"; color = PocketGood(); break;
        case PocketSteamStateConnecting: symbol = @"arrow.triangle.2.circlepath"; color = PocketWarn(); break;
        case PocketSteamStateWarning: symbol = @"exclamationmark.triangle.fill"; color = PocketWarn(); break;
        case PocketSteamStateUnreachable: symbol = @"wifi.exclamationmark"; color = PocketBad(); break;
        case PocketSteamStateSignInNeeded: symbol = @"exclamationmark.circle.fill"; color = PocketBad(); break;
        case PocketSteamStateOff: break;
    }
    UIImageView *mark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol]];
    mark.tintColor = color;
    cell.accessoryView = mark;
    return content;
}
- (void)steamStatusChanged {
    if (!self.isViewLoaded || ![self rowsIn:PanelSteam].count) return;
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
// A row that does something when tapped.
static void buttonRow(NSString *title, UIColor *color, UIListContentConfiguration *content, UITableViewCell *cell) {
    content.text = title;
    content.textProperties.color = color;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.accessibilityTraits = UIAccessibilityTraitButton;
}
// One that opens a web page: an arrow out of the app at its end.
static void linkRow(NSString *title, UIListContentConfiguration *content, UITableViewCell *cell) {
    buttonRow(title, PocketGold(), content, cell);
    UIImageView *arrow = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"arrow.up.right"]];
    arrow.tintColor = PocketDimText();
    cell.accessoryView = arrow;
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
    id<PocketSettingsOwner> settings = _owner;
    __weak PocketSettingsPanel *weakSelf = self;
    switch ([self rowAt:path]) {
        case RowAppUpdate: {
            NSString *headline = nil, *latest = LAUNCHER(PocketAppUpdateAvailable, nil, &headline);
            content = PocketRowContent([UIListContentConfiguration subtitleCellConfiguration]);
            content.text = [NSString stringWithFormat:@"Brighter Pocket %@ is available", latest];
            content.secondaryText = headline;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessibilityTraits = UIAccessibilityTraitLink;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            break;
        }
        case RowPocketVersion:
            content = versionContent(LAUNCHER(PocketAppVersion, nil));
            break;
        case RowWorksUntil:
            content = PocketRowContent([UIListContentConfiguration valueCellConfiguration]);
            content.text = @"Works Until";
            content.secondaryText = [NSDateFormatter localizedStringFromDate:LAUNCHER(PocketSignatureExpiry, nil) dateStyle:NSDateFormatterLongStyle timeStyle:NSDateFormatterNoStyle];
            if (LAUNCHER(PocketSignatureEndsSoon, NO)) content.secondaryTextProperties.color = PocketWarn();
            break;
        case RowCheckUpdates:
            // (a newer Brighter Pocket has the Update section: then not "up to date")
            content = [self checkContent:LAUNCHER(PocketAppUpdatesChecking, NO) status:nil checked:LAUNCHER(PocketAppUpdatesLastChecked, nil)
                                   asked:LAUNCHER(PocketAppUpdateAvailable, nil, NULL) ? nil : _appAsked cell:cell];
            break;
        case RowSteamStatus: content = steamContent(cell); break;
        case RowSignIn: buttonRow(@"Sign In to Steam", PocketGold(), content, cell); break;
        case RowPlayHere:
            buttonRow(@"Play Here", PocketGold(), content, cell);
            content.secondaryText = @"Closes the game on the other device.";
            break;
        case RowSignOut: buttonRow(@"Sign Out of Steam", PocketBad(), content, cell); break;
        case RowGameVersion:
            content = versionContent(LAUNCHER(PocketBuildsVersion, nil));
            break;
        case RowGameRestart: buttonRow(@"Restart to Update", PocketGold(), content, cell); break;
        case RowGameCheck:
            content = [self checkContent:LAUNCHER(PocketBuildsChecking, NO) status:LAUNCHER(PocketBuildsStatus, nil)
                                 checked:LAUNCHER(PocketBuildsLastChecked, nil) asked:_gameAsked cell:cell];
            break;
        case RowOverlay: {
            content.text = @"Performance Overlay";
            cell.accessoryView = [self toggle:PocketChoice(PocketOverlayKey, NO) change:^(BOOL on) { [settings setOverlay:on]; }];
            break;
        }
        case RowFrameRate: {
            content.text = @"Frame Rate";
            NSInteger maximum = [settings screenMaximum], cap = PocketChosenFrameRate();
            NSArray<NSNumber *> *rates = PocketFrameRates(maximum);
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
            CGSize pixels = PocketScreenOf(self.view).nativeBounds.size;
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
            for (NSUInteger i = 0; i < 3; i++) if ([PocketChosenOrientation() isEqualToString:PocketOrientations[i]]) selected = i;
            cell.accessoryView = [self popUp:@[@"Landscape", @"Portrait", @"Rotate"] selected:selected
                                      choose:^(NSUInteger i) { [settings setOrientation:PocketOrientations[i]]; }];
            break;
        }
        case RowSafeArea: {
            content.text = @"Keep Clear of Notch and Corners";   // (the buttons go beside the game then, where they fit: PocketScreenButtons.h)
            cell.accessoryView = [self toggle:PocketChoice(PocketSafeAreaKey, NO) change:^(BOOL on) { [settings setSafeArea:on]; }];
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
            cell.accessoryView = [self popUp:@[@"Bottom Right", @"Bottom Left", @"Top Right", @"Top Left"] selected:PocketChosenCorner()
                                      choose:^(NSUInteger i) { [settings setButtonsCorner:(PocketCorner)i]; }];
            break;
        }
        case RowButtonsDirection: {
            content.text = @"Button Layout";
            cell.accessoryView = [self popUp:@[@"Horizontal", @"Vertical"] selected:PocketChoice(PocketButtonsVerticalKey, NO) ? 1 : 0
                                      choose:^(NSUInteger i) { [settings setButtonsVertical:i == 1]; }];
            break;
        }
        case RowShareReport: buttonRow(@"Share Bug Report", PocketGold(), content, cell); break;
        case RowDiscord: linkRow(@"Get Help on Discord", content, cell); break;
        case RowAboutSource: linkRow(@"Brighter Pocket on GitHub", content, cell); break;
        case RowAboutAtlas: linkRow(@"Brighter Atlas", content, cell); break;
        case RowAboutTolkara: linkRow(@"Tolkara on GitHub", content, cell); break;
    }
    cell.contentConfiguration = content;
    return cell;
}
// (a row that can be tapped says so: buttonRow, linkRow)
- (BOOL)tableView:(UITableView *)table shouldHighlightRowAtIndexPath:(NSIndexPath *)path {
    return [table cellForRowAtIndexPath:path].selectionStyle != UITableViewCellSelectionStyleNone;
}
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table deselectRowAtIndexPath:path animated:YES];
    NSString *link = nil;
    switch ([self rowAt:path]) {
        case RowAppUpdate: link = WhatsNewURL; break;
        case RowSignIn: [_owner signInToSteam]; break;
        case RowPlayHere: [_owner playHere]; break;
        case RowSignOut: [self confirmSignOut]; break;
        case RowGameRestart: LAUNCHER(PocketBuildsRestart, (void)0); break;
        case RowGameCheck:
            _gameAsked = [NSDate date];
            LAUNCHER(PocketBuildsCheckNow, (void)0);
            break;
        case RowCheckUpdates:
            _appAsked = [NSDate date];
            LAUNCHER(PocketAppUpdatesCheckNow, (void)0);
            break;
        case RowShareReport: LAUNCHER(PocketShareReport, (void)0, self, [table cellForRowAtIndexPath:path]); break;
        case RowDiscord: link = DiscordURL; break;
        case RowAboutSource: link = SourceURL; break;
        case RowAboutAtlas: link = AtlasURL; break;
        case RowAboutTolkara: link = TolkaraURL; break;
        default: break;
    }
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
        LAUNCHER(PocketSteamEndSession, (void)0);
        [weakSelf.tableView reloadData];
    }]];
    PocketStyleAlert(ask);
    [self presentViewController:ask animated:YES completion:nil];
}
- (void)showAbout {
    [self.tableView scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:PanelAbout] atScrollPosition:UITableViewScrollPositionTop animated:NO];
}
@end
