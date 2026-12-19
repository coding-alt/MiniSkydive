#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs `block` inside an Objective-C `@try/@catch` boundary.
/// Returns nil when the block finished normally, or a short error description
/// when an Objective-C exception (NSException) was raised — for example when
/// AVAudioEngine has no input device to install a tap on.
FOUNDATION_EXPORT NSString * _Nullable MSRunCatchingObjCException(void (^block)(void));

NS_ASSUME_NONNULL_END
