// The Now Playing bridge for Fluence Notch.
//
// Since macOS 15.4, MediaRemote only hands now-playing details to Apple's own processes, so Fluence can't read them
// directly. This library is loaded by the system Perl (an Apple binary) and run there: it watches MediaRemote and
// writes one JSON object per line to standard output, and reads commands from standard input. It exits as soon as
// standard input closes, so it never outlives Fluence.
//
// Output: {"type":"state", "title":…, "artist":…, "album":…, "duration":…, "elapsed":…, "rate":…, "timestamp":…,
//          "playing":…, "bundle":…, "parentBundle":…, "pid":…, "artworkID":…, "artwork":"<base64>" (only when it changes)}
// Input:  "cmd <n>" sends MediaRemote command n; "seek <seconds>" moves the playhead; "refresh" sends the state again.

#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <stdio.h>

typedef void (*MRGetInfo)(dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*MRGetIsPlaying)(dispatch_queue_t, void (^)(Boolean));
typedef void (*MRGetPID)(dispatch_queue_t, void (^)(int));
typedef void (*MRGetClient)(dispatch_queue_t, void (^)(id));
typedef CFStringRef (*MRClientString)(id);
typedef void (*MRRegister)(dispatch_queue_t);
typedef Boolean (*MRSend)(unsigned int, CFDictionaryRef);
typedef void (*MRSetElapsed)(double);

static MRGetInfo getInfo;
static MRGetIsPlaying getIsPlaying;
static MRGetPID getPID;
static MRGetClient getClient;
static MRClientString clientBundle;
static MRClientString clientParentBundle;
static MRSend sendCommand;
static MRSetElapsed setElapsed;

static dispatch_queue_t workQueue;
static NSString *lastArtworkID;
static NSUInteger lastArtworkHash;
static BOOL pending;

static void emit(NSDictionary *object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    if (!data) return;
    @synchronized ([NSFileHandle class]) {
        fwrite(data.bytes, 1, data.length, stdout);
        fputc('\n', stdout);
        fflush(stdout);
    }
}

static id jsonSafe(id value) {
    if (!value) return [NSNull null];
    if ([value isKindOfClass:[NSDate class]]) return @([(NSDate *)value timeIntervalSince1970]);
    if ([value isKindOfClass:[NSString class]] || [value isKindOfClass:[NSNumber class]]) return value;
    return [NSNull null];
}

