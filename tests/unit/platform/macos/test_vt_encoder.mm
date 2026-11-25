/**
 * @file tests/unit/platform/macos/test_vt_encoder.mm
 * @brief Unit tests for src/platform/macos/vt_encoder.*.
 */
// Only compile these tests on macOS
#ifdef __APPLE__
  // test includes
  #include "../../../tests_common.h"

  // standard includes
  #include <cstdint>
  #include <limits>
  #include <memory>
  #include <type_traits>
  #include <vector>

  // lib includes
  #import <CoreMedia/CoreMedia.h>
  #import <VideoToolbox/VideoToolbox.h>

  // local includes
  #include <src/platform/macos/av_img_t.h>
  #include <src/platform/macos/display_helpers.h>
  #include <src/platform/macos/vt_encoder.h>
  #include <src/video.h>

namespace {
  /**
   * @brief Releases a CoreFoundation object owned by a unique pointer.
   */
  struct cf_release_t {
    /**
     * @brief Release the object.
     *
     * @param object CoreFoundation object to release.
     */
    void operator()(CFTypeRef object) const {
      CFRelease(object);
    }
  };

  /**
   * @brief Owning pointer for a CoreFoundation object.
   */
  template<class T>
  using cf_ptr = std::unique_ptr<std::remove_pointer_t<T>, cf_release_t>;

  using bytes_t = std::vector<uint8_t>;

  // Parameter sets of a 64x64 stream produced by the VideoToolbox hardware encoder.
  const bytes_t h264_sps = {0x27, 0x64, 0x00, 0x0b, 0xac, 0x56, 0x2c, 0x30, 0xde, 0x04, 0x18, 0x45};
  const bytes_t h264_pps = {0x28, 0xee, 0x3c, 0xb0};
  const bytes_t hevc_vps = {0x40, 0x01, 0x0c, 0x01, 0xff, 0xff, 0x01, 0x60, 0x00, 0x00, 0x03, 0x00, 0xb0, 0x00, 0x00, 0x03, 0x00, 0x00, 0x03, 0x00, 0x1e, 0x15, 0xc0, 0x90};
  const bytes_t hevc_sps = {0x42, 0x01, 0x01, 0x01, 0x60, 0x00, 0x00, 0x03, 0x00, 0xb0, 0x00, 0x00, 0x03, 0x00, 0x00, 0x03, 0x00, 0x1e, 0xa0, 0x14, 0x20, 0x41, 0xc1, 0x8f, 0x88, 0x15, 0xee, 0x45, 0x95, 0x10};
  const bytes_t hevc_pps = {0x44, 0x01, 0xc0, 0x2c, 0xbc, 0x14, 0xc9};

  const bytes_t h264_idr_slice = {0x65, 0x88, 0x84, 0x00};
  const bytes_t h264_inter_slice = {0x41, 0x9a, 0x02};
  const bytes_t h264_sei = {0x06, 0x05, 0x01, 0x80};
  const bytes_t hevc_idr_slice = {0x26, 0x01, 0xaf, 0x13};

  /**
   * @brief Create an H.264 format description from parameter sets.
   *
   * @param parameter_sets Parameter sets in the order they are stored.
   * @param nal_length_size Size of the AVCC NAL length prefix in bytes.
   * @return Format description.
   */
  cf_ptr<CMFormatDescriptionRef> make_h264_format(const std::vector<bytes_t> &parameter_sets, int nal_length_size = 4) {
    std::vector<const uint8_t *> pointers;
    std::vector<size_t> sizes;
    for (const auto &parameter_set : parameter_sets) {
      pointers.push_back(parameter_set.data());
      sizes.push_back(parameter_set.size());
    }
    CMFormatDescriptionRef format = nullptr;
    EXPECT_EQ(CMVideoFormatDescriptionCreateFromH264ParameterSets(kCFAllocatorDefault, pointers.size(), pointers.data(), sizes.data(), nal_length_size, &format), noErr);
    return cf_ptr<CMFormatDescriptionRef> {format};
  }

