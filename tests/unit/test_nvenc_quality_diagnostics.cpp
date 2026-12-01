/**
 * @file tests/unit/test_nvenc_quality_diagnostics.cpp
 * @brief Verify bounded QP summaries, codec-neutral raw metadata, and profile correlation.
 */
#include "../tests_common.h"
#include "src/nvenc/quality_diagnostics.h"

#include <limits>

using namespace std::chrono_literals;
using namespace nvenc::quality_diagnostics;

TEST(NvencQualityDiagnosticsTest, EmptyMomentsHaveNoQualityEstimate) {
  moments_t values;
  EXPECT_EQ(values.mean_qp(), -1.0);
  EXPECT_EQ(values.qp_min, -1);
  EXPECT_EQ(values.qp_max, -1);
}

TEST(NvencQualityDiagnosticsTest, AcceptsZeroQpAndKeepsBytesForInvalidMetadata) {
  moments_t values;
  values.add(0, 100);
  values.add(40, 300);
  values.add(255, 200);
  values.add(256, 400);
  EXPECT_EQ(values.frames, 4);
  EXPECT_EQ(values.qp_samples, 3);
  EXPECT_EQ(values.bytes, 1000);
  EXPECT_EQ(values.max_frame_bytes, 400);
  EXPECT_EQ(values.qp_min, 0);
  EXPECT_EQ(values.qp_max, 255);
  EXPECT_DOUBLE_EQ(values.mean_qp(), 295.0 / 3);
}

TEST(NvencQualityDiagnosticsTest, EmitsOnlyAtTheOneSecondBoundaryAndSeparatesIdr) {
  window_t window;
  const window_t::time_point_t start {};
  const rate_t rate {2000, 15, 1};
  window.reset(start);
  EXPECT_FALSE(window.observe(start, 7, 36, 1000, true, rate));
  EXPECT_FALSE(window.observe(start + 999ms, 8, 20, 100, false, rate));
  const auto result = window.observe(start + 1s, 9, 24, 200, false, rate);
  ASSERT_TRUE(result);
  EXPECT_EQ(result->elapsed_ms, 1000);
  EXPECT_EQ(result->first_frame, 7);
  EXPECT_EQ(result->last_frame, 9);
  EXPECT_EQ(result->all.frames, 3);
  EXPECT_EQ(result->all.bytes, 1300);
  EXPECT_EQ(result->all.max_frame_bytes, 1000);
  EXPECT_DOUBLE_EQ(result->all.mean_qp(), 80.0 / 3);
  EXPECT_EQ(result->idr.frames, 1);
  EXPECT_EQ(result->idr.mean_qp(), 36);
  EXPECT_EQ(result->non_idr.frames, 2);
  EXPECT_EQ(result->non_idr.mean_qp(), 22);
  EXPECT_EQ(result->first_rate, rate);
  EXPECT_EQ(result->last_rate, rate);
  EXPECT_FALSE(result->mixed_profile);
  EXPECT_FALSE(window.observe(start + 1001ms, 10, 18, 50, false, rate));
  const auto next = window.observe(start + 2s, 11, 18, 60, false, rate);
  ASSERT_TRUE(next);
  EXPECT_EQ(next->all.frames, 2);
  EXPECT_EQ(next->all.bytes, 110);
  EXPECT_EQ(next->idr.frames, 0);
  EXPECT_EQ(next->idr.mean_qp(), -1);
}

TEST(NvencQualityDiagnosticsTest, AnchorsFirstObservationAndDiscardsClockRegression) {
  window_t window;
  const window_t::time_point_t start {};
  EXPECT_FALSE(window.observe(start + 10s, 100, 30, 100, false, {}));
  EXPECT_FALSE(window.observe(start + 5s, 200, 12, 200, true, {}));
  const auto result = window.observe(start + 6s, 201, 14, 300, false, {});
  ASSERT_TRUE(result);
  EXPECT_EQ(result->first_frame, 200);
  EXPECT_EQ(result->last_frame, 201);
  EXPECT_EQ(result->all.frames, 2);
  EXPECT_EQ(result->all.bytes, 500);
  EXPECT_EQ(result->all.mean_qp(), 13);
}

