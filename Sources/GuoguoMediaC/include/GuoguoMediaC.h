#ifndef GUOGUO_MEDIA_C_H
#define GUOGUO_MEDIA_C_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    GG_MEDIA_OK = 0,
    GG_MEDIA_FAILED = 1,
    GG_MEDIA_CANCELLED = 2,
    GG_MEDIA_DISK_LIMIT = 3
};

typedef int32_t (*GGMediaIsCancelled)(void *context);

// Synchronous. Paths are local files. The output must not exist. A failed or
// cancelled call removes only the output it created. Pass NULL for unkeyed MP4.
// The optional callback and context are borrowed for the duration of the call.
int32_t guoguo_prepare_mp4(const char *input_path, const char *output_path,
                           const char *key, int64_t max_output_bytes,
                           GGMediaIsCancelled is_cancelled, void *context);

#ifdef __cplusplus
}
#endif
#endif
