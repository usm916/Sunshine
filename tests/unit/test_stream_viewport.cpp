/**
 * @file tests/unit/test_stream_viewport.cpp
 * @brief Check negotiated viewport input and the actual legacy/extended video wire headers.
 */
#include "../tests_common.h"
#include "src/rtsp.h"
#include "src/stream.h"
#include "src/stream_viewport.h"
#include "src/video.h"

namespace stream::testing {
  /**
   * @brief Read the actual packetizer header in isolation.
   * @param packet Encoded frame metadata.
   * @param config Negotiated stream settings.
   * @param payload_size Encoded frame bytes.
   * @return Header bytes before FEC and encryption.
   */
  std::vector<std::uint8_t> video_frame_header(video::packet_raw_t &packet, const stream::config_t &config, std::size_t payload_size);
}  // namespace stream::testing

TEST(ViewportPointerProtocolTest, RequiresExplicitCurrentVersionAndAuthenticatedControl) {
  using stream::viewport::negotiate;
  EXPECT_TRUE(negotiate(true, 13, true, "1"));
  EXPECT_FALSE(negotiate(false, 13, true, "1"));
  EXPECT_FALSE(negotiate(true, 12, true, "1"));
  EXPECT_FALSE(negotiate(true, 13, false, "1"));
  for (const auto version : {"", "0", "2", "01", "1 ", "true"}) {
    EXPECT_FALSE(negotiate(true, 13, true, version));
  }
  using stream::viewport::accepts_input;
  EXPECT_TRUE(accepts_input(true, true, SS_VIEWPORT_POINTER_MAGIC));
  EXPECT_FALSE(accepts_input(false, true, SS_VIEWPORT_POINTER_MAGIC));
  EXPECT_FALSE(accepts_input(true, false, SS_VIEWPORT_POINTER_MAGIC));
  EXPECT_FALSE(accepts_input(false, false, SS_VIEWPORT_POINTER_MAGIC));
  // Standard absolute, relative, and click packet types do not require this opt-in.
  for (const auto magic : {0x00000005U, 0x00000007U, 0x00000008U}) {
    EXPECT_TRUE(accepts_input(false, false, magic));
  }
}

TEST(ViewportPointerProtocolTest, WritesLegacyBytesForClientsWithoutAgreement) {
  video::packet_raw_generic packet({}, 10, true);
  packet.viewport_frame = {1, 3840, 2160, 1280, 720, 2560, 1440, 2580, 750};
  stream::config_t config {};
  config.monitor.width = 2560;
  config.monitor.height = 1440;
  config.packetsize = 1024;
  const auto legacy = stream::testing::video_frame_header(packet, config, 100);
  ASSERT_EQ(legacy.size(), 8);
  EXPECT_EQ(legacy, (std::vector<std::uint8_t> {1, 0, 0, 2, 108, 0, 0, 0}));
  config.viewport_pointer = true;
  const auto extended = stream::testing::video_frame_header(packet, config, 100);
  ASSERT_EQ(extended.size(), 28);
  EXPECT_EQ(extended[0], SS_VIEWPORT_HEADER_TYPE);
  EXPECT_EQ(extended[3], 2);
  EXPECT_EQ(extended[4], 128);
  EXPECT_EQ(extended[5], 0);
  const auto crop = SsViewportDecode(extended.data() + 8);
  EXPECT_EQ(crop.displayId, 1);
  EXPECT_EQ(crop.sourceWidth, 3840);
  EXPECT_EQ(crop.sourceHeight, 2160);
  EXPECT_EQ(crop.x, 1280);
  EXPECT_EQ(crop.y, 720);
  EXPECT_EQ(crop.width, 2560);
  EXPECT_EQ(crop.height, 1440);
  EXPECT_EQ(crop.cursorX, 2580);
  EXPECT_EQ(crop.cursorY, 750);
  packet.viewport_frame = {};
  EXPECT_EQ(stream::testing::video_frame_header(packet, config, 100), legacy);
}

TEST(ViewportPointerProtocolTest, UsesStandardHeaderWithoutValidActiveCropAndKeepsReferenceFrameTypes) {
  video::packet_raw_generic packet({}, 11, false);
  stream::config_t config {};
  config.monitor.width = 2560;
  config.monitor.height = 1440;
  config.packetsize = 1024;
  config.viewport_pointer = true;
  packet.after_ref_frame_invalidation = true;
  const auto no_crop = stream::testing::video_frame_header(packet, config, 100);
  ASSERT_EQ(no_crop.size(), 8);
  EXPECT_EQ(no_crop[0], 1);
  EXPECT_EQ(no_crop[3], 5);
  packet.after_ref_frame_invalidation = false;
  packet.viewport_frame = {2, 2560, 1440, 0, 0, 2560, 1440, 0xffff, 0xffff};
  auto full = stream::testing::video_frame_header(packet, config, 100);
  EXPECT_EQ(full.size(), 8);
  EXPECT_EQ(full[3], 1);
  packet.viewport_frame = {2, 3840, 2160, 1281, 0, 2560, 1440, 0xffff, 0xffff};
  EXPECT_EQ(stream::testing::video_frame_header(packet, config, 100).size(), 8);
  packet.viewport_frame.x = 1280;
  const auto extended = stream::testing::video_frame_header(packet, config, config.packetsize - 16 - 28);
  ASSERT_EQ(extended.size(), 28);
  EXPECT_EQ(extended[4], 0xf0);
  EXPECT_EQ(extended[5], 0x03);
  EXPECT_EQ(SsViewportDecode(extended.data() + 8).cursorX, SS_VIEWPORT_CURSOR_UNKNOWN);
}

TEST(ViewportPointerProtocolTest, PreservesAndClampsFrameProcessingLatencyInBothHeaderFormats) {
  video::packet_raw_generic packet({}, 12, false);
  stream::config_t config {};
  config.monitor.width = 2560;
  config.monitor.height = 1440;
  config.packetsize = 1024;
  packet.viewport_frame = {1, 3840, 2160, 0, 0, 2560, 1440, 0xffff, 0xffff};
  for (const bool negotiated : {false, true}) {
    config.viewport_pointer = negotiated;
    packet.frame_timestamp = std::chrono::steady_clock::now() - std::chrono::hours(1);
    const auto old = stream::testing::video_frame_header(packet, config, 100);
    EXPECT_EQ(old[1], 0xff);
    EXPECT_EQ(old[2], 0xff);
    packet.frame_timestamp = std::chrono::steady_clock::now() + std::chrono::hours(1);
    const auto future = stream::testing::video_frame_header(packet, config, 100);
    EXPECT_EQ(future[1], 0);
    EXPECT_EQ(future[2], 0);
  }
}
