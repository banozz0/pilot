// A stand-in for macOS's MediaRemote, for MediaPauseTests: pilot-media.m is built against it, so nothing on this Mac is
// paused or played. Like the real one it takes a command 50 ms after it was sent, and never once the sender has ended.
// Its world is files in FOLDER: `now`, the now-playing app's process and whether it plays ("123 1"); `next`, when there,
// is what `now` becomes once a Pause is taken; `heard`, each command taken.
#import <Foundation/Foundation.h>

static NSString *file(NSString *name) { return [@FOLDER stringByAppendingPathComponent:name]; }
static NSArray<NSString *> *now(void) {
    return [[NSString stringWithContentsOfFile:file(@"now") encoding:NSUTF8StringEncoding error:nil] componentsSeparatedByString:@" "];
}

static void deliver(unsigned command, dispatch_block_t taken) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        FILE *heard = fopen(file(@"heard").UTF8String, "a");
        fprintf(heard, "%s\n", command == 0 ? "play" : command == 1 ? "pause" : "other");
        fclose(heard);
        NSString *next = [NSString stringWithContentsOfFile:file(@"next") encoding:NSUTF8StringEncoding error:nil];
        if (command != 1 || !next) next = [NSString stringWithFormat:@"%@ %d", now()[0], command != 1];
        [next writeToFile:file(@"now") atomically:YES encoding:NSUTF8StringEncoding error:nil];
        if (taken) taken();
    });
}

void MRMediaRemoteGetNowPlayingApplicationIsPlaying(dispatch_queue_t queue, void (^answer)(Boolean)) {
    dispatch_async(queue, ^{ answer(now()[1].boolValue); });
}

Boolean MRMediaRemoteSendCommand(int command, CFDictionaryRef options) { deliver(command, nil); return true; }

@interface MRNowPlayingRequest : NSObject
@end
@implementation MRNowPlayingRequest
+ (id)localNowPlayingPlayerPath { return @{@"client": @{@"processIdentifier": @(now()[0].intValue)}}; }
- (instancetype)initWithPlayerPath:(id)path { return [super init]; }
- (void)sendCommand:(unsigned)command options:(id)options queue:(dispatch_queue_t)queue completion:(dispatch_block_t)completion {
    deliver(command, ^{ dispatch_async(queue, completion); });
}
@end
