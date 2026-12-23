// Digests as the app compares and writes them.
#import <CommonCrypto/CommonDigest.h>
#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <unistd.h>

NS_ASSUME_NONNULL_BEGIN

static inline NSString *_Nullable PocketHex(NSData *_Nullable data) {
    if (!data) return nil;
    NSMutableString *hex = [NSMutableString stringWithCapacity:data.length * 2];
    const uint8_t *bytes = data.bytes;
    for (NSUInteger i = 0; i < data.length; i++) [hex appendFormat:@"%02x", bytes[i]];
    return hex;
}
static inline NSData *PocketSHA1(const void *bytes, size_t size) {
    uint8_t digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(bytes, (CC_LONG)size, digest);
    return [NSData dataWithBytes:digest length:sizeof digest];
}
// A file's SHA-1 or SHA-256, or nil if it cannot be read.
static inline NSData *_Nullable PocketFileDigest(NSString *path, BOOL sha256) {
    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return nil;
    CC_SHA1_CTX one;
    CC_SHA256_CTX two;
    sha256 ? CC_SHA256_Init(&two) : CC_SHA1_Init(&one);
    uint8_t buffer[1 << 16];
    ssize_t got;
    while ((got = read(fd, buffer, sizeof buffer)) > 0)
        sha256 ? CC_SHA256_Update(&two, buffer, (CC_LONG)got) : CC_SHA1_Update(&one, buffer, (CC_LONG)got);
    close(fd);
    if (got < 0) return nil;
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    sha256 ? CC_SHA256_Final(digest, &two) : CC_SHA1_Final(digest, &one);
    return [NSData dataWithBytes:digest length:sha256 ? CC_SHA256_DIGEST_LENGTH : CC_SHA1_DIGEST_LENGTH];
}

NS_ASSUME_NONNULL_END
