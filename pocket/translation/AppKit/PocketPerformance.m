#import "PocketPerformance.h"
#import "AKSupport.h"
#import "PocketChoices.h"
#import "PocketScreenButtons.h"

// translation/Metal/Presentation.m (pocket/patches/0011), in the Metal adapter.
@protocol PocketPresentationPacing <NSObject>
+ (void)setMinimumInterval:(double)seconds;
+ (NSDictionary<NSString *, NSNumber *> *)sample;
@end
static Class<PocketPresentationPacing> pacing(void) {
    return (Class<PocketPresentationPacing>)NSClassFromString(@"AKPresentationPacing");
}

// The display link's target: it only asks Core Animation for the rate (a link retains its target).
@interface PocketDisplayRate : NSObject
@end
@implementation PocketDisplayRate
- (void)tick:(CADisplayLink *)link { (void)link; }
@end

@implementation PocketPerformance {
    __weak UIView *_root;
    CADisplayLink *_displayLink;
    UILabel *_overlayText;
    NSTimer *_overlayTimer;
    uint64_t _sampledFrames;
    double _sampledTime;
}

- (instancetype)initWithRoot:(UIView *)root {
    if (!(self = [super init])) return nil;
    _root = root;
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
    return self;
}

- (void)applyOverlay {
    BOOL shown = PocketChoice(PocketOverlayKey, NO);
    _overlay.hidden = !shown;
    [_overlayTimer invalidate];
    _overlayTimer = nil;
    if (!shown) return;
    _sampledFrames = 0; _sampledTime = 0;
    [self updateOverlay];
    __weak PocketPerformance *weakSelf = self;
    _overlayTimer = [NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        (void)timer;
        [weakSelf updateOverlay];
    }];
    [NSRunLoop.mainRunLoop addTimer:_overlayTimer forMode:NSRunLoopCommonModes];
}

- (NSInteger)screenMaximum {
    return MAX(1, PocketScreenOf(_root).maximumFramesPerSecond);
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
    NSInteger cap = PocketChosenFrameRate(), maximum = [self screenMaximum], target = cap && cap < maximum ? cap : maximum;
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
    NSInteger rate = PocketChosenFrameRate();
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

- (void)dealloc {
    [_overlayTimer invalidate];
    [_displayLink invalidate];
}
@end
