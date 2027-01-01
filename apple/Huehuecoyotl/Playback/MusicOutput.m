#import "MusicOutput.h"

#import <CoreAudio/CoreAudio.h>
#import <math.h>
#import <mpv/stream_cb.h>
#import <unistd.h>
#import "../../../app/src/musicoptions.h"

extern int coyotl_stream_open(void *context, char *uri, mpv_stream_cb_info *info);

typedef struct {
    int64_t rate;
    int64_t channels;
    char format[24];
    char layout[128];
} MusicFormat;

static MusicFormat readFormat(mpv_handle *player, const char *property) {
    MusicFormat result = {0};
    mpv_node node;
    if (mpv_get_property(player, property, MPV_FORMAT_NODE, &node) < 0) return result;
    if (node.format == MPV_FORMAT_NODE_MAP) {
        const mpv_node_list *fields = node.u.list;
        for (int i = 0; i < fields->num; ++i) {
            const char *key = fields->keys[i];
            const mpv_node value = fields->values[i];
            if (value.format == MPV_FORMAT_INT64 && strcmp(key, "samplerate") == 0) {
                result.rate = value.u.int64;
            } else if (value.format == MPV_FORMAT_INT64 && strcmp(key, "channel-count") == 0) {
                result.channels = value.u.int64;
            } else if (value.format == MPV_FORMAT_STRING && strcmp(key, "format") == 0) {
                size_t length = strlcpy(result.format, value.u.string, sizeof result.format);
                // Planar and interleaved forms carry the same samples.
                if (length > 0 && length < sizeof result.format && result.format[length - 1] == 'p') {
                    result.format[length - 1] = '\0';
                }
            } else if (value.format == MPV_FORMAT_STRING && strcmp(key, "channels") == 0) {
                strlcpy(result.layout, value.u.string, sizeof result.layout);
            }
        }
    }
    mpv_free_node_contents(&node);
    return result;
}

static AudioObjectPropertyAddress globalProperty(AudioObjectPropertySelector selector) {
    return (AudioObjectPropertyAddress){selector, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
}

static AudioDeviceID defaultAudioDevice(void) {
    AudioObjectPropertyAddress address = globalProperty(kAudioHardwarePropertyDefaultOutputDevice);
    AudioDeviceID device = kAudioObjectUnknown;
    UInt32 size = sizeof device;
    return AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, NULL, &size, &device) == noErr
        ? device : kAudioObjectUnknown;
}

static NSString *deviceString(AudioDeviceID device, AudioObjectPropertySelector selector) {
    if (device == kAudioObjectUnknown) return nil;
    AudioObjectPropertyAddress address = globalProperty(selector);
    CFStringRef value = NULL;
    UInt32 size = sizeof value;
    if (AudioObjectGetPropertyData(device, &address, 0, NULL, &size, &value) != noErr) return nil;
    return CFBridgingRelease(value);
}

static BOOL isOutputDevice(AudioDeviceID device) {
    AudioObjectPropertyAddress streams = {kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput,
                                          kAudioObjectPropertyElementMain};
    UInt32 size = 0;
    return device != kAudioObjectUnknown &&
           AudioObjectGetPropertyDataSize(device, &streams, 0, NULL, &size) == noErr && size > 0;
}

static AudioDeviceID audioDeviceForUID(NSString *uid) {
    AudioObjectPropertyAddress address = globalProperty(kAudioHardwarePropertyTranslateUIDToDevice);
    CFStringRef qualifier = (__bridge CFStringRef)uid;
    AudioDeviceID device = kAudioObjectUnknown;
    UInt32 size = sizeof device;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, sizeof qualifier, &qualifier, &size, &device) != noErr ||
        !isOutputDevice(device)) return kAudioObjectUnknown;
    return device;
}

static BOOL ownsAudioDevice(AudioDeviceID device) {
    AudioObjectPropertyAddress address = globalProperty(kAudioDevicePropertyHogMode);
    pid_t owner = -1;
    UInt32 size = sizeof owner;
    return device != kAudioObjectUnknown &&
        AudioObjectGetPropertyData(device, &address, 0, NULL, &size, &owner) == noErr && owner == getpid();
}

@implementation CoyotlMusicDevices {
    AudioObjectPropertyListenerBlock _listener;
}

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    __weak CoyotlMusicDevices *weakSelf = self;
    _listener = ^(__unused UInt32 count, __unused const AudioObjectPropertyAddress *addresses) {
        CoyotlMusicDevices *devices = weakSelf;
        if (devices.changed) devices.changed();
    };
    AudioObjectPropertyAddress deviceList = globalProperty(kAudioHardwarePropertyDevices);
    AudioObjectPropertyAddress defaultDevice = globalProperty(kAudioHardwarePropertyDefaultOutputDevice);
    AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &deviceList, dispatch_get_main_queue(), _listener);
    AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &defaultDevice, dispatch_get_main_queue(), _listener);
    return self;
}