TEST(NvencQualityDiagnosticsTest, LongIdleDoesNotInventFramesOrReplayIntervals) {
  window_t window;
  const window_t::time_point_t start {};
  window.reset(start);
  const auto result = window.observe(start + 10min, 0, 10, 1024, true, {});
  ASSERT_TRUE(result);
  EXPECT_EQ(result->elapsed_ms, 600000);
  EXPECT_EQ(result->all.frames, 1);
  EXPECT_EQ(result->all.bytes, 1024);
  EXPECT_EQ(result->non_idr.mean_qp(), -1);
  EXPECT_FALSE(window.observe(start + 10min, 1, 10, 1024, false, {}));
  EXPECT_FALSE(window.observe(start + 10min + 999ms, 2, 10, 1024, false, {}));
}

TEST(NvencQualityDiagnosticsTest, MarksTransientProfileChangesEvenWhenTheLastMatchesTheFirst) {
  window_t window;
  const window_t::time_point_t start {};
  const rate_t first {1000, 10, 1};
  window.reset(start);
  EXPECT_FALSE(window.observe(start, 1, 30, 100, false, first));
  EXPECT_FALSE(window.observe(start + 100ms, 2, 20, 200, false, {2000, 15, 1}));
  const auto result = window.observe(start + 1s, 3, 30, 100, false, first);
  ASSERT_TRUE(result);
  EXPECT_TRUE(result->mixed_profile);
  EXPECT_EQ(result->first_rate, first);
  EXPECT_EQ(result->last_rate, first);
}

TEST(NvencQualityDiagnosticsTest, PreservesFractionalRateAndDetectsFpsOnlyChanges) {
  window_t window;
  const window_t::time_point_t start {};
  window.reset(start);
  EXPECT_FALSE(window.observe(start, 0, 15, 100, false, {6000, 30000, 1001}));
  const auto result = window.observe(start + 1s, 1, 15, 100, false, {6000, 15, 1});
  ASSERT_TRUE(result);
  EXPECT_TRUE(result->mixed_profile);
  EXPECT_EQ(result->first_rate.fps_den, 1001);
  EXPECT_EQ(result->last_rate.fps_num, 15);
}

TEST(NvencQualityDiagnosticsTest, ReinitializationDoesNotCarryOverFramesOrProfiles) {
  window_t window;
  const window_t::time_point_t start {};
  EXPECT_FALSE(window.observe(start, 0, 45, 999, true, {100, 2, 1}));
  window.reset(start + 3s);
  const auto result = window.observe(start + 4s, 100, 12, 20, false, {6000, 15, 1});
  ASSERT_TRUE(result);
  EXPECT_EQ(result->all.frames, 1);
  EXPECT_EQ(result->all.mean_qp(), 12);
  EXPECT_FALSE(result->mixed_profile);
  EXPECT_EQ(result->first_frame, 100);
  EXPECT_EQ(result->idr.frames, 0);
}

TEST(NvencQualityDiagnosticsTest, InvalidQpIsNotReportedAsLosslessOrDiscardedFromTheByteCount) {
  window_t window;
  const window_t::time_point_t start {};
  window.reset(start);
  const auto result = window.observe(start + 1s, 0, std::numeric_limits<std::uint32_t>::max(), 1024, false, {});
  ASSERT_TRUE(result);
  EXPECT_EQ(result->all.frames, 1);
  EXPECT_EQ(result->all.bytes, 1024);
  EXPECT_EQ(result->all.qp_samples, 0);
  EXPECT_EQ(result->all.mean_qp(), -1);
  EXPECT_EQ(result->all.qp_min, -1);
}

TEST(NvencQualityDiagnosticsTest, UsesWideAccumulatorsForLargeFrames) {
  window_t window;
  const window_t::time_point_t start {};
  const auto size = std::numeric_limits<std::uint32_t>::max();
  window.reset(start);
  EXPECT_FALSE(window.observe(start, 0, 255, size, true, {}));
  const auto result = window.observe(start + 1s, 1, 255, size, false, {});
  ASSERT_TRUE(result);
  EXPECT_EQ(result->all.bytes, 2ULL * size);
  EXPECT_EQ(result->all.max_frame_bytes, size);
  EXPECT_EQ(result->all.qp_sum, 510);
}