static void sendState(void) {
    if (!getInfo) return;
    getInfo(workQueue, ^(NSDictionary *info) {
        getIsPlaying(workQueue, ^(Boolean playing) {
            getPID(workQueue, ^(int pid) {
                void (^finish)(NSString *, NSString *) = ^(NSString *bundle, NSString *parent) {
                    NSMutableDictionary *out = [NSMutableDictionary dictionary];
                    out[@"type"] = @"state";
                    out[@"playing"] = @(playing);
                    out[@"pid"] = @(pid);
                    out[@"bundle"] = bundle ?: (id)[NSNull null];
                    out[@"parentBundle"] = parent ?: (id)[NSNull null];
                    out[@"title"] = jsonSafe(info[@"kMRMediaRemoteNowPlayingInfoTitle"]);
                    out[@"artist"] = jsonSafe(info[@"kMRMediaRemoteNowPlayingInfoArtist"]);
                    out[@"album"] = jsonSafe(info[@"kMRMediaRemoteNowPlayingInfoAlbum"]);
                    out[@"duration"] = jsonSafe(info[@"kMRMediaRemoteNowPlayingInfoDuration"]);
                    out[@"elapsed"] = jsonSafe(info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"]);
                    out[@"rate"] = jsonSafe(info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"]);
                    out[@"timestamp"] = jsonSafe(info[@"kMRMediaRemoteNowPlayingInfoTimestamp"]);
                    out[@"shuffle"] = jsonSafe(info[@"kMRMediaRemoteNowPlayingInfoShuffleMode"]);
                    out[@"repeat"] = jsonSafe(info[@"kMRMediaRemoteNowPlayingInfoRepeatMode"]);
                    NSData *artwork = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
                    NSString *artworkID = info[@"kMRMediaRemoteNowPlayingInfoArtworkIdentifier"];
                    if ([artwork isKindOfClass:[NSData class]] && artwork.length > 0 && artwork.length < 8 * 1024 * 1024) {
                        NSUInteger hash = artwork.length ^ (artwork.length > 64 ? [[artwork subdataWithRange:NSMakeRange(0, 64)] hash] : artwork.hash);
                        NSString *key = [artworkID isKindOfClass:[NSString class]] ? artworkID : [NSString stringWithFormat:@"%lu", (unsigned long)hash];
                        out[@"artworkID"] = key;
                        if (![key isEqualToString:lastArtworkID ?: @""] || hash != lastArtworkHash) {
                            out[@"artwork"] = [artwork base64EncodedStringWithOptions:0];
                            lastArtworkID = key;
                            lastArtworkHash = hash;
                        }
                    } else {
                        out[@"artworkID"] = [NSNull null];
                        lastArtworkID = nil;
                        lastArtworkHash = 0;
                    }
                    emit(out);
                };
                if (getClient && clientBundle) {
                    getClient(workQueue, ^(id client) {
                        NSString *bundle = client ? (__bridge NSString *)clientBundle(client) : nil;
                        NSString *parent = (client && clientParentBundle) ? (__bridge NSString *)clientParentBundle(client) : nil;
                        finish(bundle, parent);
                    });
                } else {
                    finish(nil, nil);
                }
            });
        });
    });
}

/// Coalesces bursts of notifications (a track change sends several) into one update.
static void scheduleState(void) {
    @synchronized ([NSFileHandle class]) {
        if (pending) return;
        pending = YES;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC), workQueue, ^{
        @synchronized ([NSFileHandle class]) { pending = NO; }
        sendState();
    });
}

static void readCommands(void) {
    char line[256];
    while (fgets(line, sizeof line, stdin)) {
        NSString *text = [[NSString stringWithUTF8String:line] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if ([text hasPrefix:@"cmd "]) {
            int command = [[text substringFromIndex:4] intValue];
            // Only the transport commands the notch uses: play, pause, toggle, stop, next, previous, skip forward/back.
            if (command >= 0 && command <= 18 && sendCommand) sendCommand((unsigned int)command, NULL);
            scheduleState();
        } else if ([text hasPrefix:@"seek "]) {
            double seconds = [[text substringFromIndex:5] doubleValue];
            if (seconds >= 0 && setElapsed) setElapsed(seconds);
            scheduleState();
        } else if ([text isEqualToString:@"refresh"]) {
            dispatch_async(workQueue, ^{ lastArtworkID = nil; lastArtworkHash = 0; sendState(); });
        }
    }
    // Fluence quit or closed the pipe.
    exit(0);
}

/// Entry point, called from the Perl loader. Never returns.
void fluence_now_playing_run(void) {
    @autoreleasepool {
        void *handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        if (!handle) { emit(@{@"type": @"error", @"message": @"MediaRemote is unavailable."}); exit(2); }
        getInfo = (MRGetInfo)dlsym(handle, "MRMediaRemoteGetNowPlayingInfo");
        getIsPlaying = (MRGetIsPlaying)dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
        getPID = (MRGetPID)dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationPID");
        getClient = (MRGetClient)dlsym(handle, "MRMediaRemoteGetNowPlayingClient");
        clientBundle = (MRClientString)dlsym(handle, "MRNowPlayingClientGetBundleIdentifier");
        clientParentBundle = (MRClientString)dlsym(handle, "MRNowPlayingClientGetParentAppBundleIdentifier");
        sendCommand = (MRSend)dlsym(handle, "MRMediaRemoteSendCommand");
        setElapsed = (MRSetElapsed)dlsym(handle, "MRMediaRemoteSetElapsedTime");
        MRRegister registerForNotifications = (MRRegister)dlsym(handle, "MRMediaRemoteRegisterForNowPlayingNotifications");
        if (!getInfo || !getIsPlaying || !getPID || !registerForNotifications) {
            emit(@{@"type": @"error", @"message": @"MediaRemote is missing functions this bridge needs."});
            exit(2);
        }
        workQueue = dispatch_queue_create("fluence.nowplaying", DISPATCH_QUEUE_SERIAL);
        registerForNotifications(workQueue);
        NSArray *names = @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                           @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                           @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
                           @"kMRMediaRemoteNowPlayingApplicationClientStateDidChange",
                           @"kMRNowPlayingPlaybackQueueChangedNotification"];
        for (NSString *name in names) {
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
                scheduleState();
            }];
        }
        emit(@{@"type": @"ready"});
        dispatch_async(workQueue, ^{ sendState(); });
        [NSThread detachNewThreadWithBlock:^{ readCommands(); }];
        // A slow heartbeat keeps the elapsed time honest for players that don't post rate changes.
        dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, workQueue);
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), 15 * NSEC_PER_SEC, 2 * NSEC_PER_SEC);
        dispatch_source_set_event_handler(timer, ^{ sendState(); });
        dispatch_resume(timer);
        CFRunLoopRun();
    }
}