  /**
   * @brief Create an HEVC format description from the VPS, SPS and PPS fixtures.
   *
   * @return Format description.
   */
  cf_ptr<CMFormatDescriptionRef> make_hevc_format() {
    const uint8_t *pointers[] = {hevc_vps.data(), hevc_sps.data(), hevc_pps.data()};
    const size_t sizes[] = {hevc_vps.size(), hevc_sps.size(), hevc_pps.size()};
    CMFormatDescriptionRef format = nullptr;
    EXPECT_EQ(CMVideoFormatDescriptionCreateFromHEVCParameterSets(kCFAllocatorDefault, 3, pointers, sizes, 4, nullptr, &format), noErr);
    return cf_ptr<CMFormatDescriptionRef> {format};
  }

  /**
   * @brief Frame NAL units with big-endian length prefixes.
   *
   * @param nals NAL units to frame.
   * @param nal_length_size Size of each length prefix in bytes.
   * @return AVCC payload.
   */
  bytes_t avcc(const std::vector<bytes_t> &nals, int nal_length_size = 4) {
    bytes_t payload;
    for (const auto &nal : nals) {
      for (int shift = (nal_length_size - 1) * 8; shift >= 0; shift -= 8) {
        payload.push_back(static_cast<uint8_t>(nal.size() >> shift));
      }
      payload.insert(payload.end(), nal.begin(), nal.end());
    }
    return payload;
  }

  /**
   * @brief Frame NAL units with Annex-B start codes.
   *
   * @param nals NAL units to frame.
   * @return Annex-B byte stream.
   */
  bytes_t annexb(const std::vector<bytes_t> &nals) {
    bytes_t stream;
    for (const auto &nal : nals) {
      stream.insert(stream.end(), {0, 0, 0, 1});
      stream.insert(stream.end(), nal.begin(), nal.end());
    }
    return stream;
  }

  /**
   * @brief Create a block buffer holding a copy of the given bytes.
   *
   * @param bytes Bytes to copy.
   * @return Block buffer.
   */
  cf_ptr<CMBlockBufferRef> make_block(const bytes_t &bytes) {
    CMBlockBufferRef block = nullptr;
    EXPECT_EQ(CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, nullptr, bytes.size(), kCFAllocatorDefault, nullptr, 0, bytes.size(), 0, &block), kCMBlockBufferNoErr);
    EXPECT_EQ(CMBlockBufferReplaceDataBytes(bytes.data(), block, 0, bytes.size()), kCMBlockBufferNoErr);
    return cf_ptr<CMBlockBufferRef> {block};
  }

  /**
   * @brief Create a single-sample buffer as delivered by a compression session.
   *
   * @param format Format description, or null.
   * @param payload AVCC payload; no data buffer is attached when empty.
   * @param split When nonzero, store the payload in two memory blocks split at this offset.
   * @return Sample buffer.
   */
  cf_ptr<CMSampleBufferRef> make_sample(CMFormatDescriptionRef format, const bytes_t &payload, size_t split = 0) {
    cf_ptr<CMBlockBufferRef> block;
    if (split) {
      CMBlockBufferRef parent = nullptr;
      EXPECT_EQ(CMBlockBufferCreateEmpty(kCFAllocatorDefault, 2, 0, &parent), kCMBlockBufferNoErr);
      block.reset(parent);
      for (const auto &part : {bytes_t(payload.begin(), payload.begin() + split), bytes_t(payload.begin() + split, payload.end())}) {
        auto child = make_block(part);
        EXPECT_EQ(CMBlockBufferAppendBufferReference(parent, child.get(), 0, part.size(), 0), kCMBlockBufferNoErr);
      }
    } else if (!payload.empty()) {
      block = make_block(payload);
    }

    CMSampleBufferRef sample = nullptr;
    const size_t sample_size = payload.size();
    EXPECT_EQ(CMSampleBufferCreateReady(kCFAllocatorDefault, block.get(), format, block ? 1 : 0, 0, nullptr, block ? 1 : 0, block ? &sample_size : nullptr, &sample), noErr);
    return cf_ptr<CMSampleBufferRef> {sample};
  }
}  // namespace

TEST(VTEncoder, H264IdrPrependsParameterSets) {
  auto format = make_h264_format({h264_sps, h264_pps});
  auto sample = make_sample(format.get(), avcc({h264_sei, h264_idr_slice}));

  bytes_t out;
  ASSERT_TRUE(platf::vt::append_annexb(sample.get(), true, out));
  EXPECT_EQ(out, annexb({h264_sps, h264_pps, h264_sei, h264_idr_slice}));
}

