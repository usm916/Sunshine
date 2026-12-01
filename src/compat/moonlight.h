/**
 * @file src/compat/moonlight.h
 * @brief Import the pinned Moonlight input definitions and the viewport pointer extension.
 */
#pragma once

#include "viewport_pointer.h"

extern "C" {
#include <moonlight-common-c/src/Input.h>
#include <moonlight-common-c/src/Limelight.h>
}

/**
 * @brief Layout of an authenticated monitor-local pointer input packet.
 */
struct ss_viewport_pointer_packet_t {
  NV_INPUT_HEADER header;  ///< Standard big-endian size and little-endian type.
  uint8_t position[8];  ///< Big-endian display generation (32 bits) followed by X and Y (16 bits each).
};

static_assert(sizeof(ss_viewport_pointer_packet_t) == 16);