- (NSDictionary<NSString *, NSString *> *)namesByUID {
    AudioObjectPropertyAddress address = globalProperty(kAudioHardwarePropertyDevices);
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &address, 0, NULL, &size) != noErr) return @{};
    NSMutableData *data = [NSMutableData dataWithLength:size];
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, NULL, &size, data.mutableBytes) != noErr) return @{};

    NSMutableDictionary<NSString *, NSString *> *outputs = [NSMutableDictionary dictionary];
    const AudioDeviceID *devices = data.bytes;
    for (size_t i = 0; i < size / sizeof *devices; ++i) {
        if (!isOutputDevice(devices[i])) continue;
        NSString *uid = deviceString(devices[i], kAudioDevicePropertyDeviceUID);
        NSString *name = deviceString(devices[i], kAudioObjectPropertyName);
        if (uid.length && name.length) outputs[uid] = name;
    }
    return [outputs copy];
}

- (NSString *)defaultOutputUID {
    return deviceString(defaultAudioDevice(), kAudioDevicePropertyDeviceUID);
}

- (uint32_t)transportForUID:(NSString *)uid {
    AudioObjectPropertyAddress address = globalProperty(kAudioDevicePropertyTransportType);
    UInt32 transport = kAudioDeviceTransportTypeUnknown, size = sizeof transport;
    AudioDeviceID device = audioDeviceForUID(uid);
    if (device != kAudioObjectUnknown) {
        AudioObjectGetPropertyData(device, &address, 0, NULL, &size, &transport);
    }
    return transport;
}

- (void)dealloc {
    AudioObjectPropertyAddress devices = globalProperty(kAudioHardwarePropertyDevices);
    AudioObjectPropertyAddress defaultDevice = globalProperty(kAudioHardwarePropertyDefaultOutputDevice);
    AudioObjectRemovePropertyListenerBlock(kAudioObjectSystemObject, &devices, dispatch_get_main_queue(), _listener);
    AudioObjectRemovePropertyListenerBlock(kAudioObjectSystemObject, &defaultDevice, dispatch_get_main_queue(), _listener);
}
@end

typedef NS_ENUM(NSInteger, MusicRoute) {
    MusicRouteExclusive,
    MusicRouteShared,
    MusicRouteDefaultFallback,
};

@implementation CoyotlMusicOutput {
    mpv_handle *_player;
    NSTimer *_timer;
    BOOL _ready;
    BOOL _capturesPCM;
    BOOL _bitPerfect;
    BOOL _signalNeedsUpdate;
    NSString *_deviceUID;
    AudioDeviceID _preferredDevice;
    AudioDeviceID _defaultDevice;
    MusicRoute _route;
}

- (instancetype)initWithCaptureURL:(NSURL *)captureURL {
    self = [super init];
    if (!self) return nil;

    _player = mpv_create();
    if (!_player) {
        _failure = NSLocalizedString(@"The music playback engine could not start.", nil);
        return self;
    }
    setMusicOptions(_player);
    mpv_set_option_string(_player, "config", "no");
    mpv_set_option_string(_player, "load-scripts", "no");
    mpv_set_option_string(_player, "terminal", "no");
    // Install both entries before the first one can start, even for very short tracks.
    mpv_set_option_string(_player, "pause", "yes");
    if (captureURL) {
        // The audio regression harness uses the same transport with a PCM sink.
        _capturesPCM = YES;
        mpv_set_option_string(_player, "ao", "pcm");
        mpv_set_option_string(_player, "ao-pcm-file", captureURL.fileSystemRepresentation);
        mpv_set_option_string(_player, "ao-pcm-waveheader", "yes");
    } else {
        // Keep the queue entry alive while we try a working route if an output cannot open.
        mpv_set_option_string(_player, "audio-fallback-to-null", "yes");
        mpv_set_option_string(_player, "ao", "coreaudio");
    }
    _deviceUID = @"";
    _route = MusicRouteShared;
    _defaultDevice = defaultAudioDevice();

    int result = mpv_initialize(_player);
    if (result >= 0) result = mpv_stream_cb_add_ro(_player, "coyotl", NULL, coyotl_stream_open);
    if (result < 0) {
        _failure = @(mpv_error_string(result));
        [self stop];
        return self;
    }

    __weak CoyotlMusicOutput *weakSelf = self;
    _timer = [NSTimer timerWithTimeInterval:0.075 repeats:YES block:^(__unused NSTimer *timer) {
        [weakSelf poll];
    }];
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
    return self;
}

