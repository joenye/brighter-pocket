// The loading screen (PocketLoadingView.h).
//
// Progress: the runtime log (Documents/native-guest.log) grows steadily while the game starts,
// about 1100 to 1200 lines from its opening to the line saying the game's window is on screen.
// The bar shows the lines so far over the count the last start reached there (kept in
// NSUserDefaults when the window appears; 1150 until then), held at 97% until it does. The game
// holds the main thread for long stretches meanwhile, so the bar, its percentage and the step
// are Core Animation layers changed from a background queue in explicit transactions, flushed
// there, as Tolkara's startup activity is (launcher/App/StartupActivity.m).
#import "PocketLoadingView.h"
#import "PocketCompanion.h"
#import "PocketAnalytics.h"
#import "PocketGameUpdates.h"
#import "PocketReports.h"
#import "PocketSteamLaunch.h"
#import "PocketReportText.h"
#import "PocketTheme.h"
#import <QuartzCore/QuartzCore.h>
#include <stdatomic.h>
#include <string.h>

static NSString *const LogLinesKey = @"PocketLoadingLogLines";   // lines up to the game's window, last start
static const NSInteger DefaultLogLines = 1150;
static const double ProgressCap = 0.97;
static const char WindowMarker[] = "window 'Brighter Shores' on screen";

// When Apple's signature for this build runs out: embedded.mobileprovision's ExpirationDate
// (the plist inside its signed envelope), or nil without one (the simulator, an unsigned build).
NSDate *PocketSignatureExpiry(void) {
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

// A view whose sublayers take its bounds (the step's and the percentage's text layers).
@interface PocketLayerHost : UIView
@property(nonatomic) CGFloat height;
@property(nonatomic, copy, nullable) void (^laidOut)(CGRect bounds);
@end
@implementation PocketLayerHost
- (CGSize)intrinsicContentSize { return CGSizeMake(UIViewNoIntrinsicMetric, self.height); }
- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer *layer in self.layer.sublayers) layer.frame = self.bounds;
    [CATransaction commit];
    if (self.laidOut) self.laidOut(self.bounds);
}
@end

// The launcher's status label: tells the screen what it now says.
@interface PocketStatusLabel : UILabel
@property(nonatomic, weak) PocketLoadingView *screen;
@end
@interface PocketLoadingView ()
- (void)statusChanged:(nullable NSString *)text;
@end
@implementation PocketStatusLabel
- (void)setText:(NSString *)text {
    [super setText:text];
    [self.screen statusChanged:text];
}
@end

// What a status line of the launcher (or of the Steam sign-in) means for the player; nil for
// one it does not know.
static NSString *PlainStep(NSString *status) {
    NSString *line = [status componentsSeparatedByString:@"\n"].firstObject ?: @"";
    for (NSString *plain in @[@"Signing in", @"Checking", @"Waiting for", @"Getting your", @"Reconnecting"])
        if ([line hasPrefix:plain]) return line;
    if ([status containsString:@"execution memory"]) return @"Getting the game's memory ready… This can take a few minutes.";
    if ([line hasPrefix:@"Synchronizing Steam Cloud"]) return @"Syncing your saves with Steam Cloud…";
    if ([line hasPrefix:@"Signing "] && [line containsString:@"for this device"]) return @"Signing the game for this device…";
    if ([line hasPrefix:@"Preparing"]) return @"Getting ready…";
    if ([line hasPrefix:@"Starting"]) return @"Starting Brighter Shores…";
    if ([line hasPrefix:@"Loading"]) return @"Loading the game…";
    return nil;
}
@implementation PocketLoadingView {
    PocketStatusLabel *_status;
    UIStackView *_stack;
    CATextLayer *_step, *_percent;
    UIView *_progress;
    CALayer *_fill;
    UILabel *_heading, *_message;
    NSLayoutConstraint *_toFoot, *_toActions;   // where the text's part of the screen ends
    UIStackView *_actions;   // a message's buttons (showTitle:)
    UIButton *_detailsButton;
    UIView *_details;
    PocketLayerHost *_stepHost;
    dispatch_queue_t _queue;
    dispatch_source_t _timer;
    _Atomic double _trackWidth, _fraction;
    BOOL _watching, _stopped;
    NSString *_shown;
}

static const CGFloat BarHeight = 4;

