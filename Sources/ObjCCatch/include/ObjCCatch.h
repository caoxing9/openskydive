#import <Foundation/Foundation.h>

/// Runs `block`, turning an Objective-C exception into an NSError: Swift
/// can't catch those, and some system calls (AVAudioEngine's) throw them.
BOOL OSDCatch(NS_NOESCAPE void (^_Nonnull block)(void), NSError *_Nullable *_Nullable error);
