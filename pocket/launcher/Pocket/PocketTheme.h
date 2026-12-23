// How Brighter Pocket's own screens look, in one place: brighteratlas.com/pocket's colours (its css/app.css and
// css/pocket.css), always dark, as the game is (Info.plist's UIUserInterfaceStyle, pocket/patches/0005). Used by the
// launcher's screens and by the in-game settings (translation/AppKit), which are built apart: so inline.
//
// Lists: every row's text starts at the same place, whatever the row has. So no symbol before a row's text (a state's
// symbol goes at the row's end), and the same margins in rows and headings on every screen.
#pragma once
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

static inline UIColor *PocketColour(uint32_t rgb) {
    return [UIColor colorWithRed:((rgb >> 16) & 255) / 255.0 green:((rgb >> 8) & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:1];
}
static inline UIColor *PocketPage(void) { return PocketColour(0x0d0f13); }
static inline UIColor *PocketPanel(void) { return PocketColour(0x1a1e26); }
static inline UIColor *PocketRaised(void) { return PocketColour(0x2a303c); }   // a row held down, a bar's track, lines
static inline UIColor *PocketText(void) { return PocketColour(0xe8ecf2); }
static inline UIColor *PocketDimText(void) { return PocketColour(0xaeb6c4); }
static inline UIColor *PocketGold(void) { return PocketColour(0xf2c45e); }     // what can be tapped, and progress
static inline UIColor *PocketGood(void) { return PocketColour(0x6fd08c); }
static inline UIColor *PocketWarn(void) { return PocketColour(0xe8b45a); }
static inline UIColor *PocketBad(void) { return PocketColour(0xe87070); }

// A list (viewDidLoad).
static inline void PocketStyleList(UITableViewController *list) {
    list.tableView.backgroundColor = PocketPage();
    list.tableView.separatorColor = PocketRaised();
    list.view.tintColor = PocketGold();
    list.tableView.maximumContentSizeCategory = UIContentSizeCategoryAccessibilityMedium;   // (larger, a row's name breaks inside its words)
    // (without a header of its own, a grouped list may leave an empty band on top)
    list.tableView.tableHeaderView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 0, 8)];
}
// (viewSafeAreaInsetsDidChange) A screen with a camera at one side only (the iPhone Duo's outer screen, its camera at a
// corner) gives that side a safe-area inset all the way down, which left a band of the list empty: the list goes edge
// to edge then, with the same margin at both sides (the system gives that side none, counting on the inset), the
// navigation bar still clear of the camera. With insets on both sides (an iPhone's notch in landscape), the
// list keeps to the safe area.
static inline void PocketFitList(UITableViewController *list) {
    UIEdgeInsets safe = list.view.window.safeAreaInsets;
    BOOL inside = (safe.left > 0) == (safe.right > 0);
    if (list.tableView.insetsContentViewsToSafeArea == inside) return;
    list.tableView.insetsLayoutMarginsFromSafeArea = inside;
    list.tableView.insetsContentViewsToSafeArea = inside;
    list.viewRespectsSystemMinimumLayoutMargins = inside;
    if (!inside) {
        NSDirectionalEdgeInsets least = list.systemMinimumLayoutMargins;
        CGFloat side = MAX(16, MAX(least.leading, least.trailing));   // (they can still be none before the sheet is up)
        list.tableView.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, side, 0, side);
    }
    [list.tableView reloadData];
}
// A row, before its content: its colours, and its margins those of the list's headings.
static inline void PocketStyleRow(UITableViewCell *row, UITableView *list) {
    BOOL inside = list.insetsLayoutMarginsFromSafeArea;
    row.insetsLayoutMarginsFromSafeArea = inside;
    row.configurationUpdateHandler = ^(__kindof UITableViewCell *cell, UICellConfigurationState *state) {
        cell.contentView.insetsLayoutMarginsFromSafeArea = inside;   // (here: a row's content brings its own view)
        UIBackgroundConfiguration *background;
        if (@available(iOS 18.0, *)) background = [UIBackgroundConfiguration listCellConfiguration];
        else background = [UIBackgroundConfiguration listGroupedCellConfiguration];
        background.backgroundColor = state.isHighlighted || state.isSelected ? PocketRaised() : PocketPanel();
        cell.backgroundConfiguration = background;
    };
}
// A row's content, its text in the app's colours.
static inline UIListContentConfiguration *PocketRowContent(UIListContentConfiguration *content) {
    content.textProperties.color = PocketText();
    content.secondaryTextProperties.color = PocketDimText();
    return content;
}
// An alert, once it has its buttons. From iOS 26 on its main button is filled with the tint, always under white text,
// which gold is too light for: all its buttons are the system's grey there. Before, the tint colours their words.
static inline void PocketStyleAlert(UIAlertController *alert) {
    alert.view.tintColor = PocketGold();
    if (@available(iOS 26, *)) alert.preferredAction = nil;
}
// What to present over: the last thing presented over controller, or controller itself...
static inline UIViewController *_Nullable PocketTopOf(UIViewController *_Nullable controller) {
    while (controller.presentedViewController && !controller.presentedViewController.isBeingDismissed) controller = controller.presentedViewController;
    return controller;
}
// ...and in the key window, whichever screen that is (the game's, or the launcher's). Main thread.
static inline UIViewController *_Nullable PocketTopController(void) {
    UIWindow *key = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows)
            if (window.isKeyWindow || (!key && window.rootViewController)) key = window;
    }
    return PocketTopOf(key.rootViewController);
}
// A button on a page: the way on (gold, as a bar's), or another choice.
static inline UIButton *PocketButton(NSString *title, BOOL main, void (^tapped)(UIButton *button)) {
    UIButtonConfiguration *look = [UIButtonConfiguration filledButtonConfiguration];
    look.title = title;
    look.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    look.baseBackgroundColor = main ? PocketGold() : PocketRaised();
    look.baseForegroundColor = main ? PocketPage() : PocketText();
    look.contentInsets = NSDirectionalEdgeInsetsMake(12, 24, 12, 24);
    look.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attributes) {
        NSMutableDictionary *bold = [attributes mutableCopy];
        bold[NSFontAttributeName] = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
        return bold;
    };
    return [UIButton buttonWithConfiguration:look primaryAction:[UIAction actionWithHandler:^(UIAction *action) { tapped((UIButton *)action.sender); }]];
}

NS_ASSUME_NONNULL_END
