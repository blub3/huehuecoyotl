#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Main-thread transport for catalog music. Swift owns the queue and stream tickets.
@interface CoyotlMusicOutput : NSObject
@property (nonatomic, copy, nullable) void (^started)(int64_t entry);
@property (nonatomic, copy, nullable) void (^finished)(int64_t entry, BOOL completed, NSString *_Nullable error);
@property (nonatomic, copy, nullable) void (^status)(double position, double duration, BOOL ready, BOOL paused, BOOL buffering);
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
- (void)seekToSeconds:(double)position;
@end

NS_ASSUME_NONNULL_END
