#define GL_SILENCE_DEPRECATION
#import "MKVView.h"

#import <OpenGL/gl3.h>
#import <dlfcn.h>
#import <math.h>
#import <mpv/client.h>
#import <mpv/render_gl.h>
#import <mpv/stream_cb.h>
#import <os/log.h>

extern int coyotl_stream_open(void *context, char *uri, mpv_stream_cb_info *info);

typedef NS_ENUM(uint64_t, CoyotlCommand) {
    CoyotlLoad = 1,
    CoyotlAddSidecar,
    CoyotlAddSubtitleFile,
};

@interface CoyotlMediaTrack ()
@property (nonatomic, readwrite) int64_t trackID;
@property (nonatomic, readwrite) NSString *title;
@property (nonatomic, readwrite) NSString *language;
@property (nonatomic, readwrite) NSString *codec;
@property (nonatomic, readwrite) int64_t channels;
@property (nonatomic, readwrite) BOOL isSubtitle;
@property (nonatomic, readwrite) BOOL isExternal;
@property (nonatomic, readwrite) BOOL isForced;
@property (nonatomic, readwrite) BOOL isHearingImpaired;
@property (nonatomic, readwrite) BOOL isSelected;
@end

@implementation CoyotlMediaTrack
@end

@interface CoyotlChapter ()
@property (nonatomic, readwrite) NSInteger index;
@property (nonatomic, readwrite) NSString *title;
@property (nonatomic, readwrite) double start;
@end

@implementation CoyotlChapter
@end

@implementation CoyotlSubtitleFile
- (instancetype)initWithPath:(NSString *)path language:(NSString *)language forced:(BOOL)forced {
    self = [super init];
    if (self) {
        _path = [path copy];
        _language = [language copy];
        _forced = forced;
    }
    return self;
}
@end

static const mpv_node *nodeField(const mpv_node *node, const char *key) {
    if (node->format != MPV_FORMAT_NODE_MAP) return NULL;
    const mpv_node_list *fields = node->u.list;
    for (int i = 0; i < fields->num; ++i) {
        if (strcmp(fields->keys[i], key) == 0) return &fields->values[i];
    }
    return NULL;
}

static NSString *nodeString(const mpv_node *node, const char *key) {
    const mpv_node *field = nodeField(node, key);
    return field && field->format == MPV_FORMAT_STRING ? (@(field->u.string) ?: @"") : @"";
}

static int64_t trackNumber(const mpv_node *track, const char *key) {
    const mpv_node *field = nodeField(track, key);
    return field && field->format == MPV_FORMAT_INT64 ? field->u.int64 : 0;
}

static BOOL trackFlag(const mpv_node *track, const char *key) {
    const mpv_node *field = nodeField(track, key);
    return field && field->format == MPV_FORMAT_FLAG && field->u.flag != 0;
}

// Keep libmpv's OpenGL integration in this file. It uses the same render API
// and render-before-load ordering as the Linux player.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

@interface CoyotlGLView : NSOpenGLView
@property (nonatomic, copy) void (^render)(NSOpenGLContext *, NSSize);
@end

@implementation CoyotlGLView
- (void)drawRect:(NSRect)dirtyRect {
    NSOpenGLContext *context = self.openGLContext;
    if (context == nil) return;
    [context makeCurrentContext];
    if (self.render) {
        self.render(context, [self convertRectToBacking:self.bounds].size);
    } else {
        glClearColor(0, 0, 0, 1);
        glClear(GL_COLOR_BUFFER_BIT);
        [context flushBuffer];
    }
}
@end

@interface CoyotlRenderRelay : NSObject
@property (nonatomic, weak) CoyotlGLView *view;
@end

@implementation CoyotlRenderRelay
@end

static void requestFrame(void *context) {
    CoyotlRenderRelay *relay = (__bridge CoyotlRenderRelay *)context;
    dispatch_async(dispatch_get_main_queue(), ^{
        relay.view.needsDisplay = YES;
    });
}

static void *getGLSymbol(void *context, const char *name) {
    return dlsym(RTLD_DEFAULT, name);
}

