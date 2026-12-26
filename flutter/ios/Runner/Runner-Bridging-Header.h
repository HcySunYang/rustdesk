#import "GeneratedPluginRegistrant.h"

#import "bridge_generated.h"

#include <stdbool.h>
#include <stdint.h>

typedef bool (*VibeIosZeroCopySetFrameFn)(uint64_t handle_id, void *cv_pixel_buffer);
void vibe_ios_register_zerocopy_texture_cb(VibeIosZeroCopySetFrameFn cb);

