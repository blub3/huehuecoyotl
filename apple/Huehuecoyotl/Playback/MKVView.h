#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^CoyotlMKVUpdate)(BOOL ready, BOOL paused, double position, double duration,
                               double volume, NSString *_Nullable error);

@interface CoyotlMKVView : NSView

@property (nonatomic, readonly) NSUInteger renderedFrames;

- (instancetype)initWithURL:(NSURL *)url update:(CoyotlMKVUpdate)update;
- (void)togglePlayback;
- (void)seekTo:(double)seconds;
- (void)skipBy:(double)seconds;
- (void)changeVolume:(double)volume;
- (void)cycleAudio;
- (void)cycleSubtitles;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
