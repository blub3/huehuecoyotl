#define GL_SILENCE_DEPRECATION
#import "MKVView.h"

#import <OpenGL/gl3.h>
#import <dlfcn.h>
#import <mpv/client.h>
#import <mpv/render_gl.h>
#import <mpv/stream_cb.h>
#import <os/log.h>

extern int coyotl_stream_open(void *context, char *uri, mpv_stream_cb_info *info);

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
    NSArray<NSString *> *_subtitles;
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
                  subtitles:(NSArray<NSString *> *)subtitles
                   lifetime:(id)lifetime
                     update:(CoyotlMKVUpdate)update {
    self = [super initWithFrame:NSZeroRect];
    if (self) {
        _url = url;
        _subtitles = [subtitles copy];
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
        {"terminal", "no"}, {"audio-client-name", "Huehuecoyotl"},
    };
    for (size_t i = 0; i < sizeof options / sizeof options[0]; i++) {
        mpv_set_option_string(_player, options[i][0], options[i][1]);
    }
    int result = mpv_initialize(_player);
    if (result < 0) {
        [self fail:@(mpv_error_string(result))];
        return;
    }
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
    result = path ? mpv_command_async(_player, 1, load) : MPV_ERROR_INVALID_PARAMETER;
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
            for (NSString *subtitle in _subtitles) {
                const char *args[] = {"sub-add", subtitle.UTF8String, "auto", NULL};
                mpv_command_async(_player, 0, args);
            }
        } else if (event->event_id == MPV_EVENT_COMMAND_REPLY && event->reply_userdata == 1
                   && event->error < 0) {
            [self fail:@(mpv_error_string(event->error))];
            return;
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

- (void)cycleAudio {
    if (_player == NULL) return;
    const char *args[] = {"cycle", "audio", NULL};
    mpv_command_async(_player, 0, args);
}

- (void)cycleSubtitles {
    if (_player == NULL) return;
    const char *args[] = {"cycle", "sub", NULL};
    mpv_command_async(_player, 0, args);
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
    NSURL *url = _url;
    id lifetime = _lifetime;
    _lifetime = nil;
    BOOL scoped = _scoped;
    _scoped = NO;
    if (player || scoped || lifetime) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            // mpv can still be reading while it shuts down on this queue.
            __attribute__((objc_precise_lifetime)) id streamLifetime = lifetime;
            if (player) mpv_terminate_destroy(player);
            if (scoped) [url stopAccessingSecurityScopedResource];
            (void)streamLifetime;
        });
    }
}

- (void)dealloc {
    [self stop];
}
@end

#pragma clang diagnostic pop
