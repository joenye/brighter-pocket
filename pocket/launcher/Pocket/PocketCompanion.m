// Which companion set the app up (PocketCompanion.h).
#import "PocketCompanion.h"

NSString *PocketCompanionComputer(void) {
    id computer = [NSBundle.mainBundle objectForInfoDictionaryKey:@"PocketCompanionComputer"];
    return [computer isKindOfClass:NSString.class] && [computer length] ? computer : @"Mac";
}

// (the one for Windows calls it Renew once the app is on the device, as it is when this is read)
NSString *PocketCompanionInstallName(void) { return PocketGetsGameFromSteam() ? @"Renew Pocket" : @"Install Pocket"; }

BOOL PocketGetsGameFromSteam(void) {
    id value = [NSBundle.mainBundle objectForInfoDictionaryKey:@"PocketGameFromSteam"];
    return [value isKindOfClass:NSNumber.class] && [value boolValue];
}
