#import "PocketReportText.h"

static NSString *Replace(NSString *text, NSString *pattern, NSString *with) {
    NSRegularExpression *expression = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:NULL];
    return [expression stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0, text.length) withTemplate:with];
}

NSString *PocketReportClean(NSString *text, NSArray<NSString *> *names) {
    // The line that says who is signed in, whoever it was then (a session before may have had another account).
    text = Replace(text, @"(Signed in to Steam as )[^\\n]*", @"$1[name].");
    for (NSString *name in names) {
        if (name.length < 3) continue;   // (it would take half the log with it)
        text = Replace(text, [NSString stringWithFormat:@"(?<![\\p{L}\\p{N}])%@(?![\\p{L}\\p{N}])", [NSRegularExpression escapedPatternForString:name]], @"[name]");
    }
    text = Replace(text, @"eyJ[A-Za-z0-9_-]+(\\.[A-Za-z0-9_-]+)+", @"[sign-in]");
    text = Replace(text, @"7656119[0-9]{10}", @"[Steam ID]");
    text = Replace(text, @"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)*\\.[A-Za-z]{2,}", @"[email]");
    text = Replace(text, @"[0-9A-Fa-f]{100,}", @"[data]");   // (a ticket; an executable's SHA-256 is 64)
    text = Replace(text, @"/[^\\s\"']*/Containers/Data/Application/[0-9A-F-]{36}", @"~");
    return text;
}

BOOL PocketReportEndedBadly(NSString *state, BOOL same, NSString *log) {
    if (!state || [state isEqualToString:@"closed"]) return NO;
    // What the runtime writes as the game ends (runtime/NativeGuest.m). The game quits with exit(0) after an error of its
    // own too, which it writes just before.
    NSArray<NSString *> *lines = [log componentsSeparatedByString:@"\n"] ?: @[];
    NSUInteger exit = NSNotFound;
    for (NSUInteger i = lines.count; i-- > 0;) {
        NSString *line = lines[i];
        if ([line hasPrefix:@"[native] abort() called"] || [line containsString:@"signal=0x"]) return YES;
        if (exit != NSNotFound) {
            if (exit - i > 30) break;
            if ([line hasPrefix:@"exception:"] || [line hasPrefix:@"Unhandled exception"]) return YES;
            continue;
        }
        if (![line hasPrefix:@"[native] exit("] && ![line hasPrefix:@"[native] _exit("]) continue;
        if (![line containsString:@"exit(0)"]) return YES;
        exit = i;
    }
    if (exit != NSNotFound) return NO;
    return same && [state isEqualToString:@"active"];
}

NSString *PocketReportLog(NSString *path, NSUInteger start, NSUInteger end) {
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:NULL];
    if (!data.length) return nil;
    // (Latin-1 reads any bytes: a cut can fall inside a character, and a crash inside a line)
    NSString *(^text)(NSData *) = ^NSString *(NSData *part) {
        return [[NSString alloc] initWithData:part encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:part encoding:NSISOLatin1StringEncoding];
    };
    if (data.length <= start + end) return text(data);
    return [NSString stringWithFormat:@"%@\n\n[... %llu KB left out ...]\n\n%@", text([data subdataWithRange:NSMakeRange(0, start)]),
            (unsigned long long)(data.length - start - end) / 1000, text([data subdataWithRange:NSMakeRange(data.length - end, end)])];
}

NSString *PocketPlainFailure(NSString *status, NSString *computer, NSString *install, NSString **title) {
    NSString *again = @"Close Pocket and open it again. If it keeps happening, share a bug report with us.";
    *title = @"Brighter Shores couldn't start";
    // The app's own words to the player: the first sentence is the title.
    NSRange stop = [status rangeOfString:@". "];
    if ([status hasPrefix:@"Pocket "] && stop.location != NSNotFound) {
        *title = [status substringToIndex:stop.location];
        return [status substringFromIndex:NSMaxRange(stop)];
    }
    if ([status containsString:@"install Pocket again"]) {   // (PocketLocalSigning.m: no identity to sign with, or an expired one)
        *title = @"Pocket needs setting up again";
        return [NSString stringWithFormat:@"Connect to your %@, open Brighter Pocket Companion and choose %@.", computer, install];
    }
    if ([status hasPrefix:@"Steam Cloud sync failed"])
        return [@"Your saves couldn't be synced with Steam Cloud. They're kept on this device. Check that it's online. " stringByAppendingString:again];
    if ([status hasPrefix:@"Cannot open native runtime log"]) return @"This device is out of space. Free some storage, then open Pocket again.";
    if ([status hasPrefix:@"JIT Not Enabled"]) {
        *title = @"JIT isn't on";
        return @"Turn on JIT for Pocket with the tool you installed it with, then open it again.";
    }
    return again;
}