TEST(VTEncoder, H264InterFrameOmitsParameterSets) {
  auto format = make_h264_format({h264_sps, h264_pps});
  auto sample = make_sample(format.get(), avcc({h264_inter_slice, h264_inter_slice}));

  bytes_t out;
  ASSERT_TRUE(platf::vt::append_annexb(sample.get(), false, out));
  EXPECT_EQ(out, annexb({h264_inter_slice, h264_inter_slice}));
}

TEST(VTEncoder, HevcIdrPrependsVpsSpsPps) {
  auto format = make_hevc_format();
  auto sample = make_sample(format.get(), avcc({hevc_idr_slice}));

  bytes_t out;
  ASSERT_TRUE(platf::vt::append_annexb(sample.get(), true, out));
  EXPECT_EQ(out, annexb({hevc_vps, hevc_sps, hevc_pps, hevc_idr_slice}));
}

TEST(VTEncoder, HonorsTwoByteNalLengths) {
  auto format = make_h264_format({h264_sps, h264_pps}, 2);
  auto sample = make_sample(format.get(), avcc({h264_sei, h264_inter_slice}, 2));

  bytes_t out;
  ASSERT_TRUE(platf::vt::append_annexb(sample.get(), false, out));
  EXPECT_EQ(out, annexb({h264_sei, h264_inter_slice}));
}

TEST(VTEncoder, ConvertsNoncontiguousBlockBuffers) {
  auto format = make_h264_format({h264_sps, h264_pps});
  const auto payload = avcc({h264_sei, h264_idr_slice});
  // Split inside the second length prefix so neither block holds a whole NAL unit.
  auto sample = make_sample(format.get(), payload, 4 + h264_sei.size() + 2);

  bytes_t out;
  ASSERT_TRUE(platf::vt::append_annexb(sample.get(), true, out));
  EXPECT_EQ(out, annexb({h264_sps, h264_pps, h264_sei, h264_idr_slice}));
}

TEST(VTEncoder, AppendsAfterExistingOutput) {
  auto format = make_h264_format({h264_sps, h264_pps});
  auto sample = make_sample(format.get(), avcc({h264_inter_slice}));

  bytes_t out = {0xaa, 0xbb};
  ASSERT_TRUE(platf::vt::append_annexb(sample.get(), false, out));
  auto expected = annexb({h264_inter_slice});
  expected.insert(expected.begin(), {0xaa, 0xbb});
  EXPECT_EQ(out, expected);
}

TEST(VTEncoder, RejectsTruncatedNal) {
  auto format = make_h264_format({h264_sps, h264_pps});
  // The second length prefix promises three bytes, but only two follow.
  auto payload = avcc({h264_inter_slice});
  payload.insert(payload.end(), {0, 0, 0, 3, 0x41, 0x9a});
  auto sample = make_sample(format.get(), payload);

  bytes_t out = {0xaa};
  EXPECT_FALSE(platf::vt::append_annexb(sample.get(), true, out));
  EXPECT_EQ(out, bytes_t {0xaa});
}

TEST(VTEncoder, RejectsZeroLengthNal) {
  auto format = make_h264_format({h264_sps, h264_pps});
  auto payload = avcc({h264_inter_slice});
  payload.insert(payload.end(), {0, 0, 0, 0});
  auto sample = make_sample(format.get(), payload);

  bytes_t out;
  EXPECT_FALSE(platf::vt::append_annexb(sample.get(), false, out));
  EXPECT_TRUE(out.empty());
}

TEST(VTEncoder, RejectsTrailingPartialLengthPrefix) {
  auto format = make_h264_format({h264_sps, h264_pps});
  auto payload = avcc({h264_inter_slice});
  payload.insert(payload.end(), {0, 0});
  auto sample = make_sample(format.get(), payload);

  bytes_t out;
  EXPECT_FALSE(platf::vt::append_annexb(sample.get(), false, out));
  EXPECT_TRUE(out.empty());
}