static CATextLayer *TextLayer(UIFont *font) {
    CATextLayer *text = [CATextLayer layer];
    text.font = (__bridge CFTypeRef)font;
    text.fontSize = font.pointSize;
    text.alignmentMode = kCAAlignmentCenter;
    text.wrapped = YES;
    text.truncationMode = kCATruncationEnd;
    text.contentsScale = UIScreen.mainScreen.scale;
    return text;
}

- (instancetype)initWithDetails:(NSArray<UIView *> *)details diagnostics:(UIButton *)diagnostics {
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    self.backgroundColor = PocketPage();
    self.tintColor = PocketGold();
    _queue = dispatch_queue_create("pocket.loading-progress", DISPATCH_QUEUE_SERIAL);
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(launchProgress:) name:PocketLaunchProgressNotification object:nil];
    __weak PocketLoadingView *weakSelf = self;

    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = NO;
    scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;   // the constraints below keep to the safe area
    [self addSubview:scroll];
    UIView *page = [UIView new];
    page.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:page];
    _stack = [UIStackView new];
    _stack.axis = UILayoutConstraintAxisVertical;
    _stack.alignment = UIStackViewAlignmentCenter;
    _stack.spacing = 12;
    _stack.translatesAutoresizingMaskIntoConstraints = NO;
    [page addSubview:_stack];

    // The app's lockup, as brighteratlas.com/pocket shows it (tools/make_icons.py draws it, light
    // and dark): at its own size, smaller only on a screen too narrow for it. The name in bold
    // in a build without it.
    UIImage *lockup = [UIImage imageNamed:@"PocketLockup"];
    UIView *title;
    if (lockup) {
        UIImageView *image = [[UIImageView alloc] initWithImage:lockup];
        image.contentMode = UIViewContentModeScaleAspectFit;
        [image setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [image.heightAnchor constraintEqualToAnchor:image.widthAnchor multiplier:lockup.size.height / lockup.size.width].active = YES;
        title = image;
    } else {
        UILabel *name = [UILabel new];
        name.text = @"Brighter Pocket";
        UIFontDescriptor *bold = [[UIFontDescriptor preferredFontDescriptorWithTextStyle:UIFontTextStyleLargeTitle]
                                  fontDescriptorWithSymbolicTraits:UIFontDescriptorTraitBold];
        name.font = [UIFont fontWithDescriptor:bold size:0];
        name.adjustsFontSizeToFitWidth = YES;
        name.minimumScaleFactor = 0.5;
        title = name;
    }
    title.isAccessibilityElement = YES;
    title.accessibilityLabel = @"Brighter Pocket";
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    [_stack addArrangedSubview:title];
    [_stack setCustomSpacing:24 afterView:title];

    // Two days or less before Apple's signature runs out: when, and what to do, before it stops opening.
    NSDate *expiry = PocketSignatureExpiry();
    if (expiry && expiry.timeIntervalSinceNow < 2 * 86400) {
        UILabel *renew = [UILabel new];
        renew.numberOfLines = 0;
        renew.textAlignment = NSTextAlignmentCenter;
        renew.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        renew.textColor = PocketWarn();
        NSString *date = [NSDateFormatter localizedStringFromDate:expiry dateStyle:NSDateFormatterFullStyle timeStyle:NSDateFormatterNoStyle];
        renew.text = [NSString stringWithFormat:@"Pocket stops opening on %@. Connect to your %@ and click Renew Pocket in Brighter Pocket Companion.",
                                                date, PocketCompanionComputer()];
        [_stack addArrangedSubview:renew];
        [_stack setCustomSpacing:20 afterView:renew];
        [renew.widthAnchor constraintEqualToAnchor:_stack.widthAnchor].active = YES;
        // Counted (PocketAnalytics.h): how close to the end players see it, in whole days left.
        PocketAnalyticsEvent(@"app-renew-warning", @{@"days": @(MAX(0, (NSInteger)floor(expiry.timeIntervalSinceNow / 86400)))});
    }

    // What is happening, then the bar and its percentage: layers, which the background queue
    // changes while the game holds the main thread.
    UIFont *stepFont = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    PocketLayerHost *step = _stepHost = [PocketLayerHost new];
    step.height = ceil(stepFont.lineHeight * 2) + 4;
    _step = TextLayer(stepFont);
    [step.layer addSublayer:_step];
    step.isAccessibilityElement = YES;
    [_stack addArrangedSubview:step];
    [_stack setCustomSpacing:4 afterView:step];

    _progress = [UIView new];
    _progress.hidden = YES;
    UIView *track = [UIView new];
    track.translatesAutoresizingMaskIntoConstraints = NO;
    track.backgroundColor = PocketRaised();
    track.layer.cornerRadius = BarHeight / 2;
    track.clipsToBounds = YES;
    [_progress addSubview:track];
    // The fill sits in a plain layer over the track (trackHost sizes it), never in a view's own
    // layer: its size changes from the background queue then dirty no view's layout, which a
    // commit there would otherwise run off the main thread.
    _fill = [CALayer layer];
    _fill.anchorPoint = CGPointZero;
    _fill.cornerRadius = BarHeight / 2;
    _fill.backgroundColor = PocketGold().CGColor;
    CALayer *fillHost = [CALayer layer];
    [fillHost addSublayer:_fill];
    PocketLayerHost *trackHost = [PocketLayerHost new];
    trackHost.translatesAutoresizingMaskIntoConstraints = NO;
    trackHost.userInteractionEnabled = NO;
    [trackHost.layer addSublayer:fillHost];
    trackHost.laidOut = ^(CGRect bounds) { [weakSelf trackWidthChanged:bounds.size.width]; };
    [_progress addSubview:trackHost];
    UIFont *percentFont = [UIFont monospacedDigitSystemFontOfSize:[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote].pointSize
                                                          weight:UIFontWeightRegular];
    PocketLayerHost *percent = [PocketLayerHost new];
    percent.translatesAutoresizingMaskIntoConstraints = NO;
    percent.height = ceil(percentFont.lineHeight) + 2;
    _percent = TextLayer(percentFont);
    _percent.foregroundColor = PocketDimText().CGColor;
    [percent.layer addSublayer:_percent];
    [_progress addSubview:percent];
    [NSLayoutConstraint activateConstraints:@[
        [track.heightAnchor constraintEqualToConstant:BarHeight],
        [track.topAnchor constraintEqualToAnchor:_progress.topAnchor],
        [track.leadingAnchor constraintEqualToAnchor:_progress.leadingAnchor],
        [track.trailingAnchor constraintEqualToAnchor:_progress.trailingAnchor],
        [trackHost.leadingAnchor constraintEqualToAnchor:track.leadingAnchor],
        [trackHost.trailingAnchor constraintEqualToAnchor:track.trailingAnchor],
        [trackHost.topAnchor constraintEqualToAnchor:track.topAnchor],
        [trackHost.bottomAnchor constraintEqualToAnchor:track.bottomAnchor],
        [percent.topAnchor constraintEqualToAnchor:track.bottomAnchor constant:8],
        [percent.leadingAnchor constraintEqualToAnchor:_progress.leadingAnchor],
        [percent.trailingAnchor constraintEqualToAnchor:_progress.trailingAnchor],
        [percent.bottomAnchor constraintEqualToAnchor:_progress.bottomAnchor],
    ]];
    [_stack addArrangedSubview:_progress];

    // A message: what to do about a failure (under its title), or what the launcher said that has no plain form.
    _heading = [UILabel new];
    _heading.numberOfLines = 0;
    _heading.textAlignment = NSTextAlignmentCenter;
    _heading.font = [UIFont systemFontOfSize:[UIFont preferredFontForTextStyle:UIFontTextStyleTitle2].pointSize weight:UIFontWeightSemibold];
    _heading.textColor = PocketText();
    _heading.accessibilityTraits = UIAccessibilityTraitHeader;
    _heading.hidden = YES;
    [_stack addArrangedSubview:_heading];
    _message = [UILabel new];
    _message.numberOfLines = 0;
    _message.textAlignment = NSTextAlignmentCenter;
    _message.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    _message.textColor = PocketDimText();
    _message.hidden = YES;
    [_stack addArrangedSubview:_message];

    // Its buttons, at the foot of the screen, under a thumb.
    _actions = [UIStackView new];
    _actions.distribution = UIStackViewDistributionFillEqually;
    _actions.spacing = 12;
    _actions.hidden = YES;
    _actions.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_actions];
    [self layActions];
    [self registerForTraitChanges:@[UITraitVerticalSizeClass.class] withAction:@selector(layActions)];

    // Development runs (offerDetails): the launcher's own status, its elapsed time and activity, Diagnostics.
    UIButtonConfiguration *plain = [UIButtonConfiguration plainButtonConfiguration];
    plain.imagePlacement = NSDirectionalRectEdgeTrailing;
    plain.imagePadding = 4;
    plain.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleFootnote];
    _detailsButton = [UIButton buttonWithConfiguration:plain primaryAction:nil];
    [_detailsButton addTarget:self action:@selector(toggleDetails) forControlEvents:UIControlEventTouchUpInside];
    _detailsButton.hidden = YES;
    [_stack addArrangedSubview:_detailsButton];
    [_stack setCustomSpacing:4 afterView:_detailsButton];

    _status = [PocketStatusLabel new];
    _status.screen = self;
    _status.numberOfLines = 0;
    _status.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    _status.textColor = PocketDimText();
    UIStackView *inner = [[UIStackView alloc] initWithArrangedSubviews:[[@[_status] arrayByAddingObjectsFromArray:details]
                                                                          arrayByAddingObject:diagnostics]];
    inner.axis = UILayoutConstraintAxisVertical;
    inner.spacing = 12;
    inner.translatesAutoresizingMaskIntoConstraints = NO;
    inner.layoutMargins = UIEdgeInsetsMake(14, 16, 14, 16);
    inner.layoutMarginsRelativeArrangement = YES;
    _details = [UIView new];
    _details.backgroundColor = PocketPanel();
    _details.layer.cornerRadius = 10;
    _details.layer.cornerCurve = kCACornerCurveContinuous;
    _details.hidden = YES;
    [_details addSubview:inner];
    [_stack addArrangedSubview:_details];
    [self setDetailsTitle];

    // Across the whole width and centred on the screen, not on the safe area: a screen whose
    // camera is at a side (an iPhone in landscape, the iPhone Duo's outer screen upright) has a
    // safe area to one side only, which pushed everything off centre. The content keeps clear
    // of that side all the same, narrowing rather than moving where it must.
    UILayoutGuide *safe = self.safeAreaLayoutGuide;
    NSLayoutConstraint *fitPage = [page.heightAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.heightAnchor];
    fitPage.priority = UILayoutPriorityDefaultLow;
    NSLayoutConstraint *wide = [_stack.widthAnchor constraintEqualToAnchor:page.widthAnchor constant:-48];
    wide.priority = UILayoutPriorityDefaultHigh;
    NSLayoutConstraint *centred = [_stack.centerXAnchor constraintEqualToAnchor:self.centerXAnchor];
    centred.priority = UILayoutPriorityDefaultHigh + 10;
    NSLayoutConstraint *inPage = [_stack.centerXAnchor constraintEqualToAnchor:page.centerXAnchor];
    inPage.priority = UILayoutPriorityDefaultLow;
    _toFoot = [scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor];
    _toActions = [scroll.bottomAnchor constraintEqualToAnchor:_actions.topAnchor];
    NSLayoutConstraint *actionsWide = [_actions.widthAnchor constraintEqualToAnchor:self.widthAnchor constant:-48];
    actionsWide.priority = UILayoutPriorityDefaultHigh;
    NSLayoutConstraint *actionsCentred = [_actions.centerXAnchor constraintEqualToAnchor:self.centerXAnchor];
    actionsCentred.priority = UILayoutPriorityDefaultHigh + 10;
    [NSLayoutConstraint activateConstraints:@[
        [_actions.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-16],
        [_actions.widthAnchor constraintLessThanOrEqualToConstant:440], actionsWide, actionsCentred,
        [_actions.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:16],
        [_actions.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-16],
        [scroll.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
        _toFoot,
        [page.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
        [page.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
        [page.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
        [page.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
        [page.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor],
        [page.heightAnchor constraintGreaterThanOrEqualToAnchor:scroll.frameLayoutGuide.heightAnchor], fitPage,
        centred, inPage,
        [_stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:16],
        [_stack.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-16],
        [_stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:page.leadingAnchor constant:24],
        [_stack.trailingAnchor constraintLessThanOrEqualToAnchor:page.trailingAnchor constant:-24],
        [_stack.centerYAnchor constraintEqualToAnchor:page.centerYAnchor],
        [_stack.topAnchor constraintGreaterThanOrEqualToAnchor:page.topAnchor constant:24],
        [_stack.bottomAnchor constraintLessThanOrEqualToAnchor:page.bottomAnchor constant:-24],
        [_stack.widthAnchor constraintLessThanOrEqualToConstant:560], wide,
        [title.widthAnchor constraintLessThanOrEqualToAnchor:_stack.widthAnchor],
        [step.widthAnchor constraintEqualToAnchor:_stack.widthAnchor],
        [_progress.widthAnchor constraintEqualToAnchor:_stack.widthAnchor],
        [_heading.widthAnchor constraintEqualToAnchor:_stack.widthAnchor],
        [_message.widthAnchor constraintEqualToAnchor:_stack.widthAnchor],
        [_details.widthAnchor constraintEqualToAnchor:_stack.widthAnchor],
        [inner.leadingAnchor constraintEqualToAnchor:_details.leadingAnchor],
        [inner.trailingAnchor constraintEqualToAnchor:_details.trailingAnchor],
        [inner.topAnchor constraintEqualToAnchor:_details.topAnchor],
        [inner.bottomAnchor constraintEqualToAnchor:_details.bottomAnchor],
    ]];
    [self setStep:@"Getting ready…"];
    return self;
}

// One above the other, or beside each other on a phone held sideways.
- (void)layActions {
    _actions.axis = self.traitCollection.verticalSizeClass == UIUserInterfaceSizeClassCompact ? UILayoutConstraintAxisHorizontal : UILayoutConstraintAxisVertical;
}

- (UILabel *)status { return _status; }

- (void)showTitle:(NSString *)title message:(NSString *)message buttons:(NSArray<UIButton *> *)buttons {
    _heading.text = title;
    _message.text = message;
    for (UIView *button in _actions.arrangedSubviews) [button removeFromSuperview];
    for (UIButton *button in buttons) [_actions addArrangedSubview:button];
    _heading.hidden = _message.hidden = _actions.hidden = NO;
    _stepHost.hidden = _progress.hidden = YES;
    _toFoot.active = NO;
    _toActions.active = YES;
    UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, _heading);
}
- (void)hideMessage {
    _heading.hidden = _message.hidden = _actions.hidden = YES;
    _stepHost.hidden = NO;
    _toActions.active = NO;
    _toFoot.active = YES;
}

// Any thread: the step's words, the bar and its percentage, committed and flushed at once.
- (void)setStep:(NSString *)text {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _step.string = text;
    _step.foregroundColor = PocketText().CGColor;
    [CATransaction commit];
    if (NSThread.isMainThread) _stepHost.accessibilityLabel = text;
    else [CATransaction flush];
}
- (void)showFraction:(double)fraction {
    atomic_store(&_fraction, fraction);
    // No animation: one added from here may not run while the main thread is held; four steps a
    // second move the bar smoothly enough.
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _fill.bounds = CGRectMake(0, 0, atomic_load(&_trackWidth) * MAX(0, MIN(1, fraction)), BarHeight);
    _percent.string = [NSString stringWithFormat:@"%d%%", (int)floor(fraction * 100)];
    [CATransaction commit];
    if (!NSThread.isMainThread) [CATransaction flush];
}
- (void)trackWidthChanged:(CGFloat)width {
    atomic_store(&_trackWidth, width);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _fill.bounds = CGRectMake(0, 0, width * MAX(0, MIN(1, atomic_load(&_fraction))), BarHeight);
    [CATransaction commit];
}

- (void)offerDetails { _detailsButton.hidden = NO; }
- (void)setDetailsTitle {
    UIButtonConfiguration *configuration = _detailsButton.configuration;
    configuration.title = _details.hidden ? (_stopped ? @"Details and Logs" : @"Details") : @"Hide Details";
    configuration.image = [UIImage systemImageNamed:_details.hidden ? @"chevron.down" : @"chevron.up"];
    _detailsButton.configuration = configuration;
}
- (void)toggleDetails {
    _details.hidden = !_details.hidden;
    [self setDetailsTitle];
}

- (void)statusChanged:(NSString *)text {
    if (_stopped) { [self showStopped]; return; }
    if (_watching || !text.length) return;
    NSString *plain = PlainStep(text);
    if (plain) [self setStep:plain];
    _message.text = plain ? nil : text;
    _message.hidden = plain != nil;
}

// A step before the game's own start (an update): its words, and its bar when it has one.
- (void)launchProgress:(NSNotification *)notification {
    if (_watching || _stopped) return;
    NSString *text = notification.userInfo[@"text"];
    NSNumber *fraction = notification.userInfo[@"fraction"];
    if (text) [self setStep:text];
    _message.hidden = YES;
    _progress.hidden = fraction == nil;
    if (fraction) [self showFraction:fraction.doubleValue];
}

- (void)watchLog:(NSString *)path {
    if (_watching || _stopped) return;
    _watching = YES;
    _message.hidden = YES;
    _progress.hidden = NO;
    [self setStep:@"Loading the game…"];
    [self showFraction:0];
    // The game holds the main thread from here: lay out and commit now.
    [self layoutIfNeeded];
    [CATransaction flush];
    NSInteger kept = [NSUserDefaults.standardUserDefaults integerForKey:LogLinesKey];
    double expected = kept >= 20 ? kept : DefaultLogLines;   // the iOS Simulator's start logs far fewer lines
    __weak PocketLoadingView *weakSelf = self;
    __block NSFileHandle *log = nil;
    __block NSMutableData *partial = [NSMutableData data];
    __block NSInteger lines = 0;
    size_t markerLength = strlen(WindowMarker);
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    // The first look a moment from now, once the launcher has gone on into the game.
    dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), NSEC_PER_SEC / 4, NSEC_PER_SEC / 20);
    dispatch_source_set_event_handler(_timer, ^{ @autoreleasepool {
        PocketLoadingView *view = weakSelf;
        if (!view) return;
        log = log ?: [NSFileHandle fileHandleForReadingAtPath:path];
        NSData *chunk = [log readDataToEndOfFileAndReturnError:NULL];
        if (!chunk.length) return;
        [partial appendData:chunk];
        const char *bytes = partial.bytes, *end = bytes + partial.length, *line = bytes;
        BOOL up = NO;
        for (const char *newline; !up && (newline = memchr(line, '\n', (size_t)(end - line))); line = newline + 1) {
            lines++;
            up = memmem(line, (size_t)(newline - line), WindowMarker, markerLength) != NULL;
        }
        [partial replaceBytesInRange:NSMakeRange(0, (NSUInteger)(line - bytes)) withBytes:NULL length:0];
        if (up) {
            [NSUserDefaults.standardUserDefaults setInteger:lines forKey:LogLinesKey];
            [view showFraction:1];
            [view setStep:@"Brighter Shores is ready."];
            [view stopWatching];
            return;
        }
        [view showFraction:MIN(ProgressCap, lines / expected)];
    }});
    dispatch_resume(_timer);
}
- (void)stopWatching {
    dispatch_source_t timer;
    @synchronized (self) {
        timer = _timer;
        _timer = nil;
    }
    if (timer) dispatch_source_cancel(timer);
}

- (void)showStopped {
    _stopped = YES;
    [self stopWatching];
    NSString *text = _status.text ?: @"";
    if ([_shown isEqualToString:text]) return;   // (said already)
    _shown = text;
    _progress.hidden = YES;
    if ([text hasSuffix:@" closed."]) {
        [self setStep:@"Brighter Shores closed."];
        _message.hidden = YES;
    } else {
        NSString *title = nil;
        NSString *plain = PocketPlainFailure(text, PocketCompanionComputer(), PocketCompanionInstallName(), &title);
        // (one guest start a process: another try is another opening)
        [self showTitle:title message:plain buttons:@[
            PocketButton(@"Close Pocket", YES, ^(__unused UIButton *button) { PocketReportsClosing(); exit(0); }),
            PocketButton(@"Share Bug Report", NO, ^(UIButton *button) {
                UIViewController *top = PocketTopController();
                if (top) PocketShareReport(top, button);
            })]];
        // The launcher's own words are for the report.
        NSLog(@"[app] the start stopped: %@", text);
        PocketReportsNote([NSString stringWithFormat:@"%@. %@", title, plain]);
    }
    [self setDetailsTitle];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    if (_timer) dispatch_source_cancel(_timer);
}
@end