@implementation CoyotlMKVView {
    NSURL *_url;
    NSArray<CoyotlSubtitleFile *> *_subtitles;
    NSMutableArray<NSURL *> *_scopedSubtitles;
    NSURL *_pendingSubtitleScope;
    void (^_subtitleCompletion)(NSString *_Nullable);
    NSUInteger _pendingSidecars;
    BOOL _subtitleChosenByUser;
    id _lifetime;
    CoyotlMKVUpdate _update;
    CoyotlGLView *_video;
    CoyotlRenderRelay *_relay;
    NSTimer *_timer;
    mpv_handle *_player;
    mpv_render_context *_renderer;
    BOOL _started;
    BOOL _scoped;
    BOOL _ready;
    BOOL _awaitingResume;
    uint64_t _startMilliseconds;
}

- (instancetype)initWithURL:(NSURL *)url
        startAtMilliseconds:(uint64_t)start
                  subtitles:(NSArray<CoyotlSubtitleFile *> *)subtitles
                   lifetime:(id)lifetime
                     update:(CoyotlMKVUpdate)update {
    self = [super initWithFrame:NSZeroRect];
    if (self) {
        _url = url;
        _subtitles = [subtitles copy];
        _scopedSubtitles = [NSMutableArray array];
        _audioLanguages = @[];
        _subtitleLanguages = @[];
        _initialSpeed = 1;
        _lifetime = lifetime;
        _startMilliseconds = start;
        _awaitingResume = start > 0;
        _update = [update copy];
        self.wantsLayer = YES;
        self.layer.backgroundColor = NSColor.blackColor.CGColor;
    }
    return self;
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (self.window == nil || _started) return;

    __weak CoyotlMKVView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        CoyotlMKVView *view = weakSelf;
        if (view.window != nil && !view->_started) {
            view->_started = YES;
            [view start];
        }
    });
}

- (void)start {
    NSOpenGLPixelFormatAttribute attributes[] = {
        NSOpenGLPFAOpenGLProfile, NSOpenGLProfileVersion3_2Core,
        NSOpenGLPFADoubleBuffer, NSOpenGLPFAColorSize, 24, 0
    };
    NSOpenGLPixelFormat *format = [[NSOpenGLPixelFormat alloc] initWithAttributes:attributes];
    if (format == nil) {
        [self fail:NSLocalizedString(@"The video display could not be initialized.", nil)];
        return;
    }
    _video = [[CoyotlGLView alloc] initWithFrame:self.bounds pixelFormat:format];
    _video.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _video.wantsBestResolutionOpenGLSurface = YES;
    [self addSubview:_video];
    NSOpenGLContext *context = _video.openGLContext;
    if (context == nil) {
        [self fail:NSLocalizedString(@"The video display could not be initialized.", nil)];
        return;
    }
    [context makeCurrentContext];
    GLint interval = 1;
    [context setValues:&interval forParameter:NSOpenGLCPSwapInterval];

    _scoped = _url.isFileURL && [_url startAccessingSecurityScopedResource];
    _player = mpv_create();
    if (_player == NULL) {
        [self fail:NSLocalizedString(@"The playback engine could not start.", nil)];
        return;
    }
    const char *options[][2] = {
        {"vo", "libmpv"}, {"hwdec", "auto-safe"}, {"keep-open", "yes"},
        {"idle", "yes"}, {"config", "no"}, {"load-scripts", "no"},
        {"input-default-bindings", "no"}, {"input-vo-keyboard", "no"},
        {"cache", "auto"}, {"demuxer-max-bytes", "256MiB"}, {"demuxer-max-back-bytes", "64MiB"},
        {"terminal", "no"}, {"audio-client-name", "Huehuecoyotl"}, {"sub-auto", "no"},
    };
    for (size_t i = 0; i < sizeof options / sizeof options[0]; i++) {
        mpv_set_option_string(_player, options[i][0], options[i][1]);
    }
    if (_startsPaused) mpv_set_option_string(_player, "pause", "yes");
    mpv_set_option(_player, "speed", MPV_FORMAT_DOUBLE, &_initialSpeed);
    if (_audioLanguages.count) {
        mpv_set_option_string(_player, "alang", [_audioLanguages componentsJoinedByString:@","].UTF8String);
    }
    if (_subtitlesOff) {
        mpv_set_option_string(_player, "sid", "no");
    } else if (_subtitleLanguages.count) {
        mpv_set_option_string(_player, "slang", [_subtitleLanguages componentsJoinedByString:@","].UTF8String);
    }
    int result = mpv_initialize(_player);
    if (result < 0) {
        [self fail:@(mpv_error_string(result))];
        return;
    }
    mpv_observe_property(_player, 0, "track-list", MPV_FORMAT_NODE);
    mpv_observe_property(_player, 0, "chapter-list", MPV_FORMAT_NODE);
    mpv_observe_property(_player, 0, "chapter", MPV_FORMAT_INT64);
    if ([_url.scheme isEqualToString:@"coyotl"]) {
        result = mpv_stream_cb_add_ro(_player, "coyotl", NULL, coyotl_stream_open);
        if (result < 0) {
            [self fail:@(mpv_error_string(result))];
            return;
        }
    }

    mpv_opengl_init_params gl = {.get_proc_address = getGLSymbol};
    mpv_render_param params[] = {
        {MPV_RENDER_PARAM_API_TYPE, (void *)MPV_RENDER_API_TYPE_OPENGL},
        {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gl},
        {MPV_RENDER_PARAM_INVALID, NULL},
    };
    result = mpv_render_context_create(&_renderer, _player, params);
    if (result < 0) {
        [self fail:@(mpv_error_string(result))];
        return;
    }
    __weak CoyotlMKVView *weakSelf = self;
    _video.render = ^(NSOpenGLContext *glContext, NSSize size) {
        [weakSelf renderIn:glContext size:size];
    };
    _relay = [CoyotlRenderRelay new];
    _relay.view = _video;
    mpv_render_context_set_update_callback(_renderer, requestFrame, (__bridge void *)_relay);

    const char *path = _url.isFileURL ? _url.fileSystemRepresentation : _url.absoluteString.UTF8String;
    char start[64];
    snprintf(start, sizeof start, "start=%llu.%03llu",
             (unsigned long long)(_startMilliseconds / 1000),
             (unsigned long long)(_startMilliseconds % 1000));
    const char *load[] = {"loadfile", path, "replace", "-1", start, NULL};
    result = path ? mpv_command_async(_player, CoyotlLoad, load) : MPV_ERROR_INVALID_PARAMETER;
    if (result < 0) {
        [self fail:@(mpv_error_string(result))];
        return;
    }
    _timer = [NSTimer timerWithTimeInterval:0.15 repeats:YES block:^(NSTimer *timer) {
        [weakSelf poll];
    }];
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
}

