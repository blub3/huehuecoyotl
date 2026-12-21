#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef struct {
    int64_t sourceRate;
    int64_t sourceChannels;
    int64_t outputRate;
    int64_t outputChannels;
    bool exclusive;
    bool formatMatches;
    bool usingDefaultFallback;
    bool unavailable;
} CoyotlMusicSignal;

// The Core Audio output device list is available even when no music is playing.
@interface CoyotlMusicDevices : NSObject
@property (nonatomic, copy, nullable) void (^changed)(void);
@property (nonatomic, copy, readonly) NSDictionary<NSString *, NSString *> *namesByUID;
@property (nonatomic, copy, readonly, nullable) NSString *defaultOutputUID;
- (uint32_t)transportForUID:(NSString *)uid NS_SWIFT_NAME(transport(for:));
@end

// Main-thread transport for catalog music. Swift owns the queue and stream tickets.
@interface CoyotlMusicOutput : NSObject
@property (nonatomic, copy, nullable) void (^started)(int64_t entry);
@property (nonatomic, copy, nullable) void (^finished)(int64_t entry, BOOL completed, NSString *_Nullable error);
@property (nonatomic, copy, nullable) void (^status)(double position, double duration, BOOL ready, BOOL paused, BOOL buffering);
@property (nonatomic, copy, nullable) void (^signalChanged)(CoyotlMusicSignal signal, NSString *_Nullable deviceUID,
                                                           NSString *_Nullable deviceName);
@property (nonatomic, copy, readonly, nullable) NSString *failure;

- (instancetype)initWithCaptureURL:(nullable NSURL *)captureURL;
- (int64_t)loadURL:(NSURL *)url append:(BOOL)append startAtMilliseconds:(uint64_t)position
    NS_SWIFT_NAME(load(_:append:startAt:));
- (int64_t)discardUpcoming;
- (void)poll;
- (void)stop;
- (void)setPlaybackPaused:(BOOL)paused;
- (void)setPlaybackRate:(double)rate;
- (void)setVolumePercent:(double)volume;
- (void)configureBitPerfect:(BOOL)bitPerfect replayGain:(NSString *)replayGain
                      rate:(double)rate volume:(double)volume deviceUID:(NSString *)deviceUID
    NS_SWIFT_NAME(configure(bitPerfect:replayGain:rate:volume:deviceUID:));
- (void)refreshAudioRoute;
- (void)seekToSeconds:(double)position;
@end

NS_ASSUME_NONNULL_END
