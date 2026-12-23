// Reports: how a player shows us what went wrong. A report is one text file, the device and the versions first, then the
// app's and the game's logs of this session and of the one before, without what is private (PocketReportText.h). It is
// made when the player asks and goes only where they send it, from the system's share sheet: nothing is sent by itself.
//
// - Settings, Help: Share Bug Report.
// - The loading screen, when the game could not start, and the Steam sign-in's and the updates' problems.
// - After Pocket closed unexpectedly (a crash, or iOS ending it in front of the player): asked at the next opening.
#import <UIKit/UIKit.h>
#import "PocketByName.h"

NS_ASSUME_NONNULL_BEGIN

@class PocketLoadingView;

// As a player opens the app, before anything else is logged: keeps the last session's logs, notes how it ended and keeps
// this one's. Not in development runs, whose output goes to their console.
FOUNDATION_EXPORT void PocketReportsStart(void);
// The app is about to close itself, as the player asked.
FOUNDATION_EXPORT void PocketReportsClosing(void);
// What a screen told the player, for the report.
FOUNDATION_EXPORT void PocketReportsNote(NSString *text);
// Main thread, before the game starts: if the last session ended badly, the loading screen says so and offers a bug report,
// and then runs as the player chooses Play. At once when there is nothing to say.
FOUNDATION_EXPORT void PocketReportsAskAboutLastTime(PocketLoadingView *screen, dispatch_block_t then);
// Main thread: the share sheet with a new report. source: what was tapped (an iPad points at it).
POCKET_BY_NAME void PocketShareReport(UIViewController *presenter, UIView *_Nullable source);
// The same as a button on a page.
FOUNDATION_EXPORT UIButton *PocketShareReportButton(void);

NS_ASSUME_NONNULL_END
