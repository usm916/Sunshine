/**
 * @file src/platform/macos/display_helpers.mm
 * @brief Definitions for display geometry and pixel buffer helpers shared by the macOS capture backends.
 */
// standard includes
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <vector>

// local includes
#include "src/logging.h"
#include "src/platform/macos/display_helpers.h"

namespace platf::display_helpers {
  using namespace std::literals;

  namespace {
    /**
     * @brief Fill one plane of a locked pixel buffer.
     *
     * @param base Base address of the plane.
     * @param bytes Size of the plane in bytes, including row padding.
     * @param format Pixel format of the buffer.
     * @param plane Plane index; 0 is luma, 1 is interleaved chroma.
     */
    void fill_plane_black(void *base, std::size_t bytes, OSType format, std::size_t plane) {
      if (format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) {
        std::memset(base, plane == 0 ? 16 : 128, bytes);
      } else if (format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) {
        // x420 stores each 10-bit sample in the high bits of a 16-bit word.
        const auto value = static_cast<std::uint16_t>((plane == 0 ? 64 : 512) << 6);
        std::fill_n(static_cast<std::uint16_t *>(base), bytes / sizeof(std::uint16_t), value);
      } else {
        std::memset(base, 0, bytes);
      }
    }
  }  // namespace

  void fill_black(CVPixelBufferRef pixel_buffer) {
    CVPixelBufferLockBaseAddress(pixel_buffer, 0);

    const auto format = CVPixelBufferGetPixelFormatType(pixel_buffer);
    if (CVPixelBufferIsPlanar(pixel_buffer)) {
      for (std::size_t plane = 0; plane < CVPixelBufferGetPlaneCount(pixel_buffer); ++plane) {
        fill_plane_black(
          CVPixelBufferGetBaseAddressOfPlane(pixel_buffer, plane),
          CVPixelBufferGetBytesPerRowOfPlane(pixel_buffer, plane) * CVPixelBufferGetHeightOfPlane(pixel_buffer, plane),
          format,
          plane
        );
      }
    } else {
      fill_plane_black(
        CVPixelBufferGetBaseAddress(pixel_buffer),
        CVPixelBufferGetBytesPerRow(pixel_buffer) * CVPixelBufferGetHeight(pixel_buffer),
        format,
        0
      );
    }

    CVPixelBufferUnlockBaseAddress(pixel_buffer, 0);
  }

  bool copy_viewport(CVPixelBufferRef source, CVPixelBufferRef destination, const video::viewport::frame_t &frame) {
    if (!source || !destination || source == destination) {
      return false;
    }
    const auto format = CVPixelBufferGetPixelFormatType(source);
    const bool ten_bit = format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange;
    if ((!ten_bit && format != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) || CVPixelBufferGetPixelFormatType(destination) != format || !frame.active || frame.x < 0 || frame.y < 0 || frame.width <= 0 || frame.height <= 0 || frame.source_width < frame.width || frame.source_height < frame.height || frame.x > frame.source_width - frame.width || frame.y > frame.source_height - frame.height || frame.width > frame.output_width || frame.height > frame.output_height || CVPixelBufferGetWidth(source) != static_cast<std::size_t>(frame.source_width) || CVPixelBufferGetHeight(source) != static_cast<std::size_t>(frame.source_height) || CVPixelBufferGetWidth(destination) != static_cast<std::size_t>(frame.output_width) || CVPixelBufferGetHeight(destination) != static_cast<std::size_t>(frame.output_height)) {
      return false;
    }
    if (CVPixelBufferLockBaseAddress(destination, 0) != kCVReturnSuccess) {
      return false;
    }

    const int pad_x = (frame.output_width - frame.width) / 2;
    const int pad_y = (frame.output_height - frame.height) / 2;
    const bool padded = frame.width != frame.output_width || frame.height != frame.output_height;
    for (std::size_t plane = 0; plane < 2; ++plane) {
      // A chroma pixel is an interleaved Cb/Cr pair covering a 2x2 luma block.
      const int subsampling = plane == 0 ? 1 : 2;
      const std::size_t sample_bytes = subsampling * (ten_bit ? 2 : 1);
      const std::size_t row_bytes = ((frame.width + subsampling - 1) / subsampling) * sample_bytes;
      const int row_count = (frame.height + subsampling - 1) / subsampling;
      const auto source_stride = CVPixelBufferGetBytesPerRowOfPlane(source, plane);
      const auto destination_stride = CVPixelBufferGetBytesPerRowOfPlane(destination, plane);
      const auto *source_base = static_cast<const std::uint8_t *>(CVPixelBufferGetBaseAddressOfPlane(source, plane));
      auto *destination_base = static_cast<std::uint8_t *>(CVPixelBufferGetBaseAddressOfPlane(destination, plane));
      if (!source_base || !destination_base) {
        CVPixelBufferUnlockBaseAddress(destination, 0);
        return false;
      }
      if (padded) {
        fill_plane_black(destination_base, destination_stride * CVPixelBufferGetHeightOfPlane(destination, plane), format, plane);
      }
      const auto *source_row = source_base + (frame.y / subsampling) * source_stride + (frame.x / subsampling) * sample_bytes;
      auto *destination_row = destination_base + (pad_y / subsampling) * destination_stride + (pad_x / subsampling) * sample_bytes;
      for (int row = 0; row < row_count; ++row) {
        std::memcpy(destination_row + row * destination_stride, source_row + row * source_stride, row_bytes);
      }
    }
    CVPixelBufferUnlockBaseAddress(destination, 0);

    CVBufferRemoveAllAttachments(destination);
    CVBufferPropagateAttachments(source, destination);
    CVBufferRemoveAttachment(destination, kCVImageBufferCleanApertureKey);
    CVBufferRemoveAttachment(destination, kCVImageBufferPreferredCleanApertureKey);
    CVBufferRemoveAttachment(destination, kCVImageBufferDisplayDimensionsKey);
    return true;
  }