- (void)renderIn:(NSOpenGLContext *)context size:(NSSize)size {
    if (_renderer == NULL || size.width < 1 || size.height < 1) return;
    uint64_t update = mpv_render_context_update(_renderer);
    mpv_opengl_fbo target = {.fbo = 0, .w = (int)size.width, .h = (int)size.height};
    int invert = 1;
    mpv_render_param params[] = {
        {MPV_RENDER_PARAM_OPENGL_FBO, &target},
        {MPV_RENDER_PARAM_FLIP_Y, &invert},
        {MPV_RENDER_PARAM_INVALID, NULL},
    };
    int result = mpv_render_context_render(_renderer, params);
    if (result < 0) {
        __weak CoyotlMKVView *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf fail:@(mpv_error_string(result))];
        });
        return;
    }
    [context flushBuffer];
    mpv_render_context_report_swap(_renderer);
    if (update & MPV_RENDER_UPDATE_FRAME) {
        _renderedFrames++;
        if (_renderedFrames == 1) {
            if (_url.isFileURL) {
                os_log(OS_LOG_DEFAULT, "libmpv rendered the first MKV frame");
            } else {
                os_log(OS_LOG_DEFAULT, "libmpv rendered the first network video frame");
            }
        }
    }
}

- (void)poll {
    if (_player == NULL) return;
    for (;;) {
        const mpv_event *event = mpv_wait_event(_player, 0);
        if (event->event_id == MPV_EVENT_NONE) break;
        if (event->event_id == MPV_EVENT_FILE_LOADED) {
            _ready = YES;
            [self addSidecars];
        } else if (event->event_id == MPV_EVENT_PROPERTY_CHANGE) {
            const mpv_event_property *property = event->data;
            if (strcmp(property->name, "track-list") == 0 && property->format == MPV_FORMAT_NODE) {
                [self publishTracks:[self tracksFromNode:property->data]];
            } else if (strcmp(property->name, "chapter-list") == 0 && _chaptersChanged) {
                _chaptersChanged([self chaptersFromNode:property->format == MPV_FORMAT_NODE ? property->data : NULL]);
            } else if (strcmp(property->name, "chapter") == 0 && _chapterChanged) {
                _chapterChanged(property->format == MPV_FORMAT_INT64 ? *(int64_t *)property->data : -1);
            }
        } else if (event->event_id == MPV_EVENT_COMMAND_REPLY) {
            if (event->reply_userdata == CoyotlLoad && event->error < 0) {
                [self fail:@(mpv_error_string(event->error))];
                return;
            } else if (event->reply_userdata == CoyotlAddSidecar && _pendingSidecars && --_pendingSidecars == 0) {
                [self applySubtitlePreference];
            } else if (event->reply_userdata == CoyotlAddSubtitleFile) {
                [self completeSubtitleFile:event->error];
            }
        } else if (event->event_id == MPV_EVENT_END_FILE) {
            const mpv_event_end_file *end = event->data;
            if (end->reason == MPV_END_FILE_REASON_ERROR) {
                [self fail:@(mpv_error_string(end->error))];
                return;
            }
        }
    }
    if (!_ready) return;
    double position = 0, duration = 0, volume = 100;
    int paused = 0, ended = 0;
    int positionResult = mpv_get_property(_player, "time-pos", MPV_FORMAT_DOUBLE, &position);
    mpv_get_property(_player, "duration", MPV_FORMAT_DOUBLE, &duration);
    mpv_get_property(_player, "volume", MPV_FORMAT_DOUBLE, &volume);
    mpv_get_property(_player, "pause", MPV_FORMAT_FLAG, &paused);
    mpv_get_property(_player, "eof-reached", MPV_FORMAT_FLAG, &ended);
    if (_awaitingResume) {
        // A file-loaded event can precede mpv's initial seek. Keep the saved
        // checkpoint intact if the window closes before playback reaches it.
        if (positionResult < 0 || (!ended && position + 1 < _startMilliseconds / 1000.0)) return;
        _awaitingResume = NO;
        if (_url.isFileURL) {
            os_log(OS_LOG_DEFAULT, "libmpv reached saved MKV position %{public}.3f s", position);
        } else {
            os_log(OS_LOG_DEFAULT, "libmpv reached saved network position %{public}.3f s", position);
        }
    }
    _update(YES, paused != 0, ended != 0, position, duration, volume, nil);
}