TEST(VTEncoder, RejectsSampleWithoutFormatDescription) {
  auto sample = make_sample(nullptr, avcc({h264_inter_slice}));

  bytes_t out;
  EXPECT_FALSE(platf::vt::append_annexb(sample.get(), false, out));
  EXPECT_TRUE(out.empty());
}

TEST(VTEncoder, RejectsFormatWithoutParameterSets) {
  CMVideoFormatDescriptionRef raw_format = nullptr;
  ASSERT_EQ(CMVideoFormatDescriptionCreate(kCFAllocatorDefault, kCMVideoCodecType_H264, 64, 64, nullptr, &raw_format), noErr);
  cf_ptr<CMFormatDescriptionRef> format {raw_format};
  auto sample = make_sample(format.get(), avcc({h264_inter_slice}));

  bytes_t out;
  EXPECT_FALSE(platf::vt::append_annexb(sample.get(), false, out));
  EXPECT_TRUE(out.empty());
}

TEST(VTEncoder, RejectsSampleWithoutDataBuffer) {
  auto format = make_h264_format({h264_sps, h264_pps});
  auto sample = make_sample(format.get(), {});

  bytes_t out;
  EXPECT_FALSE(platf::vt::append_annexb(sample.get(), true, out));
  EXPECT_TRUE(out.empty());
}

TEST(VTEncoder, TriesLowLatencyFirstExceptForHevcOnIntel) {
  EXPECT_TRUE(platf::vt::try_low_latency(kCMVideoCodecType_H264, true));
  EXPECT_TRUE(platf::vt::try_low_latency(kCMVideoCodecType_HEVC, true));
  EXPECT_TRUE(platf::vt::try_low_latency(kCMVideoCodecType_H264, false));
  EXPECT_FALSE(platf::vt::try_low_latency(kCMVideoCodecType_HEVC, false));
}

TEST(VTEncoder, CoderSettingMapsToH264EntropyMode) {
  EXPECT_EQ(platf::vt::h264_entropy_mode(1), kVTH264EntropyMode_CABAC);
  EXPECT_EQ(platf::vt::h264_entropy_mode(2), kVTH264EntropyMode_CAVLC);
  // auto parses to 0; the built-in default is -1.
  EXPECT_EQ(platf::vt::h264_entropy_mode(0), nullptr);
  EXPECT_EQ(platf::vt::h264_entropy_mode(-1), nullptr);
}

TEST(VTEncoder, H264ExpectedFrameRateIsCappedAtLevel52) {
  // 3840x2160 is 32400 macroblocks; level 5.2 allows 2073600 per second.
  EXPECT_EQ(platf::vt::expected_frame_rate(kCMVideoCodecType_H264, 3840, 2160, 120), 64);
  EXPECT_EQ(platf::vt::expected_frame_rate(kCMVideoCodecType_H264, 3840, 2160, 90), 64);
  // 2560x1440 is 14400 macroblocks.
  EXPECT_EQ(platf::vt::expected_frame_rate(kCMVideoCodecType_H264, 2560, 1440, 240), 144);
}

TEST(VTEncoder, H264ExpectedFrameRateWithinLevel52IsUnchanged) {
  EXPECT_EQ(platf::vt::expected_frame_rate(kCMVideoCodecType_H264, 3840, 2160, 60), 60);
  EXPECT_EQ(platf::vt::expected_frame_rate(kCMVideoCodecType_H264, 1920, 1080, 120), 120);
  // Partial macroblocks round up: 1920x1080 is 120x68 macroblocks.
  EXPECT_EQ(platf::vt::expected_frame_rate(kCMVideoCodecType_H264, 1920, 1080, 300), 254);
}

TEST(VTEncoder, OtherCodecsAndInvalidSizesAreNotCapped) {
  EXPECT_EQ(platf::vt::expected_frame_rate(kCMVideoCodecType_HEVC, 3840, 2160, 120), 120);
  EXPECT_EQ(platf::vt::expected_frame_rate(kCMVideoCodecType_H264, 0, 2160, 120), 120);
}

/**
 * @brief Empty encoded samples must fail without publishing parameter sets as a frame.
 */
