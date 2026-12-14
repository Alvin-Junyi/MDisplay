#import "SignalBridge.h"
#import <dlfcn.h>
#import <objc/runtime.h>
#import <math.h>

// CoreBrightness is private. Never call into a changed structure or an unknown
// setter signature. Only request the user's chosen field, never a preference file.
typedef struct { int hour, minute; } MDClock;
typedef struct { MDClock start, end; } MDInterval;
typedef struct {
    bool active, enabled, sunPermitted;
    int mode;
    MDInterval hours;
    unsigned long long disabled;
    bool available;
} MDStatus;
_Static_assert(sizeof(MDStatus) == 40 && offsetof(MDStatus, disabled) == 24, "Unexpected status layout");

static NSObject *NightClient(void) {
    static NSObject *client;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY | RTLD_LOCAL)) {
            client = [NSClassFromString(@"CBBlueLightClient") new];
        }
    });
    return client;
}

static IMP Checked(NSObject *client, SEL command, const char *first, const char *second) {
    if (!client || ![client respondsToSelector:command]) return NULL;
    NSMethodSignature *s = [client methodSignatureForSelector:command];
    if (!s || strcmp(s.methodReturnType, "B") != 0 ||
        s.numberOfArguments != (second ? 4 : (first ? 3 : 2))) return NULL;
    if (first && strcmp([s getArgumentTypeAtIndex:2], first) != 0) return NULL;
    if (second && strcmp([s getArgumentTypeAtIndex:3], second) != 0) return NULL;
    return [client methodForSelector:command];
}

NSDictionary<NSString *, NSNumber *> *MDReadNightShift(void) {
    if (![NSThread isMainThread]) return nil;
    @try {
        NSObject *client = NightClient();
        SEL status = NSSelectorFromString(@"getBlueLightStatus:");
        SEL strength = NSSelectorFromString(@"getStrength:");
        bool (*read)(id,SEL,MDStatus *) = (void *)Checked(client, status, "^{?=BBBi{?={?=ii}{?=ii}}QB}", NULL);
        bool (*get)(id,SEL,float *) = (void *)Checked(client, strength, "^f", NULL);
        MDStatus value = {};
        float amount = 0;
        if (!read || !get || !read(client, status, &value) || !get(client, strength, &amount) ||
            !isfinite(amount) || amount < 0 || amount > 1 || value.mode < 0 || value.mode > 2) return nil;
        MDClock start = value.hours.start, end = value.hours.end;
        BOOL valid = start.hour >= 0 && start.hour < 24 && start.minute >= 0 && start.minute < 60 &&
                     end.hour >= 0 && end.hour < 24 && end.minute >= 0 && end.minute < 60;
        if (!valid && value.mode == 2) return nil;
        BOOL setters = Checked(client,NSSelectorFromString(@"setEnabled:"),"B",NULL) &&
                       Checked(client,NSSelectorFromString(@"setStrength:commit:"),"f","B") &&
                       Checked(client,NSSelectorFromString(@"setMode:"),"i",NULL) &&
                       Checked(client,NSSelectorFromString(@"setSchedule:"),"r^{?={?=ii}{?=ii}}",NULL);
        return @{@"enabled": @(value.enabled), @"sun": @(value.sunPermitted),
                 @"mode": @(value.mode), @"strength": @(lroundf(amount * 1000)),
                 @"start": @(valid ? start.hour * 60 + start.minute : 1320),
                 @"end": @(valid ? end.hour * 60 + end.minute : 420),
                 @"available": @(value.available && value.disabled == 0 && setters)};
    } @catch (NSException *exception) { return nil; }
}

BOOL MDWriteNightShift(NSDictionary<NSString *, NSNumber *> *expected, NSString *field,
                       NSInteger value, NSInteger second) {
    if (![NSThread isMainThread]) return NO;
    @try {
        NSDictionary *current = MDReadNightShift();
        if (![current[@"available"] boolValue] || ![current isEqualToDictionary:expected]) return NO;
        NSObject *client = NightClient();
        if ([field isEqualToString:@"enabled"] && (value == 0 || value == 1)) {
            SEL sel = NSSelectorFromString(@"setEnabled:");
            bool (*set)(id,SEL,bool) = (void *)Checked(client,sel,"B",NULL);
            return set && set(client,sel,value != 0);
        }
        if ([field isEqualToString:@"strength"] && value >= 0 && value <= 1000) {
            SEL sel = NSSelectorFromString(@"setStrength:commit:");
            bool (*set)(id,SEL,float,bool) = (void *)Checked(client,sel,"f","B");
            return set && set(client,sel,(float)value/1000.0f,true);
        }
        if ([field isEqualToString:@"mode"] && value >= 0 && value <= 2 &&
            (value != 1 || [current[@"sun"] boolValue])) {
            SEL sel = NSSelectorFromString(@"setMode:");
            bool (*set)(id,SEL,int) = (void *)Checked(client,sel,"i",NULL);
            return set && set(client,sel,(int)value);
        }
        if ([field isEqualToString:@"hours"] && value >= 0 && value < 1440 && second >= 0 &&
            second < 1440 && value != second) {
            SEL sel = NSSelectorFromString(@"setSchedule:");
            bool (*set)(id,SEL,const MDInterval *) = (void *)Checked(client,sel,"r^{?={?=ii}{?=ii}}",NULL);
            MDInterval hours = {{(int)value / 60, (int)value % 60}, {(int)second / 60, (int)second % 60}};
            return set && set(client,sel,&hours);
        }
    } @catch (NSException *exception) { return NO; }
    return NO;
}
