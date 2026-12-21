#pragma once

#import <AVFoundation/AVFoundation.h>

// AVAudioPlayerNode raises an Objective-C exception if its engine stops just
// before play. Convert that exception to a result Swift can handle.
static inline BOOL BuzzHuddleTryPlayAudioNode(AVAudioPlayerNode * _Nonnull player) {
  @try {
#if defined(__IPHONE_27_0) && __IPHONE_OS_VERSION_MAX_ALLOWED >= __IPHONE_27_0
    if (@available(iOS 27.0, *)) {
      NSError *error = nil;
      return [player playAndReturnError:&error];
    }
#endif
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [player play];
#pragma clang diagnostic pop
    return YES;
  } @catch (NSException *exception) {
    (void)exception;
    return NO;
  }
}