TEST(VTEncoder, RejectsEmptyDataBufferWithoutChangingOutput) {
  auto format = make_h264_format({h264_sps, h264_pps});
  CMBlockBufferRef raw_block = nullptr;
  ASSERT_EQ(CMBlockBufferCreateEmpty(kCFAllocatorDefault, 0, 0, &raw_block), noErr);
  cf_ptr<CMBlockBufferRef> block {raw_block};
  CMSampleBufferRef raw_sample = nullptr;
  ASSERT_EQ(CMSampleBufferCreateReady(kCFAllocatorDefault, block.get(), format.get(), 0, 0, nullptr, 0, nullptr, &raw_sample), noErr);
  cf_ptr<CMSampleBufferRef> sample {raw_sample};
  for (const bool idr : {false, true}) {
    bytes_t out {0xaa, 0xbb};
    EXPECT_FALSE(platf::vt::append_annexb(sample.get(), idr, out));
    EXPECT_EQ(out, (bytes_t {0xaa, 0xbb}));
  }
}

/**
 * @brief Oversized dimensions must not overflow while computing the H.264 level limit.
 */
TEST(VTEncoder, MaximumDimensionsDoNotOverflowFrameRateLimit) {
  EXPECT_EQ(platf::vt::expected_frame_rate(kCMVideoCodecType_H264, std::numeric_limits<int>::max(), std::numeric_limits<int>::max(), 120), 1);
}

/**
 * @brief Opt-in hardware regression for ordered packets, requested IDRs and recycled capture images.
 * @details Run explicitly with --gtest_also_run_disabled_tests on a Mac with hardware encoding.
 */
TEST(VTEncoderHardware, DISABLED_EncodesH264HevcAndMain10AfterCaptureImageRecycling) {
  for (const auto variant : {0, 1, 2}) {
    SCOPED_TRACE(variant);
    const bool ten_bit = variant == 2;
    int pixel_format = 0;
    int capture_width = 0;
    int capture_height = 0;
    auto device = platf::vt::make_encode_device(ten_bit ? platf::pix_fmt_e::p010 : platf::pix_fmt_e::nv12, [&](int w, int h) {
      capture_width = w;
      capture_height = h;
    },
                                                [&](int format) {
                                                  pixel_format = format;
                                                });
    ASSERT_NE(device, nullptr);
    video::config_t config {};
    config.width = config.height = 128;
    config.framerate = 60;
    config.bitrate = 1000;
    config.videoFormat = variant == 0 ? 0 : 1;
    const video::sunshine_colorspace_t colorspace {video::colorspace_e::rec709, false, ten_bit ? 10u : 8u};
    ASSERT_TRUE(device->init_encoder(config, colorspace));
    EXPECT_EQ(capture_width, 128);
    EXPECT_EQ(capture_height, 128);
    CVPixelBufferRef raw_pixels = nullptr;
    ASSERT_EQ(CVPixelBufferCreate(kCFAllocatorDefault, 128, 128, pixel_format, nullptr, &raw_pixels), noErr);
    cf_ptr<CVPixelBufferRef> pixels {raw_pixels};
    platf::display_helpers::fill_black(pixels.get());
    CMVideoFormatDescriptionRef raw_format = nullptr;
    ASSERT_EQ(CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, pixels.get(), &raw_format), noErr);
    cf_ptr<CMVideoFormatDescriptionRef> format {raw_format};
    CMSampleBufferRef raw_sample = nullptr;
    const CMSampleTimingInfo timing {CMTimeMake(1, 60), kCMTimeZero, kCMTimeInvalid};
    ASSERT_EQ(CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault, pixels.get(), format.get(), &timing, &raw_sample), noErr);
    cf_ptr<CMSampleBufferRef> sample {raw_sample};
    platf::av_img_t img;
    img.sample_buffer = std::make_shared<platf::av_sample_buf_t>(sample.get());
    img.pixel_buffer = std::make_shared<platf::av_pixel_buf_t>(sample.get());
    ASSERT_EQ(device->convert(img), 0);
    img.pixel_buffer.reset();
    img.sample_buffer.reset();
    sample.reset();
    pixels.reset();
    for (uint64_t frame = 1; frame <= 32; ++frame) {
      const bool idr = frame == 1 || frame == 17;
      const auto packet = device->encode_frame(frame, idr);
      ASSERT_GT(packet.data.size(), 4u);
      EXPECT_EQ(packet.frame_index, frame);
      if (idr) {
        EXPECT_TRUE(packet.idr);
        EXPECT_EQ(variant == 0 ? (packet.data[4] & 0x1f) : ((packet.data[4] >> 1) & 0x3f), variant == 0 ? 7 : 32);
      }
    }
  }
}

