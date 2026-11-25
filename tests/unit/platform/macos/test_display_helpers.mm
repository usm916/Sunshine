/**
 * @file tests/unit/platform/macos/test_display_helpers.mm
 * @brief Unit tests for src/platform/macos/display_helpers.*.
 */
// Only compile these tests on macOS
#ifdef __APPLE__
  // test includes
  #include "../../../tests_common.h"

  // standard includes
  #include <algorithm>
  #include <cstdint>
  #include <cstring>
  #include <memory>
  #include <type_traits>

  // platform includes
  #import <CoreGraphics/CoreGraphics.h>
  #import <CoreVideo/CoreVideo.h>
  #import <VideoToolbox/VideoToolbox.h>

  // local includes
  #include <src/platform/macos/display_helpers.h>

namespace {
  /**
   * @brief Minimal display used to observe the geometry helpers.
   */
  struct test_display_t: platf::display_t {
    platf::capture_e capture(const push_captured_image_cb_t &, const pull_free_image_cb_t &, bool *) override {
      return platf::capture_e::ok;
    }

    std::shared_ptr<platf::img_t> alloc_img() override {
      return nullptr;
    }

    int dummy_img(platf::img_t *) override {
      return 0;
    }
  };

  /**
   * @brief Create an IOSurface-backed pixel buffer.
   *
   * @param format Pixel format of the buffer.
   * @param width Width in pixels.
   * @param height Height in pixels.
   * @return Retained pixel buffer, or nullptr on failure.
   */
  CVPixelBufferRef make_pixel_buffer(OSType format, int width = 64, int height = 32) {
    NSDictionary *attrs = @{
      (NSString *) kCVPixelBufferIOSurfacePropertiesKey: @ {},
    };
    CVPixelBufferRef pixel_buffer = nullptr;
    CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, (__bridge CFDictionaryRef) attrs, &pixel_buffer);
    return pixel_buffer;
  }

  /**
   * @brief Check that every visible sample of a plane holds the expected value.
   *
   * @tparam T Sample storage type.
   * @param pixel_buffer Locked pixel buffer.
   * @param plane Plane index.
   * @param expected Expected sample value.
   * @return `true` when every sample matches.
   */
  template<class T>
  bool plane_is(CVPixelBufferRef pixel_buffer, std::size_t plane, T expected) {
    const auto *base = static_cast<const std::uint8_t *>(CVPixelBufferGetBaseAddressOfPlane(pixel_buffer, plane));
    const auto bytes_per_row = CVPixelBufferGetBytesPerRowOfPlane(pixel_buffer, plane);
    // Chroma planes interleave Cb and Cr, so a row holds two samples per chroma pixel.
    const auto samples_per_row = CVPixelBufferGetWidthOfPlane(pixel_buffer, plane) * (plane == 0 ? 1 : 2);
    for (std::size_t y = 0; y < CVPixelBufferGetHeightOfPlane(pixel_buffer, plane); ++y) {
      const auto *row = reinterpret_cast<const T *>(base + y * bytes_per_row);
      for (std::size_t x = 0; x < samples_per_row; ++x) {
        if (row[x] != expected) {
          return false;
        }
      }
    }
    return true;
  }

  /**
   * @brief Convert a pixel buffer to BGRA and read back its first pixel.
   *
   * @param source Pixel buffer to convert.
   * @param bgra Receives the blue, green, red and alpha components.
   * @return `true` when the conversion succeeded.
   */
  bool first_pixel_as_bgra(CVPixelBufferRef source, std::uint8_t (&bgra)[4]) {
    VTPixelTransferSessionRef session = nullptr;
    if (VTPixelTransferSessionCreate(kCFAllocatorDefault, &session) != noErr) {
      return false;
    }

    CVPixelBufferRef destination = make_pixel_buffer(kCVPixelFormatType_32BGRA);
    const bool ok = destination && VTPixelTransferSessionTransferImage(session, source, destination) == noErr;
    if (ok) {
      CVPixelBufferLockBaseAddress(destination, kCVPixelBufferLock_ReadOnly);
      const auto *pixel = static_cast<const std::uint8_t *>(CVPixelBufferGetBaseAddress(destination));
      std::copy_n(pixel, 4, bgra);
      CVPixelBufferUnlockBaseAddress(destination, kCVPixelBufferLock_ReadOnly);
    }

    if (destination) {
      CVPixelBufferRelease(destination);
    }
    VTPixelTransferSessionInvalidate(session);
    CFRelease(session);
    return ok;
  }

  /**
   * @brief Fill a buffer of the given format with black and check it converts to RGB black.
   *
   * @param format Pixel format under test.
   */
  void expect_converts_to_black(OSType format) {
    CVPixelBufferRef pixel_buffer = make_pixel_buffer(format);
    ASSERT_NE(pixel_buffer, nullptr);
    platf::display_helpers::fill_black(pixel_buffer);

    std::uint8_t bgra[4] {};
    ASSERT_TRUE(first_pixel_as_bgra(pixel_buffer, bgra));
    EXPECT_LE(bgra[0], 1);
    EXPECT_LE(bgra[1], 1);
    EXPECT_LE(bgra[2], 1);

    CVPixelBufferRelease(pixel_buffer);
  }

  /**
   * @brief Compare both cropped planes to a position-coded source, including padding and stride.
   * @tparam T Pixel component storage type.
   * @param format Bi-planar pixel format.
   * @param black_luma Black component in the format's range.
   * @param neutral_chroma Neutral component in the format's range.
   */
  template<class T>
  void expect_native_viewport(OSType format, T black_luma, T neutral_chroma) {
    util::safe_ptr<std::remove_pointer_t<CVPixelBufferRef>, CVPixelBufferRelease> source {make_pixel_buffer(format, 12, 8)};
    util::safe_ptr<std::remove_pointer_t<CVPixelBufferRef>, CVPixelBufferRelease> output {make_pixel_buffer(format, 6, 12)};
    ASSERT_TRUE(source);
    ASSERT_TRUE(output);
    ASSERT_EQ(CVPixelBufferLockBaseAddress(source.get(), 0), kCVReturnSuccess);
    const auto sample = [](int row, int component) {
      return static_cast<T>((30 + row * 12 + component) << (sizeof(T) == 2 ? 6 : 0));
    };
    for (std::size_t plane = 0; plane < 2; ++plane) {
      auto *base = static_cast<std::uint8_t *>(CVPixelBufferGetBaseAddressOfPlane(source.get(), plane));
      const auto stride = CVPixelBufferGetBytesPerRowOfPlane(source.get(), plane);
      for (int row = 0; row < (plane == 0 ? 8 : 4); ++row) {
        auto *components = reinterpret_cast<T *>(base + row * stride);
        for (int x = 0; x < 12; ++x) {
          components[x] = sample(row, x);
        }
      }
    }
    CVPixelBufferUnlockBaseAddress(source.get(), 0);
    CVBufferSetAttachment(source.get(), kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(source.get(), kCVImageBufferCleanApertureKey, kCFBooleanTrue, kCVAttachmentMode_ShouldPropagate);
    ASSERT_EQ(CVPixelBufferLockBaseAddress(source.get(), kCVPixelBufferLock_ReadOnly), kCVReturnSuccess);
    const video::viewport::frame_t viewport {3, 0, 6, 8, 12, 8, 6, 12, true};
    const bool copied = platf::display_helpers::copy_viewport(source.get(), output.get(), viewport);
    CVPixelBufferUnlockBaseAddress(source.get(), kCVPixelBufferLock_ReadOnly);
    ASSERT_TRUE(copied);
    ASSERT_EQ(CVPixelBufferLockBaseAddress(output.get(), kCVPixelBufferLock_ReadOnly), kCVReturnSuccess);
    for (std::size_t plane = 0; plane < 2; ++plane) {
      const auto *base = static_cast<const std::uint8_t *>(CVPixelBufferGetBaseAddressOfPlane(output.get(), plane));
      const auto stride = CVPixelBufferGetBytesPerRowOfPlane(output.get(), plane);
      const int padding = plane == 0 ? 2 : 1;
      const int source_start = plane == 0 ? 3 : 2;
      const int height = plane == 0 ? 12 : 6;
      for (int row = 0; row < height; ++row) {
        const auto *components = reinterpret_cast<const T *>(base + row * stride);
        for (int x = 0; x < 6; ++x) {
          const auto expected = row < padding || row >= height - padding ? (plane == 0 ? black_luma : neutral_chroma) : sample(row - padding, x + source_start);
          EXPECT_EQ(components[x], expected) << "Plane " << plane << ", row " << row << ", component " << x;
        }
      }
    }
    CVPixelBufferUnlockBaseAddress(output.get(), kCVPixelBufferLock_ReadOnly);
    util::safe_ptr_v2<const void, void, CFRelease> primaries {CVBufferCopyAttachment(output.get(), kCVImageBufferColorPrimariesKey, nullptr)};
    ASSERT_TRUE(primaries);
    EXPECT_TRUE(CFEqual(primaries.get(), kCVImageBufferColorPrimaries_ITU_R_709_2));
    EXPECT_FALSE(CVBufferHasAttachment(output.get(), kCVImageBufferCleanApertureKey));
  }
}  // namespace

