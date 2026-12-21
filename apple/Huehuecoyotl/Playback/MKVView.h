#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^CoyotlMKVUpdate)(BOOL ready, BOOL paused, BOOL ended, double position, double duration,
                               double volume, NSString *_Nullable error);

@interface CoyotlMediaTrack : NSObject
@property (nonatomic, readonly) int64_t trackID;
@property (nonatomic, readonly) NSString *title;
@property (nonatomic, readonly) NSString *language;
@property (nonatomic, readonly) NSString *codec;
@property (nonatomic, readonly) int64_t channels;
@property (nonatomic, readonly) BOOL isSubtitle;
@property (nonatomic, readonly) BOOL isExternal;
@property (nonatomic, readonly) BOOL isForced;
@property (nonatomic, readonly) BOOL isHearingImpaired;
@property (nonatomic, readonly) BOOL isSelected;
@end

@interface CoyotlSubtitleFile : NSObject
@property (nonatomic, readonly) NSString *path;
@property (nonatomic, readonly) NSString *language;
@property (nonatomic, readonly) BOOL forced;
- (instancetype)initWithPath:(NSString *)path language:(NSString *)language forced:(BOOL)forced;
@end

@interface CoyotlChapter : NSObject
@property (nonatomic, readonly) NSInteger index;
@property (nonatomic, readonly) NSString *title;
@property (nonatomic, readonly) double start;
@end

@interface CoyotlMKVView : NSView

@property (nonatomic, readonly) NSUInteger renderedFrames;
@property (nonatomic, copy) NSArray<NSString *> *audioLanguages;
@property (nonatomic, copy) NSArray<NSString *> *subtitleLanguages;
@property (nonatomic) BOOL subtitlesOff;
@property (nonatomic) BOOL reservesSubtitleSpace;
@property (nonatomic) BOOL startsPaused;
@property (nonatomic) double initialSpeed;
@property (nonatomic, copy, nullable) void (^tracksChanged)(NSArray<CoyotlMediaTrack *> *tracks);
@property (nonatomic, copy, nullable) void (^chaptersChanged)(NSArray<CoyotlChapter *> *chapters);
@property (nonatomic, copy, nullable) void (^chapterChanged)(NSInteger index);

- (instancetype)initWithURL:(NSURL *)url
        startAtMilliseconds:(uint64_t)start
                  subtitles:(NSArray<CoyotlSubtitleFile *> *)subtitles
                   lifetime:(nullable id)lifetime
                     update:(CoyotlMKVUpdate)update;
- (void)togglePlayback;
- (void)seekTo:(double)seconds;
- (void)skipBy:(double)seconds;
- (void)changeVolume:(double)volume;
- (void)setPlaybackMuted:(BOOL)muted;
- (BOOL)selectAudioDevice:(NSString *)uid;
- (BOOL)changeSpeed:(double)speed;
- (void)selectAudioTrack:(int64_t)trackID;
- (void)selectSubtitleTrack:(int64_t)trackID;
- (void)jumpToChapter:(NSInteger)index;
- (void)addSubtitleFile:(NSURL *)url completion:(void (^)(NSString *_Nullable error))completion;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
