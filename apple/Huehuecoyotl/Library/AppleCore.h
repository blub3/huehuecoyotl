#ifndef HUEHUECOYOTL_APPLE_CORE_H
#define HUEHUECOYOTL_APPLE_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#import "../Playback/MKVView.h"
#import "../Playback/MusicOutput.h"

typedef struct CoyotlCore CoyotlCore;
typedef void (*CoyotlEventCallback)(void *context, const uint8_t *bytes, size_t count);
typedef void (*CoyotlReleaseCallback)(void *context);

// The bridge owns context after this call and invokes release when it is done with it.
// Events may arrive from worker threads, and their bytes are borrowed during the callback.
CoyotlCore *coyotl_apple_open(const char *directory, const char *language, void *context,
                             CoyotlEventCallback emit, CoyotlReleaseCallback release);
bool coyotl_apple_request(CoyotlCore *core, const char *request);
bool coyotl_apple_flush(CoyotlCore *core);
void coyotl_apple_close(CoyotlCore *core);

#endif