TEST(DisplayHelpers, CopiesNativeNv12PixelsAndPadsShortAxis) {
  expect_native_viewport<std::uint8_t>(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, 16, 128);
}

TEST(DisplayHelpers, CopiesNativeP010PixelsAndPadsShortAxis) {
  expect_native_viewport<std::uint16_t>(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, 64 << 6, 512 << 6);
}

TEST(DisplayHelpers, RejectsMismatchedViewportBuffers) {
  util::safe_ptr<std::remove_pointer_t<CVPixelBufferRef>, CVPixelBufferRelease> source {make_pixel_buffer(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, 12, 8)};
  util::safe_ptr<std::remove_pointer_t<CVPixelBufferRef>, CVPixelBufferRelease> output {make_pixel_buffer(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, 6, 8)};
  util::safe_ptr<std::remove_pointer_t<CVPixelBufferRef>, CVPixelBufferRelease> other_format {make_pixel_buffer(kCVPixelFormatType_32BGRA, 6, 8)};
  ASSERT_TRUE(source && output && other_format);
  video::viewport::frame_t viewport {1, 0, 6, 8, 12, 8, 6, 8, true};
  EXPECT_FALSE(platf::display_helpers::copy_viewport(source.get(), nullptr, viewport));
  EXPECT_FALSE(platf::display_helpers::copy_viewport(source.get(), source.get(), viewport));
  EXPECT_FALSE(platf::display_helpers::copy_viewport(source.get(), other_format.get(), viewport));
  viewport.x = 7;
  EXPECT_FALSE(platf::display_helpers::copy_viewport(source.get(), output.get(), viewport));
}

