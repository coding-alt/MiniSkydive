#import "MSExceptionGuard.h"

NSString * _Nullable MSRunCatchingObjCException(void (^block)(void)) {
    @try {
        block();
        return nil;
    } @catch (NSException *exception) {
        if (exception.reason.length > 0) return exception.reason;
        if (exception.name.length > 0) return exception.name;
        return @"Objective-C exception";
    }
}
