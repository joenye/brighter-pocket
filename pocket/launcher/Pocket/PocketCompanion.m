#import "PocketCompanion.h"

NSString *PocketCompanionComputer(void) {
    id computer = [NSBundle.mainBundle objectForInfoDictionaryKey:@"PocketCompanionComputer"];
    return [computer isKindOfClass:NSString.class] && [computer length] ? computer : @"Mac";
}

// embedded.mobileprovision's ExpirationDate (the plist inside its signed envelope).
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
BOOL PocketSignatureEndsSoon(void) { return PocketSignatureExpiry() && PocketSignatureExpiry().timeIntervalSinceNow < 2 * 86400; }
