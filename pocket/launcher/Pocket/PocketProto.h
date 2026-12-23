// Protobuf messages as NSData: PocketSteam.h's writer and reader for the app's Objective-C.
#import <Foundation/Foundation.h>
#include "PocketSteam.h"

NS_ASSUME_NONNULL_BEGIN

// What was written, and the writer freed; empty if memory ran out.
static inline NSData *PocketProtoData(PocketProto *proto) {
    NSData *data = proto->failed ? NSData.data : [NSData dataWithBytes:proto->data length:proto->size];
    pocket_proto_free(proto);
    return data;
}
static inline BOOL PocketProtoFind(NSData *_Nullable message, unsigned number, PocketField *field) {
    return message && pocket_proto_find(message.bytes, message.length, number, field);
}
// A number, 0 without it.
static inline uint64_t PocketProtoNumber(NSData *_Nullable message, unsigned number) {
    PocketField field;
    return PocketProtoFind(message, number, &field) && field.wire != 2 ? field.value : 0;
}
static inline NSData *_Nullable PocketProtoBytes(NSData *_Nullable message, unsigned number) {
    PocketField field;
    return PocketProtoFind(message, number, &field) && field.wire == 2 ? [NSData dataWithBytes:field.data length:field.size] : nil;
}
static inline NSString *_Nullable PocketProtoString(NSData *_Nullable message, unsigned number) {
    NSData *bytes = PocketProtoBytes(message, number);
    return bytes ? [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding] : nil;
}
// Every field with this number, as messages.
static inline NSArray<NSData *> *PocketProtoRepeated(NSData *message, unsigned number) {
    NSMutableArray *found = [NSMutableArray array];
    const uint8_t *position = message.bytes, *end = position + message.length;
    PocketField field;
    while (pocket_proto_next(&position, end, &field) == 1)
        if (field.field == number && field.wire == 2) [found addObject:[NSData dataWithBytes:field.data length:field.size]];
    return found;
}

NS_ASSUME_NONNULL_END
