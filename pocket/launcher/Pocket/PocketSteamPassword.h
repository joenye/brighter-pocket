// The password as Steam's authentication service takes it: its first 64 characters, encrypted with the RSA key Steam gives
// out for the account (PKCS #1 v1.5), in base64, as the Steam client sends it. nil for a key that cannot be read.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *_Nullable PocketSteamEncryptedPassword(NSString *password, NSString *_Nullable modulusHex, NSString *_Nullable exponentHex);

NS_ASSUME_NONNULL_END
