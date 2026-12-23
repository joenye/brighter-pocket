// What a report says (PocketReports.h), without UIKit: tests/reports_test.m runs it on the Mac.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// The text without what is private: the names given (the Steam account's and the player's), Steam IDs, email
// addresses, sign-in tokens, long runs of data, and the app's folder on this device.
FOUNDATION_EXPORT NSString *PocketReportClean(NSString *text, NSArray<NSString *> *names);

// Whether the session before ended in a way the player did not ask for. state: what was noted last ("active": in
// front of the player; "away"; "exited"; "closed": by the app itself). same: nothing else explains an end in front of
// the player (the device restarted, or Pocket was installed again). log: the end of the game's log, or nil.
FOUNDATION_EXPORT BOOL PocketReportEndedBadly(NSString *_Nullable state, BOOL same, NSString *_Nullable log);

// A log for the report: whole, or its start and its end when it is long. nil for none.
FOUNDATION_EXPORT NSString *_Nullable PocketReportLog(NSString *path, NSUInteger start, NSUInteger end);

// A start that ended, for the player: a title and what to do. status: the launcher's own words, which speak to a
// developer (they go to the report). computer, install: what set Pocket up, and the button there.
FOUNDATION_EXPORT NSString *PocketPlainFailure(NSString *status, NSString *computer, NSString *install, NSString *_Nonnull *_Nonnull title);

NS_ASSUME_NONNULL_END