- (int64_t)loadURL:(NSURL *)url append:(BOOL)append startAtMilliseconds:(uint64_t)position {
    if (!_player) return -1;

    const char *path = url.isFileURL ? url.fileSystemRepresentation : url.absoluteString.UTF8String;
    if (!path) return -1;
    char options[96];
    BOOL network = [url.scheme isEqualToString:@"coyotl"];
    if (position > 0) {
        snprintf(options, sizeof options, "start=%llu.%03llu%s",
                 (unsigned long long)(position / 1000), (unsigned long long)(position % 1000),
                 network ? ",cache=yes" : "");
    } else {
        snprintf(options, sizeof options, "%s", network ? "cache=yes" : "");
    }
    const char *args[] = {"loadfile", path, append ? "append" : "replace", "-1", options, NULL};
    mpv_node result;
    if (mpv_command_ret(_player, args, &result) < 0) return -1;

    int64_t entry = -1;
    if (result.format == MPV_FORMAT_NODE_MAP) {
        const mpv_node_list *fields = result.u.list;
        for (int i = 0; i < fields->num; ++i) {
            if (strcmp(fields->keys[i], "playlist_entry_id") == 0 &&
                fields->values[i].format == MPV_FORMAT_INT64) {
                entry = fields->values[i].u.int64;
                break;
            }
        }
    }
    mpv_free_node_contents(&result);
    return entry;
}

- (int64_t)discardUpcoming {
    if (!_player) return -1;
    // mpv keeps its current entry atomically, even when the next track just started.
    const char *args[] = {"playlist-clear", NULL};
    if (mpv_command(_player, args) < 0) return -1;
    int64_t entry = -1;
    mpv_get_property(_player, "playlist/0/id", MPV_FORMAT_INT64, &entry);
    return entry;
}

- (void)poll {
    while (_player) {
        const mpv_event *event = mpv_wait_event(_player, 0);
        if (event->event_id == MPV_EVENT_NONE) break;
        if (event->event_id == MPV_EVENT_START_FILE) {
            const mpv_event_start_file *start = event->data;
            _ready = NO;
            _signalNeedsUpdate = YES;
            if (_started) _started(start->playlist_entry_id);
        } else if (event->event_id == MPV_EVENT_FILE_LOADED) {
            _ready = YES;
            _signalNeedsUpdate = YES;
        } else if (event->event_id == MPV_EVENT_AUDIO_RECONFIG) {
            _signalNeedsUpdate = YES;
        } else if (event->event_id == MPV_EVENT_END_FILE) {
            const mpv_event_end_file *end = event->data;
            _ready = NO;
            if (_finished) {
                NSString *error = end->reason == MPV_END_FILE_REASON_ERROR ? @(mpv_error_string(end->error)) : nil;
                _finished(end->playlist_entry_id, end->reason == MPV_END_FILE_REASON_EOF, error);
            }
        }
    }
    if (_player && _ready && _signalNeedsUpdate) {
        _signalNeedsUpdate = NO;
        [self updateSignal];
    }
    if (!_player || !_status) return;
    double position = 0, duration = 0;
    int paused = 0, buffering = 0;
    mpv_get_property(_player, "time-pos", MPV_FORMAT_DOUBLE, &position);
    mpv_get_property(_player, "duration", MPV_FORMAT_DOUBLE, &duration);
    mpv_get_property(_player, "pause", MPV_FORMAT_FLAG, &paused);
    mpv_get_property(_player, "paused-for-cache", MPV_FORMAT_FLAG, &buffering);
    _status(position, duration, _ready, paused != 0, buffering != 0);
}

