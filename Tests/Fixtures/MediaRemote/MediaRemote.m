// A stand-in for macOS's MediaRemote, for MediaPauseTests: pilot-media.m is built against it, so nothing on this Mac is
// paused or played. Like the real one it takes a command 50 ms after it was sent, and never once the sender has
// ended; a player plays 0.1 s after its Play was taken.
// Its world is files in FOLDER: `now`, the now-playing app's process, whether it plays and a title ("123 1 A"); `next`, when there,
// what `now` becomes, a line at a time: the first once a Pause is taken, then one after each question whether it plays;
// `heard`, each command taken.
#import <Foundation/Foundation.h>

static NSString *file(NSString *name) { return [@FOLDER stringByAppendingPathComponent:name]; }
static NSArray<NSString *> *now(void) {
    return [[NSString stringWithContentsOfFile:file(@"now") encoding:NSUTF8StringEncoding error:nil] componentsSeparatedByString:@" "];
}
static BOOL paused;   // a Pause was taken

/// The next line becomes `now`; NO without one.
static BOOL turn(void) {
    NSMutableArray<NSString *> *next = [[[NSString stringWithContentsOfFile:file(@"next") encoding:NSUTF8StringEncoding error:nil]
        componentsSeparatedByString:@"\n"] mutableCopy];
    if (!next.firstObject.length) return NO;
    [next[0] writeToFile:file(@"now") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [next removeObjectAtIndex:0];
    [[next componentsJoinedByString:@"\n"] writeToFile:file(@"next") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return YES;
}

static void deliver(unsigned command, dispatch_block_t taken) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        FILE *heard = fopen(file(@"heard").UTF8String, "a");
        fprintf(heard, "%s\n", command == 0 ? "play" : command == 1 ? "pause" : "other");
        fclose(heard);
        if (command == 1) paused = YES;
        dispatch_block_t change = ^{
            [[NSString stringWithFormat:@"%@ %d %@", now()[0], command != 1, now()[2]] writeToFile:file(@"now") atomically:YES encoding:NSUTF8StringEncoding error:nil];
        };
        if (command != 1) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), change);
        else if (!turn()) change();
        if (taken) taken();
    });
}

void MRMediaRemoteGetNowPlayingApplicationIsPlaying(dispatch_queue_t queue, void (^answer)(Boolean)) {
    dispatch_async(queue, ^{
        BOOL plays = now()[1].boolValue;
        if (paused) turn();
        answer(plays);
    });
}

void MRMediaRemoteGetNowPlayingInfo(dispatch_queue_t queue, void (^answer)(CFDictionaryRef)) {
    dispatch_async(queue, ^{ answer((__bridge CFDictionaryRef)@{@"kMRMediaRemoteNowPlayingInfoTitle": now()[2]}); });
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
