/**
 * @file
 * @brief Sunshine Custom viewport pointer protocol v1, shared with Moonlight.
 */
#pragma once

#include <stdbool.h>
#include <stdint.h>

#define SS_VIEWPORT_HOST_ATTRIBUTE "x-ss-video.viewportPointer"  ///< DESCRIBE support attribute.
#define SS_VIEWPORT_CLIENT_ATTRIBUTE "x-ml-video.viewportPointer"  ///< ANNOUNCE opt-in attribute.
#define SS_VIEWPORT_HEADER_TYPE 0x02  ///< Extended short video frame marker.
#define SS_VIEWPORT_WIRE_SIZE 20  ///< Extension size after the standard eight-byte header.
#define SS_VIEWPORT_POINTER_MAGIC 0x55000009  ///< Encrypted monitor-local pointer input.
#define SS_VIEWPORT_CURSOR_UNKNOWN UINT16_MAX  ///< No host pointer sample inside the monitor.

/**
 * @brief Geometry and optional pointer sample for one encoded video frame.
 * @details Wire order is the order below, little-endian, with no inter-field padding.
 */
typedef struct _SS_VIEWPORT_FRAME {
  uint32_t displayId;  ///< Nonzero session-scoped display generation.
  uint16_t sourceWidth;  ///< Full monitor width in physical pixels.
  uint16_t sourceHeight;  ///< Full monitor height in physical pixels.
  uint16_t x;  ///< Crop's left edge.
  uint16_t y;  ///< Crop's top edge.
  uint16_t width;  ///< Visible crop width.
  uint16_t height;  ///< Visible crop height.
  uint16_t cursorX;  ///< Host pointer X or SS_VIEWPORT_CURSOR_UNKNOWN.
  uint16_t cursorY;  ///< Host pointer Y or SS_VIEWPORT_CURSOR_UNKNOWN.
} SS_VIEWPORT_FRAME;

/**
 * @brief Read an unaligned little-endian uint16.
 * @param bytes Field bytes.
 * @return Decoded field.
 */
static inline uint16_t SsViewportGet16(const uint8_t *bytes) {
  return (uint16_t) (bytes[0] | ((uint16_t) bytes[1] << 8));
}

/**
 * @brief Write an unaligned little-endian uint16.
 * @param bytes Field destination.
 * @param value Value to encode.
 */
static inline void SsViewportPut16(uint8_t *bytes, uint16_t value) {
  bytes[0] = (uint8_t) value;
  bytes[1] = (uint8_t) (value >> 8);
}

/**
 * @brief Verify a crop fits the monitor and the negotiated video dimensions.
 * @param frame Crop geometry.
 * @param outputWidth Encoded width.
 * @param outputHeight Encoded height.
 * @return True when the frame carries a valid active crop.
 */
static inline bool SsViewportFrameValid(const SS_VIEWPORT_FRAME *frame, int outputWidth, int outputHeight) {
  return frame->displayId != 0 && frame->width > 0 && frame->height > 0 &&
         frame->x + frame->width <= frame->sourceWidth && frame->y + frame->height <= frame->sourceHeight &&
         frame->width <= outputWidth && frame->height <= outputHeight &&
         (frame->sourceWidth > outputWidth || frame->sourceHeight > outputHeight);
}

/**
 * @brief Encode the crop extension for the current video frame.
 * @param bytes Destination of SS_VIEWPORT_WIRE_SIZE bytes.
 * @param frame Crop geometry.
 */
static inline void SsViewportEncode(uint8_t *bytes, const SS_VIEWPORT_FRAME *frame) {
  SsViewportPut16(bytes, (uint16_t) frame->displayId);
  SsViewportPut16(bytes + 2, (uint16_t) (frame->displayId >> 16));
  SsViewportPut16(bytes + 4, frame->sourceWidth);
  SsViewportPut16(bytes + 6, frame->sourceHeight);
  SsViewportPut16(bytes + 8, frame->x);
  SsViewportPut16(bytes + 10, frame->y);
  SsViewportPut16(bytes + 12, frame->width);
  SsViewportPut16(bytes + 14, frame->height);
  SsViewportPut16(bytes + 16, frame->cursorX);
  SsViewportPut16(bytes + 18, frame->cursorY);
}

/**
 * @brief Decode the crop extension for the current video frame.
 * @param bytes Source of SS_VIEWPORT_WIRE_SIZE bytes.
 * @return Decoded geometry, ready for validation.
 */
static inline SS_VIEWPORT_FRAME SsViewportDecode(const uint8_t *bytes) {
  const SS_VIEWPORT_FRAME frame = {
    SsViewportGet16(bytes) | ((uint32_t) SsViewportGet16(bytes + 2) << 16),
    SsViewportGet16(bytes + 4),
    SsViewportGet16(bytes + 6),
    SsViewportGet16(bytes + 8),
    SsViewportGet16(bytes + 10),
    SsViewportGet16(bytes + 12),
    SsViewportGet16(bytes + 14),
    SsViewportGet16(bytes + 16),
    SsViewportGet16(bytes + 18)
  };
  return frame;
}
