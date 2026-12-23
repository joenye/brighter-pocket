#import "PocketSteamPassword.h"
#import <Security/Security.h>
#include <stdio.h>

static NSData *HexData(NSString *hex) {
    if (hex.length % 2) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:hex.length / 2];
    uint8_t *bytes = data.mutableBytes;
    for (NSUInteger i = 0; i < data.length; i++) {
        unsigned value;
        if (sscanf([hex substringWithRange:NSMakeRange(i * 2, 2)].UTF8String, "%2x", &value) != 1) return nil;
        bytes[i] = (uint8_t)value;
    }
    return data;
}
static NSData *DER(uint8_t tag, NSData *content) {
    NSMutableData *der = [NSMutableData dataWithBytes:&tag length:1];
    NSUInteger length = content.length;
    if (length < 128) {
        uint8_t small = (uint8_t)length;
        [der appendBytes:&small length:1];
    } else {
        uint8_t bytes[sizeof(NSUInteger)], count = 0;
        for (NSUInteger rest = length; rest; rest >>= 8) bytes[count++] = (uint8_t)rest;
        uint8_t prefix = 0x80 | count;
        [der appendBytes:&prefix length:1];
        for (int i = count - 1; i >= 0; i--) [der appendBytes:&bytes[i] length:1];
    }
    [der appendData:content];
    return der;
}
static NSData *DERInteger(NSData *magnitude) {
    NSMutableData *value = [NSMutableData data];
    if (magnitude.length && ((const uint8_t *)magnitude.bytes)[0] & 0x80) [value appendBytes:"\0" length:1];
    [value appendData:magnitude];
    return DER(0x02, value);
}
// Steam's own sign-in fields take at most 64 characters, so a longer password (a password
// manager's) is set and checked as its first 64: Steam refuses the whole of it as a wrong
// password (EResult 5; Joe's 100-character password, 2026-11-13). Cut at a whole character.
static const NSUInteger SteamPasswordLength = 64;
static NSString *SteamPassword(NSString *password) {
    if (password.length <= SteamPasswordLength) return password;
    // (the last character that fits, whole: one that crosses the 64th place is left out)
    NSRange last = [password rangeOfComposedCharacterSequenceAtIndex:SteamPasswordLength - 1];
    return [password substringToIndex:NSMaxRange(last) > SteamPasswordLength ? last.location : SteamPasswordLength];
}
NSString *PocketSteamEncryptedPassword(NSString *password, NSString *modulusHex, NSString *exponentHex) {
    NSData *modulus = HexData(modulusHex), *exponent = HexData(exponentHex);
    if (!modulus.length || !exponent.length) return nil;
    NSMutableData *pair = [DERInteger(modulus) mutableCopy];
    [pair appendData:DERInteger(exponent)];
    NSDictionary *attributes = @{(__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeRSA,
                                 (__bridge id)kSecAttrKeyClass: (__bridge id)kSecAttrKeyClassPublic};
    SecKeyRef key = SecKeyCreateWithData((__bridge CFDataRef)DER(0x30, pair), (__bridge CFDictionaryRef)attributes, NULL);
    if (!key) return nil;
    NSData *encrypted = CFBridgingRelease(SecKeyCreateEncryptedData(key, kSecKeyAlgorithmRSAEncryptionPKCS1,
        (__bridge CFDataRef)[SteamPassword(password) dataUsingEncoding:NSUTF8StringEncoding], NULL));
    CFRelease(key);
    return [encrypted base64EncodedStringWithOptions:0];
}
