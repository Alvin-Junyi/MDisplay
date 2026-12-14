#import "SignalBridge.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <dlfcn.h>

// True Tone is a system-wide control on supporting Macs. Validate the
// Objective-C getter and setter signatures before sending any message.
static NSObject *ToneClient(void) {
    static NSObject *client;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness",
                   RTLD_LAZY | RTLD_LOCAL)) {
            client = [NSClassFromString(@"CBTrueToneClient") new];
        }
    });
    if (!client) return nil;
    for (NSString *key in @[@"available", @"enabled", @"setEnabled:"]) {
        BOOL setter = [key hasSuffix:@":"];
        NSMethodSignature *signature = [client methodSignatureForSelector:NSSelectorFromString(key)];
        if (!signature || signature.numberOfArguments != (setter ? 3 : 2)
            || signature.methodReturnType[0] != 'B' || (setter && [signature getArgumentTypeAtIndex:2][0] != 'B')) {
            return nil;
        }
    }
    return [[client valueForKey:@"available"] boolValue] ? client : nil;
}

NSNumber *MDReadTrueTone(void) {
    if (![NSThread isMainThread]) return nil;
    @try {
        NSNumber *value = [ToneClient() valueForKey:@"enabled"];
        return [value isKindOfClass:NSNumber.class] ? value : nil;
    } @catch (NSException *e) { return nil; }
}

BOOL MDRequestTrueTone(BOOL previous, BOOL desired) {
    if (![NSThread isMainThread] || previous == desired) return NO;
    @try {
        NSNumber *value = MDReadTrueTone();
        if (!value || value.boolValue != previous) return NO;
        NSObject *client = ToneClient();
        SEL selector = NSSelectorFromString(@"setEnabled:");
        if (![client respondsToSelector:selector]) return NO;
        bool (*set)(id, SEL, bool) = (bool (*)(id, SEL, bool))[client methodForSelector:selector];
        return set(client, selector, desired);
    } @catch (NSException *e) { return NO; }
}

// All selectors are optional. KVC is used only for known getters present at runtime.
// No EDID, preference file, display override or private mode dictionary is modified.
static id Getter(NSObject *object, NSString *key) {
    return [object respondsToSelector:NSSelectorFromString(key)] ? [object valueForKey:key] : nil;
}

static BOOL Eligible(CGDirectDisplayID number) {
    return number && [NSThread isMainThread] && CGDisplayIsOnline(number)
        && CGDisplayIsActive(number) && !CGDisplayIsBuiltin(number)
        && !CGDisplayIsAsleep(number) && !CGDisplayIsInMirrorSet(number);
}

static BOOL MirrorEligible(CGDirectDisplayID number, CGDirectDisplayID source, BOOL write) {
    if (!number || !source || ![NSThread isMainThread] || CGDisplayIsBuiltin(number) ||
        !CGDisplayIsOnline(number) || CGDisplayIsAsleep(number) || !CGDisplayIsInMirrorSet(number) ||
        !CGDisplayIsOnline(source) || !CGDisplayIsActive(source) || CGDisplayIsAsleep(source) ||
        !CGDisplayIsInMirrorSet(source) || CGDisplayMirrorsDisplay(source) != kCGNullDirectDisplay) return NO;
    if (number == source) return !write;
    if (CGDisplayMirrorsDisplay(number) != source) return NO;
    return !write || (!CGDisplayIsInHWMirrorSet(number) && !CGDisplayIsAlwaysInMirrorSet(number));
}

static NSObject *FindDisplay(CGDirectDisplayID number) {
    Class displayClass = NSClassFromString(@"CADisplay");
    SEL selector = NSSelectorFromString(@"displays");
    Method method = class_getClassMethod(displayClass, selector);
    if (!method || method_getNumberOfArguments(method) != 2) return nil;
    char type[16] = {};
    method_getReturnType(method, type, sizeof(type));
    if (type[0] != '@') return nil;
    id (*getDisplays)(Class, SEL) = (id (*)(Class, SEL))method_getImplementation(method);
    NSArray *list = getDisplays(displayClass, selector);
    if (![list isKindOfClass:[NSArray class]]) return nil;
    NSObject *match = nil;
    for (NSObject *entry in list) {
        NSNumber *displayID = Getter(entry, @"displayId");
        NSNumber *external = Getter(entry, @"isExternal");
        if (![displayID isKindOfClass:NSNumber.class] || displayID.unsignedIntValue != number
            || ![external isKindOfClass:NSNumber.class] || !external.boolValue) continue;
        if (match) return nil;
        match = entry;
    }
    if (!match) return nil;

    // CADisplay objects survive across calls to +displays. A change made by
    // Core Graphics or the system HDR switch can leave -currentMode pointing
    // at the previous signal for the lifetime of that object. Ask this one
    // object for fresh WindowServer data before reading or validating a write.
    SEL refresh = NSSelectorFromString(@"update");
    Method update = class_getInstanceMethod(object_getClass(match), refresh);
    if (update && method_getNumberOfArguments(update) == 2) {
        char result[16] = {};
        method_getReturnType(update, result, sizeof(result));
        if (result[0] == 'v') {
            void (*reload)(id, SEL) = (void (*)(id, SEL))method_getImplementation(update);
            reload(match, refresh);
            if ([Getter(match, @"displayId") unsignedIntValue] != number ||
                ![Getter(match, @"isExternal") boolValue]) return nil;
        }
    }
    return match;
}

