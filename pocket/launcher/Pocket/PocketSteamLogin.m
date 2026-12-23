// The Steam login kept in this device's keychain (PocketSteamLogin.h).
#import "PocketSteamLogin.h"
#import <Security/Security.h>
#include <stdatomic.h>

static NSDictionary *LoginQuery(void) {
    return @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
             (__bridge id)kSecAttrService: @"brighter-pocket.steam", (__bridge id)kSecAttrAccount: @"login"};
}
NSDictionary *PocketLoginKept(void) {
    NSMutableDictionary *query = [LoginQuery() mutableCopy];
    query[(__bridge id)kSecReturnData] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus status = errSecSuccess;
    // (the keychain not answering for a moment is not "no login kept")
    for (int attempt = 0; attempt < 5; attempt++) {
        if (attempt) [NSThread sleepForTimeInterval:0.1];
        status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
        if (status == errSecSuccess || status == errSecItemNotFound) break;
        NSLog(@"[steam] the keychain could not be read (%d)", (int)status);
    }
    if (status != errSecSuccess) return nil;
    NSData *data = CFBridgingRelease(result);
    NSDictionary *login = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![login isKindOfClass:NSDictionary.class] || ![login[@"account"] isKindOfClass:NSString.class] ||
        ![login[@"refreshToken"] isKindOfClass:NSString.class]) return nil;
    PocketSteamNoteName(login[@"account"]);
    PocketSteamNoteName(login[@"persona"]);
    return login;
}
// In the iOS Simulator, tools/run_simulator.py may name the login in the app's environment
// (POCKET_STEAM_ACCOUNT and POCKET_STEAM_REFRESH_TOKEN, a token Steam issued for the account),
// so a run on the Mac signs in without the sign-in screens. It is used for this run only, never
// kept, and dropped with the kept login (PocketLoginForget) when Steam rejects it or the player signs
// out; a device build has no such route.
static _Atomic bool simulatorLoginForgotten;
NSDictionary *PocketLoginOfSimulator(void) {
#if TARGET_OS_SIMULATOR
    static dispatch_once_t once;
    static NSDictionary *login;
    dispatch_once(&once, ^{
        NSDictionary *environment = NSProcessInfo.processInfo.environment;
        NSString *account = environment[@"POCKET_STEAM_ACCOUNT"], *token = environment[@"POCKET_STEAM_REFRESH_TOKEN"];
        if (account.length && token.length) {
            login = @{@"account": account, @"refreshToken": token};
            NSLog(@"[steam] simulator: signing in with the login named in the environment");
        }
    });
    return simulatorLoginForgotten ? nil : login;
#else
    return nil;
#endif
}
static void SaveLogin(NSDictionary *login) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:login options:0 error:nil];
    NSDictionary *attributes = @{(__bridge id)kSecValueData: data,
                                 (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly};
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)LoginQuery(), (__bridge CFDictionaryRef)attributes);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *add = [LoginQuery() mutableCopy];
        [add addEntriesFromDictionary:attributes];
        status = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
    }
    if (status != errSecSuccess) NSLog(@"[steam] the login could not be kept in the keychain (%d)", (int)status);
}
// With the account in it, so that the game has it from its start while Steam is still out of reach.
NSDictionary *PocketLoginKeep(NSDictionary *login, PocketSteamClient *client) {
    if (login == PocketLoginOfSimulator()) return login;
    NSMutableDictionary *kept = [login mutableCopy];
    if (client.accountID) kept[@"steamID"] = [NSString stringWithFormat:@"%llu", client.accountID];
    if (client.accountID && client.personaName.length) kept[@"persona"] = client.personaName;
    SaveLogin(kept);
    return kept;
}
void PocketLoginForget(void) {
    SecItemDelete((__bridge CFDictionaryRef)LoginQuery());
    simulatorLoginForgotten = true;
}

NSArray<NSString *> *PocketSteamPrivateNames(void) {
    PocketLoginKept();   // (its names are noted as it is read)
    return PocketSteamNamesSeen();
}
