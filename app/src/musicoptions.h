#pragma once
// Options of the audio-only mpv handle that plays music (SPEC 5.7, issue #8). Shared with the
// gapless test, which plays through the same options into mpv's file output.
#include <mpv/client.h>

// Returns how many options mpv rejected.
static inline int setMusicOptions(mpv_handle *mpv)
{
    static const char *const opts[][2] = {
        {"vid", "no"},
        {"vo", "null"},
        {"audio-display", "no"},
        {"idle", "yes"},
        {"keep-open", "no"},
        // The following entry is in mpv's playlist already: same-format tracks play without a gap.
        {"gapless-audio", "weak"},
        {"prefetch-playlist", "yes"},
        // Smaller than for video, so the next track can be fetched while this one plays.
        {"cache", "auto"},
        {"demuxer-max-bytes", "32MiB"},
        {"demuxer-max-back-bytes", "8MiB"},
        {"input-default-bindings", "no"},
        {"input-vo-keyboard", "no"},
        {"audio-client-name", "Huehuecoyotl"},
        {"replaygain", "no"},
    };
    int rejected = 0;
    for (size_t i = 0; i < sizeof opts / sizeof opts[0]; ++i)
        if (mpv_set_option_string(mpv, opts[i][0], opts[i][1]) < 0) ++rejected;
    return rejected;
}

// Keep the music signal unchanged in bit-perfect mode. Otherwise use the selected ReplayGain mode.
static inline void setMusicProcessing(mpv_handle *mpv, bool bitPerfect, const char *replayGain)
{
    if (bitPerfect) {
        mpv_set_property_string(mpv, "af", "");
        mpv_set_property_string(mpv, "replaygain", "no");
        mpv_set_property_string(mpv, "volume", "100");
    } else {
        mpv_set_property_string(mpv, "replaygain", replayGain);
    }
}

// Issue #9: request exclusive access where the audio driver supports it. With gapless-audio=weak,
// mpv reopens the output when the format changes between tracks.
static inline void setBitPerfect(mpv_handle *mpv, bool on, const char *replayGain)
{
    mpv_set_property_string(mpv, "audio-exclusive", on ? "yes" : "no");
    setMusicProcessing(mpv, on, replayGain);
}