static NSDictionary *Describe(NSObject *mode) {
    if (!mode) return nil;
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"width", @"height", @"refreshRate", @"bitDepth", @"colorModeIsYCbCr",
                            @"isVirtual", @"isVRR"]) {
        id value = Getter(mode, key);
        if (![value isKindOfClass:NSNumber.class]) return nil;
        result[key] = value;
    }
    for (NSString *key in @[@"hdrMode", @"colorMode", @"colorGamut"]) {
        NSString *value = Getter(mode, key);
        if (![value isKindOfClass:NSString.class] || !value.length || value.length > 100) return nil;
        result[key] = value;
    }
    NSNumber *interlaced = Getter(mode, @"isInterlaced");
    if (interlaced && ![interlaced isKindOfClass:NSNumber.class]) return nil;
    if (interlaced) result[@"isInterlaced"] = interlaced;
    return [result copy];
}

static BOOL SupportsWrite(NSObject *display) {
    SEL setter = NSSelectorFromString(@"setCurrentMode:");
    NSMethodSignature *signature = [display methodSignatureForSelector:setter];
    return [display respondsToSelector:setter] && signature.numberOfArguments == 3 &&
           signature.methodReturnType[0] == 'v' && [signature getArgumentTypeAtIndex:2][0] == '@';
}

@implementation MDLinkSnapshot {
    CGDirectDisplayID _number;
    CGDirectDisplayID _mirrorSource;
}

+ (instancetype)readDisplay:(CGDirectDisplayID)number {
    return [self readNumber:number mirror:0];
}

+ (instancetype)readMirroredDisplay:(CGDirectDisplayID)number source:(CGDirectDisplayID)source {
    if (source == 0) return nil;
    return [self readNumber:number mirror:source];
}

+ (instancetype)readNumber:(CGDirectDisplayID)number mirror:(CGDirectDisplayID)source {
    if (source ? !MirrorEligible(number, source, NO) : !Eligible(number)) return nil;
    @try {
        NSObject *display = FindDisplay(number);
        NSDictionary *current = Describe(Getter(display, @"currentMode"));
        if (!current) return nil;
        MDLinkSnapshot *snapshot = [self new];
        snapshot->_number = number;
        snapshot->_mirrorSource = source;
        snapshot->_current = current;
        NSMutableArray *modes = [NSMutableArray array];
        NSArray *available = Getter(display, @"availableModes");
        if ([available isKindOfClass:NSArray.class] && available.count <= 10000) {
            for (NSObject *mode in available) {
                // Preserve indices even when macOS introduces a new, unreadable mode.
                [modes addObject:Describe(mode) ?: @{}];
            }
        }
        // Do not join the old selection to a list obtained mid-transition.
        if (![current isEqualToDictionary:Describe(Getter(display, @"currentMode"))]) return nil;
        snapshot->_modes = [modes copy];
        snapshot->_writable = SupportsWrite(display) && (!source || MirrorEligible(number, source, YES));
        return snapshot;
    } @catch (NSException *exception) {
        return nil;
    }
}

- (BOOL)requestIndex:(NSUInteger)index {
    return [self requestIndex:index physical:NO];
}

- (BOOL)requestPhysicalIndex:(NSUInteger)index {
    return [self requestIndex:index physical:YES];
}

- (BOOL)requestIndex:(NSUInteger)index physical:(BOOL)physical {
    if (!_writable || index >= _modes.count) return NO;
    if (_mirrorSource ? (!physical || !MirrorEligible(_number, _mirrorSource, YES)) : !Eligible(_number)) return NO;
    @try {
        NSObject *display = FindDisplay(_number);
        if (!SupportsWrite(display)) return NO;
        NSDictionary *now = Describe(Getter(display, @"currentMode"));
        NSArray *available = Getter(display, @"availableModes");
        if (![now isEqualToDictionary:_current] || ![available isKindOfClass:NSArray.class]
            || index >= available.count) return NO;
        NSObject *target = available[index];
        NSDictionary *description = Describe(target);
        if (![description isEqualToDictionary:_modes[index]] || [now isEqualToDictionary:description]
            || [now[@"isVirtual"] boolValue] || [description[@"isVirtual"] boolValue]) return NO;
        if ([now[@"isInterlaced"] boolValue] || [description[@"isInterlaced"] boolValue]) return NO;
        if (physical) {
            if (available.count > 10000 || available.count != _modes.count) return NO;
            NSUInteger originals = 0, targets = 0;
            for (NSObject *item in available) {
                NSDictionary *candidate = Describe(item);
                if ([candidate isEqualToDictionary:now]) originals++;
                if ([candidate isEqualToDictionary:description]) targets++;
            }
            if (originals != 1 || targets != 1) return NO;
        } else {
            for (NSString *key in @[@"width", @"height", @"refreshRate", @"isVRR", @"hdrMode", @"colorGamut"]) {
                if (![now[key] isEqual:description[key]]) return NO;
            }
        }
        if (_mirrorSource) {
            if (!MirrorEligible(_number, _mirrorSource, YES)) return NO;
            for (NSString *key in @[@"colorMode", @"colorModeIsYCbCr", @"bitDepth", @"isVRR", @"hdrMode", @"colorGamut"]) {
                if (![now[key] isEqual:description[key]]) return NO;
            }
        } else if (!Eligible(_number)) return NO;
        // Request an existing physical connection mode. Swift must read it back before
        // starting a preview or declaring the previous signal restored.
        [display setValue:target forKey:@"currentMode"];
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}
@end
