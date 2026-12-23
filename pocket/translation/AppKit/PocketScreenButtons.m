#import "PocketScreenButtons.h"
#import "AKSupport.h"
#import "PocketChoices.h"
#import <objc/message.h>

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

// The screen's corner radius (UIKit's own, read defensively: 0 if it has none). Inset by
// r(1 - 1/√2) on each side, the game's view keeps its corners inside the rounded screen, which
// the safe area alone does not do on a screen without a notch.
CGFloat PocketCornerInset(UIView *view) {
    CGFloat radius = 0;
    @try { radius = [[PocketScreenOf(view) valueForKey:@"_displayCornerRadius"] doubleValue]; } @catch (NSException *missing) { (void)missing; }
    return isfinite(radius) && radius > 0 ? ceil(radius * (1 - M_SQRT1_2)) : 0;
}
AKTouchControls *PocketTouchControlsOf(UIView<PocketGameHost> *host) {
    UIView *controls = host.pocketTouchControls;
    return [controls isKindOfClass:AKTouchControls.class] ? (AKTouchControls *)controls : nil;
}

@implementation PocketScreenButtons {
    __weak UIView *_root;
    __weak UIView<PocketGameHost> *_host;
    UIButton *_handle;
    PocketReach *_reach;
    ButtonStrip _strip;   // where they were placed
    NSArray<NSLayoutConstraint *> *_places;
}

- (instancetype)initWithRoot:(UIView *)root host:(UIView<PocketGameHost> *)host open:(dispatch_block_t)open {
    if (!(self = [super init])) return nil;
    _root = root; _host = host;
    // As Tolkara's on-screen buttons look (translation/AppKit/TouchControls.m).
    _gear = [UIButton buttonWithType:UIButtonTypeSystem];
    [_gear setImage:[UIImage systemImageNamed:@"gearshape"] forState:UIControlStateNormal];
    _gear.tintColor = UIColor.whiteColor;
    _gear.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.45];
    _gear.layer.cornerRadius = 22;
    _gear.layer.borderWidth = 0.5;
    _gear.layer.borderColor = [UIColor.whiteColor colorWithAlphaComponent:0.4].CGColor;
    _gear.accessibilityLabel = @"Settings";
    _gear.accessibilityIdentifier = @"pocket.settings";
    _gear.translatesAutoresizingMaskIntoConstraints = NO;
    [_gear addAction:[UIAction actionWithHandler:^(__unused UIAction *action) { open(); }] forControlEvents:UIControlEventTouchUpInside];
    [root addSubview:_gear];
    _handle = [UIButton buttonWithType:UIButtonTypeSystem];
    _handle.tintColor = UIColor.whiteColor;
    _handle.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.35];
    _handle.layer.cornerRadius = 10;
    _handle.accessibilityIdentifier = @"pocket.buttons";
    _handle.translatesAutoresizingMaskIntoConstraints = NO;
    [_handle addTarget:self action:@selector(toggle) forControlEvents:UIControlEventTouchUpInside];
    [root addSubview:_handle];
    _reach = [PocketReach new];
    _reach.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:_reach];
    [self place];
    return self;
}
- (BOOL)hidden { return PocketChoice(PocketButtonsHiddenKey, !PocketIsPhone()); }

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
        camera = PocketIsPhone() && (left ? orientation == UIInterfaceOrientationLandscapeRight : orientation == UIInterfaceOrientationLandscapeLeft);
    }
    if (!camera) return covered;
    CGFloat half = strip.size.width >= 55 ? 70 : 112;
    return CGRectUnion(covered, CGRectMake(strip.origin.x, CGRectGetMidY(strip) - half, strip.size.width, 2 * half));
}

