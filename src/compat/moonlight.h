/**
 * @file src/compat/moonlight.h
 * @brief Import Moonlight's internal C declarations with C++ atomic support.
 */
#pragma once

// standard includes
// C++23's compatibility header defines atomic types using C++ templates. Load it before the C linkage block.
#include "viewport_pointer.h"

#include <stdatomic.h>

// lib includes
extern "C" {
#include <moonlight-common-c/src/Limelight-internal.h>
}

/**
 * @brief Layout of an authenticated monitor-local pointer input packet.
 */
struct ss_viewport_pointer_packet_t {
  NV_INPUT_HEADER header;  ///< Standard big-endian size and little-endian type.
  uint8_t position[8];  ///< Big-endian display generation (32 bits) followed by X and Y (16 bits each).
};

static_assert(sizeof(ss_viewport_pointer_packet_t) == 16);