  std::pair<int, int> logical_capture_size(std::pair<int, int> native_size, std::pair<int, int> logical_size) {
    const auto [width, height] = logical_size;
    if (native_size == logical_size || width < 2 || height < 2 || width > native_size.first || height > native_size.second) {
      return native_size;
    }
    return {width - width % 2, height - height % 2};
  }

  std::optional<std::pair<int, int>> cursor_anchor(CGRect bounds, CGPoint cursor, int width, int height) {
    if (width <= 0 || height <= 0 || CGRectIsEmpty(bounds) || !CGRectContainsPoint(bounds, cursor)) {
      return std::nullopt;
    }
    return std::pair {
      std::clamp(static_cast<int>((cursor.x - bounds.origin.x) * width / bounds.size.width), 0, width - 1),
      std::clamp(static_cast<int>((cursor.y - bounds.origin.y) * height / bounds.size.height), 0, height - 1),
    };
  }

  CGRect active_desktop_bounds(CGDirectDisplayID fallback_display) {
    std::uint32_t display_count {};
    if (CGGetActiveDisplayList(0, nullptr, &display_count) != kCGErrorSuccess || display_count == 0) {
      return CGDisplayBounds(fallback_display);
    }

    std::vector<CGDirectDisplayID> displays(display_count);
    if (CGGetActiveDisplayList(display_count, displays.data(), &display_count) != kCGErrorSuccess || display_count == 0) {
      return CGDisplayBounds(fallback_display);
    }

    auto bounds = CGDisplayBounds(displays.front());
    for (std::uint32_t index = 1; index < display_count; ++index) {
      bounds = CGRectUnion(bounds, CGDisplayBounds(displays[index]));
    }
    return bounds;
  }

  void apply_display_geometry(display_t &display, CGRect selected_display_bounds, CGRect desktop_bounds) {
    display.offset_x = static_cast<int>(selected_display_bounds.origin.x);
    display.offset_y = static_cast<int>(selected_display_bounds.origin.y);
    display.logical_width = static_cast<int>(selected_display_bounds.size.width);
    display.logical_height = static_cast<int>(selected_display_bounds.size.height);
    display.env_offset_x = static_cast<int>(desktop_bounds.origin.x);
    display.env_offset_y = static_cast<int>(desktop_bounds.origin.y);
    display.env_logical_width = static_cast<int>(desktop_bounds.size.width);
    display.env_logical_height = static_cast<int>(desktop_bounds.size.height);
    display.env_width = display.env_logical_width;
    display.env_height = display.env_logical_height;
  }

  void init_display_geometry(display_t &display, CGDirectDisplayID display_id) {
    apply_display_geometry(display, CGDisplayBounds(display_id), active_desktop_bounds(display_id));

    BOOST_LOG(debug) << "Selected display bounds: "sv << display.offset_x << 'x' << display.offset_y << ' '
                     << display.logical_width << 'x' << display.logical_height;
    BOOST_LOG(debug) << "Active desktop bounds: "sv << display.env_offset_x << 'x' << display.env_offset_y << ' '
                     << display.env_logical_width << 'x' << display.env_logical_height;
  }
}  // namespace platf::display_helpers