// The strip a column of length fits in, from the chosen corner's end; found NO when none does.
- (ButtonStrip)stripFor:(CGFloat)length corner:(PocketCorner)corner {
    ButtonStrip strip = {0};
    UIView *root = _root, *host = _host;
    if (!PocketChoice(PocketSafeAreaKey, NO) || CGRectIsEmpty(root.bounds)) return strip;
    CGRect whole = root.bounds, game = host.frame;
    UIEdgeInsets safe = root.safeAreaInsets;
    // The column's ends: clear of the rounded corners, and at the bottom of the home indicator, as place has them.
    CGFloat first = MAX(PocketCornerInset(root), safe.top + 8);
    CGFloat last = whole.size.height - safe.bottom - 8;
    for (int side = 0; side < 2; side++) {
        BOOL left = PocketCornerIsLeft(corner) != (side == 1);
        CGFloat width = left ? CGRectGetMinX(game) : CGRectGetMaxX(whole) - CGRectGetMaxX(game);
        if (width < StripWidth) continue;
        CGRect camera = [self cameraIn:CGRectMake(left ? 0 : CGRectGetMaxX(game), 0, width, whole.size.height) left:left];
        CGFloat above = CGRectIsNull(camera) ? last : MIN(last, CGRectGetMinY(camera) - 8);   // the free part above the camera ends here
        CGFloat below = CGRectIsNull(camera) ? first : MAX(first, CGRectGetMaxY(camera) + 8);   // and the one below it starts here
        BOOL top = PocketCornerIsTop(corner);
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
    return [self stripFor:(_host.pocketTouchControls ? 96 + 8 : 0) + 44 + 8 + 24 corner:PocketChosenCorner()];
}
- (CGFloat)edgeInset {
    if (PocketChoice(PocketSafeAreaKey, NO)) return 12;
    return MAX(8, PocketCornerInset(_root));
}
- (void)place {
    UIView<PocketGameHost> *host = _host;
    if (_places) [NSLayoutConstraint deactivateConstraints:_places];
    UIView *controls = host.pocketTouchControls;
    // Tolkara places its controls itself (translation/AppKit/AppKit.m: 96 x 44 at the safe area's
    // bottom right); they go with the rest here instead.
    for (NSLayoutConstraint *constraint in host.constraints)
        if (controls && (constraint.firstItem == controls || constraint.secondItem == controls)) constraint.active = NO;
    for (NSLayoutConstraint *constraint in controls.constraints)
        if (constraint.firstItem == controls && !constraint.secondItem) constraint.active = NO;
    BOOL hidden = self.hidden;
    controls.hidden = hidden;
    _gear.hidden = hidden;
    if (hidden) [PocketTouchControlsOf(host) dismissKeyboard];

    PocketCorner corner = PocketChosenCorner();
    ButtonStrip strip = _strip = [self strip];
    BOOL left = strip.found ? strip.left : PocketCornerIsLeft(corner), top = PocketCornerIsTop(corner);
    BOOL vertical = strip.found || PocketChoice(PocketButtonsVerticalKey, NO);
    AKTouchControls *touch = PocketTouchControlsOf(host);
    touch.vertical = vertical;
    touch.keyboardFirst = vertical ? top : left;   // the keyboard's button at the corner
    // The handle's chevron points the way the buttons go: into the corner to fold them away,
    // out of it to bring them back.
    NSString *into = vertical ? (top ? @"up" : @"down") : (left ? @"left" : @"right");
    NSString *outOf = vertical ? (top ? @"down" : @"up") : (left ? @"right" : @"left");
    [_handle setImage:[UIImage systemImageNamed:[@"chevron." stringByAppendingString:hidden ? outOf : into]] forState:UIControlStateNormal];
    _handle.alpha = hidden ? 0.6 : 1;
    _handle.accessibilityLabel = hidden ? @"Show the on-screen buttons" : @"Hide the on-screen buttons";

    CGFloat edge = [self edgeInset];
    NSMutableArray<NSLayoutConstraint *> *place = [NSMutableArray arrayWithArray:@[
        [_gear.widthAnchor constraintEqualToConstant:44],
        [_gear.heightAnchor constraintEqualToConstant:44],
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
            CGFloat inset = PocketCornerInset(root);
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
    next(_gear, controls);
    next(_handle, hidden ? nil : _gear);
    _places = place;
    [NSLayoutConstraint activateConstraints:_places];
    if (self.placed) self.placed();
}

- (void)placeAnimated {
    [UIView animateWithDuration:0.2 animations:^{
        [self place];
        [self->_root layoutIfNeeded];
    }];
}
- (void)toggle {
    [NSUserDefaults.standardUserDefaults setBool:!self.hidden forKey:PocketButtonsHiddenKey];
    [self placeAnimated];
    AKLog(@"settings: on-screen buttons %@", self.hidden ? @"hidden" : @"shown");
}

- (void)settle {
    if (!PocketChoice(PocketSafeAreaKey, NO)) return;
    __weak PocketScreenButtons *weakSelf = self;
    for (NSNumber *after in @[@0.4, @1.2]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(after.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            PocketScreenButtons *buttons = weakSelf;
            if (!buttons) return;
            ButtonStrip now = [buttons strip], placed = buttons->_strip;
            if (now.found == placed.found && now.left == placed.left && fabs(now.center - placed.center) < 0.5 && fabs(now.skip - placed.skip) < 0.5) return;
            [buttons place];
            [buttons->_root layoutIfNeeded];
        });
    }
}
@end
