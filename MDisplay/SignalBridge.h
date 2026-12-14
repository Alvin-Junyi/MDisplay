#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN
/// One optional SkyLight link description. Pass a fresh enumerated record
/// by value. These fields are unrelated to IORegistry color element IDs.
typedef struct {
    uint32_t bitDepth;
    uint32_t range;
    uint32_t eotf;
    uint32_t pixelEncoding;
} MDLinkDescription;

/// nil means CoreBrightness did not expose both the state and the control.
FOUNDATION_EXPORT NSNumber * _Nullable MDReadTrueTone(void);
FOUNDATION_EXPORT BOOL MDRequestTrueTone(BOOL previous, BOOL desired);
/// Optional CoreBrightness access. All setters require a fresh matching snapshot.
FOUNDATION_EXPORT NSDictionary<NSString *, NSNumber *> * _Nullable MDReadNightShift(void);
FOUNDATION_EXPORT BOOL MDWriteNightShift(NSDictionary<NSString *, NSNumber *> *expected,
                                         NSString *field, NSInteger value, NSInteger second);

/// Isolates optional QuartzCore display objects and Objective-C exceptions from Swift.
/// Each instance lives for one read or one synchronous, revalidated request.
@interface MDLinkSnapshot : NSObject
@property (nonatomic, readonly, copy) NSDictionary<NSString *, id> *current;
@property (nonatomic, readonly, copy) NSArray<NSDictionary<NSString *, id> *> *modes;
@property (nonatomic, readonly) BOOL writable;
+ (nullable instancetype)readDisplay:(CGDirectDisplayID)number NS_SWIFT_NAME(read(_:));
/// The source is read-only. Only a distinct software mirror receiver may
/// request an already-enumerated physical mode.
+ (nullable instancetype)readMirroredDisplay:(CGDirectDisplayID)number
                                     source:(CGDirectDisplayID)source NS_SWIFT_NAME(readMirror(_:source:));
- (BOOL)requestIndex:(NSUInteger)index NS_SWIFT_NAME(request(_:));
/// Requires an exact and reversible physical mode, including timing and dynamic range.
- (BOOL)requestPhysicalIndex:(NSUInteger)index NS_SWIFT_NAME(requestPhysical(_:));
@end
NS_ASSUME_NONNULL_END