TEST(DisplayHelpers, LogicalCaptureAvoidsCroppingWhenTheRequestedFrameFits) {
  const auto capture = platf::display_helpers::logical_capture_size({5120, 2880}, {2560, 1440});
  EXPECT_EQ(capture, (std::pair {2560, 1440}));
  EXPECT_TRUE(video::viewport::track({}, {true}, 5120, 2880, 2560, 1440, {}).active);
  EXPECT_FALSE(video::viewport::track({}, {true}, capture.first, capture.second, 2560, 1440, {}).active);
  const auto portrait = video::viewport::track({}, {true}, capture.first, capture.second, 1512, 1594, {});
  EXPECT_TRUE(portrait.active);
  EXPECT_EQ(portrait.width, 1512);
  EXPECT_EQ(portrait.height, 1440);
  EXPECT_EQ(portrait.y, 0);
}

TEST(DisplayHelpers, LogicalCaptureAlignsReducedBuffersAndPreservesNativeFallbacks) {
  using platf::display_helpers::logical_capture_size;
  EXPECT_EQ(logical_capture_size({3456, 2234}, {1728, 1117}), (std::pair {1728, 1116}));
  EXPECT_EQ(logical_capture_size({1920, 1080}, {1920, 1080}), (std::pair {1920, 1080}));
  EXPECT_EQ(logical_capture_size({1920, 1080}, {0, 0}), (std::pair {1920, 1080}));
  EXPECT_EQ(logical_capture_size({1920, 1080}, {2560, 1440}), (std::pair {1920, 1080}));
}