- (void)fail:(NSString *)message {
    _update(NO, YES, NO, 0, 0, 100, message);
    [self stop];
}

- (void)togglePlayback {
    if (_player == NULL) return;
    const char *args[] = {"cycle", "pause", NULL};
    mpv_command_async(_player, 0, args);
}

- (void)seekTo:(double)seconds {
    if (_player == NULL) return;
    double time = seconds;
    mpv_set_property_async(_player, 0, "time-pos", MPV_FORMAT_DOUBLE, &time);
}

- (void)skipBy:(double)seconds {
    if (_player == NULL) return;
    char step[32];
    snprintf(step, sizeof step, "%d", (int)seconds);
    const char *args[] = {"seek", step, "relative", NULL};
    mpv_command_async(_player, 0, args);
}

- (void)changeVolume:(double)volume {
    if (_player == NULL) return;
    double level = volume;
    mpv_set_property_async(_player, 0, "volume", MPV_FORMAT_DOUBLE, &level);
}

- (void)setReservesSubtitleSpace:(BOOL)reservesSubtitleSpace {
    if (_reservesSubtitleSpace == reservesSubtitleSpace) return;
    _reservesSubtitleSpace = reservesSubtitleSpace;
    if (!_player) return;
    // Leave room for the floating panel without resizing the video or changing subtitle styling.
    double position = reservesSubtitleSpace ? 74.0 : 100.0;
    mpv_set_property_async(_player, 0, "sub-pos", MPV_FORMAT_DOUBLE, &position);
}

- (void)setPlaybackMuted:(BOOL)muted {
    if (!_player) return;
    int flag = muted;
    mpv_set_property_async(_player, 0, "mute", MPV_FORMAT_FLAG, &flag);
}

