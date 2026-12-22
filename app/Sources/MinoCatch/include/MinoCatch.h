#import <AVFAudio/AVFAudio.h>

NS_ASSUME_NONNULL_BEGIN

/// `installTapOnBus:` that says why it failed instead of ending the app.
/// AVFAudio raises an Objective-C exception for a microphone that is not there
/// or changed its format a moment ago; Swift cannot catch one.
/// Nil: the tap is in place.
FOUNDATION_EXPORT NSString *_Nullable MinoInstallTap(AVAudioNode *node, AVAudioNodeBus bus, AVAudioFrameCount size,
                                                     AVAudioFormat *_Nullable format, AVAudioNodeTapBlock block);

NS_ASSUME_NONNULL_END