/**
 * @brief Exercise cropping, contact freeze, and smaller-source bypass through the native encoder.
 */
TEST(VTEncoderHardware, DISABLED_EncodesNativeViewportAndFitsSmallerCapture) {
  const struct {
    int source_width;
    int source_height;
    int client_width;
    int client_height;
  } sizes[] = {
    {96, 128, 128, 128},
    {128, 128, 128, 128},
    {256, 128, 128, 128},
    {3840, 2160, 2560, 1440},
    {3840, 2160, 2560, 1600},
  };

  for (const auto &[source_width, source_height, client_width, client_height] : sizes) {
    SCOPED_TRACE(::testing::Message() << source_width << 'x' << source_height << " to " << client_width << 'x' << client_height);
    int pixel_format = 0;
    int capture_resizes = 0;
    std::pair<int, int> cursor {8, 8};
    auto device = platf::vt::make_encode_device(
      platf::pix_fmt_e::nv12,
      [&](int, int) {
        ++capture_resizes;
      },
      [&](int format) {
        pixel_format = format;
      },
      [&](int, int) {
        return std::optional {cursor};
      }
    );
    ASSERT_NE(device, nullptr);
    auto viewport = std::make_shared<video::viewport::state_t>();
    viewport->settings.enabled = true;
    ASSERT_TRUE(device->set_viewport_crop(viewport));
    video::config_t config {};
    config.width = client_width;
    config.height = client_height;
    config.framerate = 60;
    // Leave the large fixtures enough bitrate for consecutive 60 FPS frames.
    config.bitrate = client_width > 128 ? 15000 : 1000;
    ASSERT_TRUE(device->init_encoder(config, {video::colorspace_e::rec709, false, 8}));
    EXPECT_EQ(capture_resizes, 0);

    NSDictionary *attrs = @{(NSString *) kCVPixelBufferIOSurfacePropertiesKey: @ {}};
    CVPixelBufferRef raw_pixels = nullptr;
    ASSERT_EQ(CVPixelBufferCreate(kCFAllocatorDefault, source_width, source_height, pixel_format, (__bridge CFDictionaryRef) attrs, &raw_pixels), kCVReturnSuccess);
    cf_ptr<CVPixelBufferRef> pixels {raw_pixels};
    platf::display_helpers::fill_black(pixels.get());
    CMVideoFormatDescriptionRef raw_format = nullptr;
    ASSERT_EQ(CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, pixels.get(), &raw_format), noErr);
    cf_ptr<CMVideoFormatDescriptionRef> format {raw_format};
    CMSampleBufferRef raw_sample = nullptr;
    const CMSampleTimingInfo timing {CMTimeMake(1, 60), kCMTimeZero, kCMTimeInvalid};
    ASSERT_EQ(CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault, pixels.get(), format.get(), &timing, &raw_sample), noErr);
    cf_ptr<CMSampleBufferRef> sample {raw_sample};
    platf::av_img_t img;
    img.sample_buffer = std::make_shared<platf::av_sample_buf_t>(sample.get());
    img.pixel_buffer = std::make_shared<platf::av_pixel_buf_t>(sample.get());

    ASSERT_EQ(device->convert(img), 0);
    EXPECT_EQ(viewport->snapshot().active, source_width > config.width);
    EXPECT_EQ(viewport->snapshot().x, 0);
    EXPECT_TRUE(device->encode_frame(1, true).idr);

    if (source_width > config.width) {
      viewport->contact(1, true);
      cursor.first = source_width - 1;
      ASSERT_EQ(device->convert(img), 0);
      EXPECT_EQ(viewport->snapshot().x, 0);
      viewport->contact(1, false);
      ASSERT_EQ(device->convert(img), 0);
      EXPECT_EQ(viewport->snapshot().x, source_width - config.width);
      EXPECT_FALSE(device->encode_frame(2, false).data.empty());
    }
  }
}

#endif