- (BOOL)selectAudioDevice:(NSString *)uid {
    if (!_player) return NO;
    NSString *device = uid.length ? [@"coreaudio/" stringByAppendingString:uid] : @"auto";
    return mpv_set_property_string(_player, "audio-device", device.UTF8String) >= 0;
}

- (BOOL)changeSpeed:(double)speed {
    if (!_player || !_ready || !isfinite(speed)) return NO;
    return mpv_set_property_async(_player, 0, "speed", MPV_FORMAT_DOUBLE, &speed) >= 0;
}

- (NSArray<CoyotlMediaTrack *> *)tracksFromNode:(const mpv_node *)node {
    if (!node || node->format != MPV_FORMAT_NODE_ARRAY) return @[];
    NSMutableArray<CoyotlMediaTrack *> *tracks = [NSMutableArray array];
    for (int i = 0; i < node->u.list->num; ++i) {
        const mpv_node *entry = &node->u.list->values[i];
        NSString *type = nodeString(entry, "type");
        BOOL subtitle = [type isEqualToString:@"sub"];
        int64_t trackID = trackNumber(entry, "id");
        if ((!subtitle && ![type isEqualToString:@"audio"]) || trackID <= 0) continue;
        CoyotlMediaTrack *track = [CoyotlMediaTrack new];
        track.trackID = trackID;
        track.title = nodeString(entry, "title");
        track.language = nodeString(entry, "lang");
        track.codec = nodeString(entry, "codec");
        track.channels = trackNumber(entry, "demux-channel-count");
        track.isSubtitle = subtitle;
        track.isHearingImpaired = trackFlag(entry, "hearing-impaired");
        track.isExternal = trackFlag(entry, "external");
        BOOL forcedSidecar = subtitle && track.isExternal &&
            [track.title isEqualToString:NSLocalizedString(@"Forced", nil)];
        if (track.isExternal && (forcedSidecar || !track.title.length)) {
            NSString *path = nodeString(entry, "external-filename");
            track.title = [path hasPrefix:@"coyotl://"]
                ? ([NSURL URLWithString:path].lastPathComponent ?: @"")
                : path.lastPathComponent;
        }
        track.isForced = trackFlag(entry, "forced") || forcedSidecar;
        track.isSelected = trackFlag(entry, "selected");
        [tracks addObject:track];
    }
    return tracks;
}

- (NSArray<CoyotlChapter *> *)chaptersFromNode:(const mpv_node *)node {
    if (!node || node->format != MPV_FORMAT_NODE_ARRAY) return @[];
    NSMutableArray<CoyotlChapter *> *chapters = [NSMutableArray array];
    for (int i = 0; i < node->u.list->num; ++i) {
        const mpv_node *entry = &node->u.list->values[i];
        const mpv_node *time = nodeField(entry, "time");
        if (!time || time->format != MPV_FORMAT_DOUBLE || !isfinite(time->u.double_)) continue;
        CoyotlChapter *chapter = [CoyotlChapter new];
        chapter.index = i;
        chapter.title = nodeString(entry, "title");
        chapter.start = fmax(0, time->u.double_);
        [chapters addObject:chapter];
    }
    return chapters;
}

- (void)publishTracks:(NSArray<CoyotlMediaTrack *> *)tracks {
    if (_tracksChanged) _tracksChanged(tracks);
}

- (NSArray<CoyotlMediaTrack *> *)currentTracks {
    mpv_node node;
    if (mpv_get_property(_player, "track-list", MPV_FORMAT_NODE, &node) < 0) return @[];
    NSArray<CoyotlMediaTrack *> *tracks = [self tracksFromNode:&node];
    mpv_free_node_contents(&node);
    return tracks;
}

- (void)addSidecars {
    for (CoyotlSubtitleFile *subtitle in _subtitles) {
        // As on Linux, carry the forced marker in the title because libmpv may ignore
        // the forced flag when an external subtitle is added.
        NSString *title = subtitle.forced ? NSLocalizedString(@"Forced", nil) : @"";
        const char *args[] = {"sub-add", subtitle.path.UTF8String, "auto", title.UTF8String,
                              subtitle.language.UTF8String, NULL};
        if (mpv_command_async(_player, CoyotlAddSidecar, args) >= 0) ++_pendingSidecars;
    }
    if (_pendingSidecars == 0) [self applySubtitlePreference];
}