TEST(DisplayHelpers, MapsCursorToRetinaCapturePixelsOnOffsetDisplay) {
  const auto display = CGRectMake(-1600, 100, 1600, 900);
  using platf::display_helpers::cursor_anchor;
  EXPECT_EQ(cursor_anchor(display, CGPointMake(-1500, 200), 3200, 1800), (std::pair {200, 200}));
  EXPECT_EQ(cursor_anchor(display, CGPointMake(-1500, 200), 3200, 1350), (std::pair {200, 150}));
  EXPECT_FALSE(cursor_anchor(display, CGPointMake(1, 200), 3200, 1800));
  EXPECT_FALSE(cursor_anchor(display, CGPointMake(-1500, 200), 3200, 0));
}

TEST(DisplayHelpers, FillBlack8BitVideoRangeUsesLegalBlackAndNeutralChroma) {
  CVPixelBufferRef pixel_buffer = make_pixel_buffer(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
  ASSERT_NE(pixel_buffer, nullptr);
  platf::display_helpers::fill_black(pixel_buffer);

  CVPixelBufferLockBaseAddress(pixel_buffer, kCVPixelBufferLock_ReadOnly);
  EXPECT_TRUE(plane_is<std::uint8_t>(pixel_buffer, 0, 16));
  EXPECT_TRUE(plane_is<std::uint8_t>(pixel_buffer, 1, 128));
  CVPixelBufferUnlockBaseAddress(pixel_buffer, kCVPixelBufferLock_ReadOnly);

  CVPixelBufferRelease(pixel_buffer);
}

TEST(DisplayHelpers, FillBlack10BitVideoRangeUsesLegalBlackAndNeutralChroma) {
  CVPixelBufferRef pixel_buffer = make_pixel_buffer(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange);
  ASSERT_NE(pixel_buffer, nullptr);
  platf::display_helpers::fill_black(pixel_buffer);

  CVPixelBufferLockBaseAddress(pixel_buffer, kCVPixelBufferLock_ReadOnly);
  EXPECT_TRUE(plane_is<std::uint16_t>(pixel_buffer, 0, 64 << 6));
  EXPECT_TRUE(plane_is<std::uint16_t>(pixel_buffer, 1, 512 << 6));
  CVPixelBufferUnlockBaseAddress(pixel_buffer, kCVPixelBufferLock_ReadOnly);

  CVPixelBufferRelease(pixel_buffer);
}

TEST(DisplayHelpers, FillBlackZeroFillsPackedFormats) {
  CVPixelBufferRef pixel_buffer = make_pixel_buffer(kCVPixelFormatType_32BGRA);
  ASSERT_NE(pixel_buffer, nullptr);

  CVPixelBufferLockBaseAddress(pixel_buffer, 0);
  std::memset(CVPixelBufferGetBaseAddress(pixel_buffer), 0xff, CVPixelBufferGetDataSize(pixel_buffer));
  CVPixelBufferUnlockBaseAddress(pixel_buffer, 0);

  platf::display_helpers::fill_black(pixel_buffer);

  CVPixelBufferLockBaseAddress(pixel_buffer, kCVPixelBufferLock_ReadOnly);
  const auto *base = static_cast<const std::uint8_t *>(CVPixelBufferGetBaseAddress(pixel_buffer));
  const auto bytes = CVPixelBufferGetBytesPerRow(pixel_buffer) * CVPixelBufferGetHeight(pixel_buffer);
  EXPECT_TRUE(std::all_of(base, base + bytes, [](std::uint8_t value) {
    return value == 0;
  }));
  CVPixelBufferUnlockBaseAddress(pixel_buffer, kCVPixelBufferLock_ReadOnly);

  CVPixelBufferRelease(pixel_buffer);
}

TEST(DisplayHelpers, FilledBuffersConvertToRgbBlack) {
  expect_converts_to_black(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
  expect_converts_to_black(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange);
}

TEST(DisplayHelpers, ScaledDisplayKeepsPhysicalSizeAndUsesLogicalBounds) {
  test_display_t display;
  display.width = 3024;
  display.height = 1964;

  platf::display_helpers::apply_display_geometry(display, CGRectMake(0, 0, 1512, 982), CGRectMake(0, 0, 1512, 982));

  EXPECT_EQ(display.width, 3024);
  EXPECT_EQ(display.height, 1964);
  EXPECT_EQ(display.offset_x, 0);
  EXPECT_EQ(display.offset_y, 0);
  EXPECT_EQ(display.logical_width, 1512);
  EXPECT_EQ(display.logical_height, 982);
  EXPECT_EQ(display.env_logical_width, 1512);
  EXPECT_EQ(display.env_logical_height, 982);
  EXPECT_EQ(display.env_width, 1512);
  EXPECT_EQ(display.env_height, 982);
}

TEST(DisplayHelpers, SecondaryDisplayUsesItsOriginWithinTheDesktop) {
  test_display_t display;

  // A 1920x1080 display placed left of and slightly below a 1512x982 main display.
  const auto selected = CGRectMake(-1920, 120, 1920, 1080);
  const auto desktop = CGRectUnion(selected, CGRectMake(0, 0, 1512, 982));
  platf::display_helpers::apply_display_geometry(display, selected, desktop);

  EXPECT_EQ(display.offset_x, -1920);
  EXPECT_EQ(display.offset_y, 120);
  EXPECT_EQ(display.logical_width, 1920);
  EXPECT_EQ(display.logical_height, 1080);
  EXPECT_EQ(display.env_offset_x, -1920);
  EXPECT_EQ(display.env_offset_y, 0);
  EXPECT_EQ(display.env_logical_width, 3432);
  EXPECT_EQ(display.env_logical_height, 1200);
  EXPECT_EQ(display.env_width, 3432);
  EXPECT_EQ(display.env_height, 1200);
}

TEST(DisplayHelpers, InitDisplayGeometryMatchesCoreGraphics) {
  const auto display_id = CGMainDisplayID();
  const auto selected = CGDisplayBounds(display_id);
  const auto desktop = platf::display_helpers::active_desktop_bounds(display_id);

  // The desktop always contains the selected display (headless runners may report no displays).
  if (!CGRectIsEmpty(selected)) {
    EXPECT_TRUE(CGRectContainsRect(desktop, selected));
  }

  test_display_t display;
  platf::display_helpers::init_display_geometry(display, display_id);

  EXPECT_EQ(display.offset_x, static_cast<int>(selected.origin.x));
  EXPECT_EQ(display.offset_y, static_cast<int>(selected.origin.y));
  EXPECT_EQ(display.logical_width, static_cast<int>(selected.size.width));
  EXPECT_EQ(display.logical_height, static_cast<int>(selected.size.height));
  EXPECT_EQ(display.env_offset_x, static_cast<int>(desktop.origin.x));
  EXPECT_EQ(display.env_offset_y, static_cast<int>(desktop.origin.y));
  EXPECT_EQ(display.env_logical_width, static_cast<int>(desktop.size.width));
  EXPECT_EQ(display.env_logical_height, static_cast<int>(desktop.size.height));
}
#endif