- (void)updateSignal {
    char *driver = mpv_get_property_string(_player, "current-ao");
    if (!driver) return;
    BOOL exclusiveDriver = strcmp(driver, "coreaudio_exclusive") == 0;
    BOOL noOutput = strcmp(driver, "null") == 0;
    mpv_free(driver);
    if (!_capturesPCM && !noOutput && exclusiveDriver != (_route == MusicRouteExclusive)) return;
    AudioDeviceID device = _route != MusicRouteDefaultFallback && _deviceUID.length
        ? _preferredDevice : defaultAudioDevice();
    BOOL exclusive = _route == MusicRouteExclusive && exclusiveDriver && ownsAudioDevice(device);
    if (_route == MusicRouteExclusive && (noOutput || (exclusiveDriver && !exclusive))) {
        // The direct driver may open without acquiring hog mode. Try the same device in shared mode.
        [self applyAudioRoute:MusicRouteShared];
        return;
    }
    if (noOutput && _route == MusicRouteShared && _deviceUID.length) {
        [self applyAudioRoute:MusicRouteDefaultFallback];
        return;
    }
    if (noOutput) {
        [self setPlaybackPaused:YES];
        if (_signalChanged) _signalChanged((CoyotlMusicSignal){.unavailable = true}, nil, nil);
        return;
    }
    if (!_signalChanged) return;
    MusicFormat source = readFormat(_player, "audio-params");
    MusicFormat output = readFormat(_player, "audio-out-params");
    BOOL matches = source.rate > 0 && source.rate == output.rate &&
                   source.channels > 0 && source.channels == output.channels &&
                   source.format[0] && strcmp(source.format, output.format) == 0 &&
                   source.layout[0] && strcmp(source.layout, output.layout) == 0;
    _signalChanged((CoyotlMusicSignal){source.rate, source.channels, output.rate, output.channels,
                                      exclusive, matches, _route == MusicRouteDefaultFallback, false},
                   _capturesPCM ? nil : deviceString(device, kAudioDevicePropertyDeviceUID),
                   _capturesPCM ? nil : deviceString(device, kAudioObjectPropertyName));
}

- (void)applyAudioRoute:(MusicRoute)route {
    _route = route;
    const char *driver = route == MusicRouteExclusive ? "coreaudio_exclusive" : "coreaudio";
    NSString *device = route != MusicRouteDefaultFallback && _deviceUID.length
        ? [NSString stringWithFormat:@"%s/%@", driver, _deviceUID] : @"auto";
    mpv_set_property_string(_player, "audio-device", device.UTF8String);
    mpv_set_property_string(_player, "ao", driver);
    _signalNeedsUpdate = YES;
}

- (void)refreshAudioRoute {
    [self selectDevice:_deviceUID bitPerfect:_bitPerfect];
}

- (void)selectDevice:(NSString *)uid bitPerfect:(BOOL)bitPerfect {
    if (!_player || _capturesPCM) return;
    AudioDeviceID preferred = uid.length ? audioDeviceForUID(uid) : kAudioObjectUnknown;
    AudioDeviceID systemDefault = defaultAudioDevice();
    if (_bitPerfect == bitPerfect && [_deviceUID isEqualToString:uid] && _preferredDevice == preferred &&
        (_defaultDevice == systemDefault || (preferred != kAudioObjectUnknown && _route != MusicRouteDefaultFallback))) return;
    _deviceUID = [uid copy];
    _bitPerfect = bitPerfect;
    _preferredDevice = preferred;
    _defaultDevice = systemDefault;
    MusicRoute route = uid.length && preferred == kAudioObjectUnknown
        ? MusicRouteDefaultFallback : (bitPerfect ? MusicRouteExclusive : MusicRouteShared);
    [self applyAudioRoute:route];
}

- (void)setPlaybackPaused:(BOOL)paused {
    if (!_player) return;
    int flag = paused;
    mpv_set_property_async(_player, 0, "pause", MPV_FORMAT_FLAG, &flag);
}

- (void)setPlaybackRate:(double)rate {
    if (_player) mpv_set_property_async(_player, 0, "speed", MPV_FORMAT_DOUBLE, &rate);
}

- (void)setVolumePercent:(double)volume {
    if (_player) mpv_set_property_async(_player, 0, "volume", MPV_FORMAT_DOUBLE, &volume);
}

- (void)configureBitPerfect:(BOOL)bitPerfect replayGain:(NSString *)replayGain
                      rate:(double)rate volume:(double)volume deviceUID:(NSString *)deviceUID {
    if (!_player) return;
    double effectiveRate = bitPerfect ? 1.0 : rate;
    mpv_set_property(_player, "speed", MPV_FORMAT_DOUBLE, &effectiveRate);
    setMusicProcessing(_player, bitPerfect, replayGain.UTF8String);
    if (!bitPerfect) mpv_set_property(_player, "volume", MPV_FORMAT_DOUBLE, &volume);
    [self selectDevice:deviceUID bitPerfect:bitPerfect];
}

- (void)seekToSeconds:(double)position {
    if (!_player || !isfinite(position)) return;
    char seconds[64];
    snprintf(seconds, sizeof seconds, "%.3f", position);
    const char *args[] = {"seek", seconds, "absolute+exact", NULL};
    mpv_command_async(_player, 0, args);
}

- (void)stop {
    [_timer invalidate];
    _timer = nil;
    mpv_handle *player = _player;
    _player = NULL;
    if (player) mpv_terminate_destroy(player);
}

- (void)dealloc {
    [_timer invalidate];
    if (_player) mpv_terminate_destroy(_player);
}
@end