- (void)applySubtitlePreference {
    NSArray<CoyotlMediaTrack *> *tracks = [self currentTracks];
    [self publishTracks:tracks];
    if (_subtitleChosenByUser || _subtitlesOff || _subtitleLanguages.count == 0) return;
    CoyotlMediaTrack *best = nil;
    for (CoyotlMediaTrack *track in tracks) {
        if (!track.isSubtitle || ![_subtitleLanguages containsObject:track.language.lowercaseString]) continue;
        if (!best || !track.isForced) best = track;
        if (!track.isForced) break;
    }
    if (best) [self setTrack:best.trackID property:"sid"];
}

- (void)setTrack:(int64_t)trackID property:(const char *)property {
    if (_player == NULL) return;
    NSString *value = trackID > 0 ? [@(trackID) stringValue] : @"no";
    const char *args[] = {"set", property, value.UTF8String, NULL};
    mpv_command_async(_player, 0, args);
}

- (void)selectAudioTrack:(int64_t)trackID {
    [self setTrack:trackID property:"aid"];
}

- (void)selectSubtitleTrack:(int64_t)trackID {
    _subtitleChosenByUser = YES;
    [self setTrack:trackID property:"sid"];
}

- (void)jumpToChapter:(NSInteger)index {
    if (!_player || !_ready || index < 0) return;
    int64_t chapter = index;
    mpv_set_property_async(_player, 0, "chapter", MPV_FORMAT_INT64, &chapter);
}

- (void)addSubtitleFile:(NSURL *)url completion:(void (^)(NSString *_Nullable))completion {
    if (!_ready || _player == NULL || _subtitleCompletion || !url.isFileURL || !url.fileSystemRepresentation) {
        completion(NSLocalizedString(@"The subtitle file couldn’t be opened.", nil));
        return;
    }
    _subtitleChosenByUser = YES;
    _subtitleCompletion = [completion copy];
    if ([url startAccessingSecurityScopedResource]) {
        _pendingSubtitleScope = url;
    }
    const char *args[] = {"sub-add", url.fileSystemRepresentation, "cached", NULL};
    int result = mpv_command_async(_player, CoyotlAddSubtitleFile, args);
    if (result < 0) [self completeSubtitleFile:result];
}

- (void)completeSubtitleFile:(int)result {
    if (_pendingSubtitleScope) {
        if (result < 0) {
            [_pendingSubtitleScope stopAccessingSecurityScopedResource];
        } else {
            [_scopedSubtitles addObject:_pendingSubtitleScope];
        }
        _pendingSubtitleScope = nil;
    }
    void (^completion)(NSString *_Nullable) = _subtitleCompletion;
    _subtitleCompletion = nil;
    if (result >= 0) [self publishTracks:[self currentTracks]];
    if (completion) completion(result < 0 ? @(mpv_error_string(result)) : nil);
}

- (void)stop {
    _started = YES;
    [_timer invalidate];
    _timer = nil;
    _video.render = nil;
    if (_renderer) {
        _relay.view = nil;
        [_video.openGLContext makeCurrentContext];
        mpv_render_context_set_update_callback(_renderer, NULL, NULL);
        mpv_render_context_free(_renderer);
        _renderer = NULL;
        _relay = nil;
    }
    mpv_handle *player = _player;
    _player = NULL;
    if (_pendingSubtitleScope) [_scopedSubtitles addObject:_pendingSubtitleScope];
    NSArray<NSURL *> *subtitleScopes = [_scopedSubtitles copy];
    [_scopedSubtitles removeAllObjects];
    _pendingSubtitleScope = nil;
    _subtitleCompletion = nil;
    NSURL *url = _url;
    id lifetime = _lifetime;
    _lifetime = nil;
    BOOL scoped = _scoped;
    _scoped = NO;
    if (player || scoped || lifetime || subtitleScopes.count) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            // mpv can still be reading while it shuts down on this queue.
            __attribute__((objc_precise_lifetime)) id streamLifetime = lifetime;
            if (player) mpv_terminate_destroy(player);
            if (scoped) [url stopAccessingSecurityScopedResource];
            for (NSURL *subtitle in subtitleScopes) [subtitle stopAccessingSecurityScopedResource];
            (void)streamLifetime;
        });
    }
}

- (void)dealloc {
    [self stop];
}
@end

#pragma clang diagnostic pop
