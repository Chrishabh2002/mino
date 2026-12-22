#import "MinoCatch.h"

NSString *_Nullable MinoInstallTap(AVAudioNode *node, AVAudioNodeBus bus, AVAudioFrameCount size, AVAudioFormat *_Nullable format,
                                   AVAudioNodeTapBlock block) {
    @try {
        [node installTapOnBus:bus bufferSize:size format:format block:block];
        return nil;
    } @catch (NSException *e) {
        return e.reason ?: e.name;
    }
}
