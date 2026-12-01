/**
 * @file tests/unit/test_video_qp_focus.cpp
 * @brief Verify QP pressure, live rectangular focus, clean-window gating, and recovery feedback.
 */
#include "src/video_qp_focus.h"

#include <functional>
#include <gtest/gtest.h>
#include <vector>

using namespace std::chrono_literals;
using video::qp_focus::phase_e;

namespace {
  /**
   * @brief Saved feature options used by deterministic controller tests.
   * @return Enabled focus settings.
   */
  video::cursor_focus::settings_t options() {
    video::cursor_focus::settings_t result;
    result.enabled = true;
    result.width = 512;
    result.height = 90;
    result.background_scale = 12;
    result.background_loop_ms = 3000;
    result.background_loop_frames = 5;
    return result;
  }

  /**
   * @brief Deterministic completed NVENC windows; no GPU or wall-clock sleeps.
   */
  class QpFocusTest: public testing::Test {
  protected:
    /**
     * @brief Feed a completed window at a monotonically increasing frame and time.
     * @param qp Frame-average QP for each normal frame.
     * @param edit Optional mutation to model invalid or changed metadata.
     * @param external Whether another focus policy already owns presentation.
     */
    void feed(unsigned qp, const std::function<void(nvenc::quality_diagnostics::summary_t &)> &edit = {}, bool external = false) {
      now += 1s;
      nvenc::quality_diagnostics::summary_t sample;
      sample.elapsed_ms = 1000;
      sample.first_rate = sample.last_rate = rate;
      sample.first_frame = frame;
      frame += 10;
      sample.last_frame = frame;
      sample.non_idr.add(qp, 100);
      sample.non_idr.add(qp, 100);
      sample.all = sample.non_idr;
      if (edit) {
        edit(sample);
      }
      controller.observe(sample, now, external);
    }

    /**
     * @brief Feed repeated one-second windows.
     * @param count Number of windows.
     * @param qp Frame QP.
     */
    void run(unsigned count, unsigned qp) {
      for (unsigned i = 0; i < count; ++i) {
        feed(qp);
      }
    }

    video::qp_focus::controller_t controller {options(), 1};  ///< HEVC policy under test.
    video::qp_focus::controller_t::time_point_t now {};  ///< Simulated monotonic clock.
    nvenc::quality_diagnostics::rate_t rate {12000, 15, 1};  ///< Accepted encoder context.
    std::uint64_t frame = 0;  ///< Distinct output frame indices across windows.
  };
}  // namespace

TEST(QpFocusOptionsTest, RequiresTheMasterAndFeatureSwitchAndAKnownQpScale) {
  auto settings = options();
  EXPECT_TRUE(video::qp_focus::controller_t(settings, 0).enabled());
  EXPECT_TRUE(video::qp_focus::controller_t(settings, 1).enabled());
  EXPECT_FALSE(video::qp_focus::controller_t(settings, 2).enabled());
  EXPECT_FALSE(video::qp_focus::controller_t(settings, -1).enabled());
  settings.enabled = false;
  EXPECT_FALSE(video::qp_focus::controller_t(settings, 1).enabled());
  settings.enabled = true;
  settings.qp_enabled = false;
  EXPECT_FALSE(video::qp_focus::controller_t(settings, 1).enabled());
  settings.qp_enabled = true;
  settings.qp_exit = -1;
  EXPECT_FALSE(video::qp_focus::controller_t(settings, 1).enabled());
  settings.qp_exit = 32;
  settings.qp_enter = 52;
  EXPECT_FALSE(video::qp_focus::controller_t(settings, 1).enabled());
  settings.qp_enter = settings.qp_exit;
  EXPECT_FALSE(video::qp_focus::controller_t(settings, 1).enabled());
  EXPECT_EQ(video::qp_focus::phase_name(phase_e::normal), "normal");
  EXPECT_EQ(video::qp_focus::phase_name(phase_e::coarse), "coarse");
  EXPECT_EQ(video::qp_focus::phase_name(phase_e::probe), "probe");
}

TEST_F(QpFocusTest, RequiresTwoConsecutiveSecondsAtTheEntryBoundary) {
  EXPECT_EQ(controller.enter_qp(), 40);
  EXPECT_EQ(controller.exit_qp(), 32);
  EXPECT_EQ(controller.codec(), 1);
  feed(40);
  EXPECT_EQ(controller.phase(), phase_e::normal);
  feed(39);
  feed(40);
  EXPECT_EQ(controller.phase(), phase_e::normal);
  feed(40);
  EXPECT_EQ(controller.phase(), phase_e::coarse);
}

TEST_F(QpFocusTest, BuildsALiveRectangleWithoutChangingTheOriginalGeometryOrBaseline) {
  video::cursor_focus::settings_t base;
  EXPECT_FALSE(controller.focus_settings(base).enabled);
  run(2, 47);
  const auto effective = controller.focus_settings(base);
  EXPECT_TRUE(effective.enabled);
  EXPECT_FALSE(effective.automatic);
  EXPECT_EQ(effective.shape, "rectangle");
  EXPECT_EQ(effective.width, 512);
  EXPECT_EQ(effective.height, 90);
  EXPECT_EQ(effective.background_scale, 2);
  EXPECT_EQ(effective.background_loop_ms, 0);
  EXPECT_EQ(effective.background_loop_frames, 0);
  EXPECT_FALSE(base.enabled);
  EXPECT_EQ(base.shape, "circle");
  base.enabled = true;
  base.shape = "circle";
  base.background_scale = 6;
  base.background_loop_ms = 5000;
  EXPECT_EQ(controller.focus_settings(base).shape, "circle");
  EXPECT_EQ(controller.focus_settings(base).background_scale, 6);
  EXPECT_EQ(controller.focus_settings(base).background_loop_ms, 5000);
}

TEST_F(QpFocusTest, NeverReleasesFromFilteredLowQpAndChecksTheOriginalImage) {
  run(2, 47);
  run(9, 12);
  EXPECT_EQ(controller.phase(), phase_e::coarse);
  feed(32);
  EXPECT_EQ(controller.phase(), phase_e::probe);
  EXPECT_FALSE(controller.focus_settings({}).enabled);
  feed(49);  // First unfiltered window is allowed to settle.
  EXPECT_EQ(controller.phase(), phase_e::probe);
  run(2, 32);
  EXPECT_EQ(controller.phase(), phase_e::probe);
  feed(32);
  EXPECT_EQ(controller.phase(), phase_e::normal);
  EXPECT_FALSE(controller.focus_settings({}).enabled);
  run(2, 47);
  EXPECT_EQ(controller.phase(), phase_e::coarse);
}

TEST_F(QpFocusTest, FailedProbesBackOffAndRemainBoundedAtSixtySeconds) {
  run(2, 47);
  for (unsigned wait : {10, 20, 40, 60, 60}) {
    run(wait - 1, 12);
    EXPECT_EQ(controller.phase(), phase_e::coarse);
    feed(12);
    ASSERT_EQ(controller.phase(), phase_e::probe);
    feed(12);
    feed(40);
    EXPECT_EQ(controller.phase(), phase_e::coarse);
  }
}

TEST_F(QpFocusTest, MediumQpCannotKeepAnUnfilteredProbeOpenForever) {
  run(2, 47);
  run(10, 12);
  ASSERT_EQ(controller.phase(), phase_e::probe);
  run(4, 35);
  EXPECT_EQ(controller.phase(), phase_e::probe);
  feed(35);
  EXPECT_EQ(controller.phase(), phase_e::coarse);
}

TEST_F(QpFocusTest, StillHighFilteredQpDoesNotSpendFramesOnARecoveryCheck) {
  run(2, 47);
  run(80, 40);
  EXPECT_EQ(controller.phase(), phase_e::coarse);
  feed(32);
  feed(33);
  run(2, 32);
  EXPECT_EQ(controller.phase(), phase_e::coarse);
  feed(32);
  EXPECT_EQ(controller.phase(), phase_e::probe);
}

TEST_F(QpFocusTest, RejectsInvalidMixedSparseAndIdrWindowsAndRestartsEntryEvidence) {
  const std::vector<std::function<void(nvenc::quality_diagnostics::summary_t &)>> edits {
    [](auto &s) {
      s.elapsed_ms = 999;
    },
    [](auto &s) {
      s.elapsed_ms = 2501;
    },
    [](auto &s) {
      s.mixed_profile = true;
    },
    [](auto &s) {
      ++s.first_rate.target_kbps;
    },
    [](auto &s) {
      s.first_rate.target_kbps = s.last_rate.target_kbps = 0;
    },
    [](auto &s) {
      s.first_rate.fps_num = s.last_rate.fps_num = 0;
    },
    [](auto &s) {
      s.first_rate.fps_den = s.last_rate.fps_den = 0;
    },
    [](auto &s) {
      s.idr.frames = 1;
    },
    [](auto &s) {
      s.non_idr.frames = 1;
    },
    [](auto &s) {
      s.non_idr.qp_samples = 1;
    },
    [](auto &s) {
      s.non_idr.qp_min = -1;
    },
    [](auto &s) {
      s.non_idr.qp_max = 52;
    },
  };
  for (const auto &edit : edits) {
    controller.reset();
    feed(47);
    feed(47, edit);
    feed(47);
    EXPECT_EQ(controller.phase(), phase_e::normal);
    feed(47);
    EXPECT_EQ(controller.phase(), phase_e::coarse);
  }
}

TEST_F(QpFocusTest, DiscardsRateChangesClockRegressionGapsAndReplayedFrames) {
  feed(47);
  rate.target_kbps = 8000;
  feed(47);
  feed(47);
  EXPECT_EQ(controller.phase(), phase_e::normal);
  now -= 2s;
  feed(47);
  feed(47);
  EXPECT_EQ(controller.phase(), phase_e::normal);
  now += 4s;
  feed(47);
  feed(47);
  EXPECT_EQ(controller.phase(), phase_e::normal);
  feed(47, [&](auto &s) {
    s.last_frame = frame - 10;
  });
  feed(47);
  EXPECT_EQ(controller.phase(), phase_e::normal);
  feed(47);
  EXPECT_EQ(controller.phase(), phase_e::coarse);
}

TEST_F(QpFocusTest, InvalidProbeQualityRestoresCoarsePresentation) {
  run(2, 47);
  run(10, 12);
  ASSERT_EQ(controller.phase(), phase_e::probe);
  feed(12, [](auto &sample) {
    sample.non_idr.qp_samples = 0;
  });
  EXPECT_EQ(controller.phase(), phase_e::coarse);
  EXPECT_EQ(controller.transition_reason(), "invalid_metadata");
}

TEST_F(QpFocusTest, ExternalFocusAndExplicitResetRestoreIndependentOwnership) {
  run(2, 47);
  feed(47, {}, true);
  EXPECT_EQ(controller.phase(), phase_e::normal);
  run(2, 47);
  EXPECT_EQ(controller.phase(), phase_e::coarse);
  controller.reset();
  EXPECT_EQ(controller.phase(), phase_e::normal);
  controller = video::qp_focus::controller_t(options(), 2);
  run(20, 47);
  EXPECT_EQ(controller.phase(), phase_e::normal);
}

TEST_F(QpFocusTest, CustomThresholdsAndCellSizesAreIndependentOfTransportPresets) {
  auto configured = options();
  configured.qp_enter = 45;
  configured.qp_exit = 28;
  configured.qp_background_scale = 4;
  controller = video::qp_focus::controller_t(configured, 0);
  run(3, 44);
  EXPECT_EQ(controller.phase(), phase_e::normal);
  run(2, 45);
  EXPECT_EQ(controller.phase(), phase_e::coarse);
  EXPECT_EQ(controller.focus_settings({}).background_scale, 4);
}

TEST_F(QpFocusTest, AdaptiveRateChangesDoNotRestartTheCoarseHold) {
  run(2, 47);
  for (unsigned i = 0; i < 9; ++i) {
    ++rate.target_kbps;
    feed(7);
    EXPECT_EQ(controller.phase(), phase_e::coarse);
  }
  ++rate.target_kbps;
  feed(7);
  EXPECT_EQ(controller.phase(), phase_e::probe);
}

TEST_F(QpFocusTest, LowOriginalQpSurvivesTheObservedBitrateReductionDuringProbe) {
  run(2, 47);
  run(10, 7);
  ASSERT_EQ(controller.phase(), phase_e::probe);
  feed(19);
  rate.target_kbps = 9000;
  feed(9);
  ASSERT_EQ(controller.phase(), phase_e::probe);
  feed(9);
  feed(9);
  EXPECT_EQ(controller.phase(), phase_e::normal);
}

TEST_F(QpFocusTest, MixedAcceptedProfilesCanRecoverWhenEveryNormalFrameHasLowQp) {
  run(2, 47);
  const auto mixed_low = [](auto &sample) {
    sample.first_rate.target_kbps -= 1;
    sample.mixed_profile = true;
  };
  for (unsigned i = 0; i < 10; ++i) {
    ++rate.target_kbps;
    feed(7, mixed_low);
  }
  ASSERT_EQ(controller.phase(), phase_e::probe);
  for (unsigned i = 0; i < 4; ++i) {
    ++rate.target_kbps;
    feed(7, mixed_low);
  }
  EXPECT_EQ(controller.phase(), phase_e::normal);
}

TEST_F(QpFocusTest, IdleGapsCannotRestartAnAlreadyElapsedHold) {
  run(2, 47);
  run(5, 7);
  now += 60s;
  feed(7);
  EXPECT_EQ(controller.phase(), phase_e::coarse);
  run(3, 7);
  EXPECT_EQ(controller.phase(), phase_e::probe);
}

TEST_F(QpFocusTest, RecoveryUsesNormalFramesWhenDecoderRecoveryAlsoRequestsAnIdr) {
  run(2, 47);
  const auto with_idr = [](auto &sample) {
    sample.idr.add(49, 1000);
  };
  for (unsigned i = 0; i < 10; ++i) {
    feed(7, with_idr);
  }
  ASSERT_EQ(controller.phase(), phase_e::probe);
  for (unsigned i = 0; i < 4; ++i) {
    feed(7, with_idr);
  }
  EXPECT_EQ(controller.phase(), phase_e::normal);
}

TEST_F(QpFocusTest, MixedProfileLowMeanCannotHideHighNormalFramesDuringRecovery) {
  run(2, 47);
  const auto mixed = [](auto &sample) {
    sample.first_rate.target_kbps -= 1;
    sample.mixed_profile = true;
    sample.non_idr.qp_max = 38;
  };
  for (unsigned i = 0; i < 12; ++i) {
    feed(20, mixed);
  }
  EXPECT_EQ(controller.phase(), phase_e::coarse);
  run(3, 7);
  ASSERT_EQ(controller.phase(), phase_e::probe);
  feed(7);
  for (unsigned i = 0; i < 3; ++i) {
    feed(20, mixed);
    EXPECT_EQ(controller.phase(), phase_e::probe);
  }
  feed(20, mixed);
  EXPECT_EQ(controller.phase(), phase_e::coarse);
  EXPECT_EQ(controller.transition_reason(), "probe_timeout");
}

TEST_F(QpFocusTest, AHighQpAtANewBudgetStillFailsTheOriginalImageCheck) {
  run(2, 47);
  EXPECT_EQ(controller.transition_reason(), "high_qp");
  run(10, 7);
  EXPECT_EQ(controller.transition_reason(), "recovery_check");
  feed(7);
  rate.target_kbps = 6000;
  feed(45);
  EXPECT_EQ(controller.phase(), phase_e::coarse);
  EXPECT_EQ(controller.transition_reason(), "high_qp_during_probe");
}

TEST_F(QpFocusTest, FpsChangesWithVerifiedLowNormalFramesDoNotCancelRecovery) {
  run(2, 47);
  run(10, 7);
  feed(7);
  rate.fps_num = 10;
  run(3, 7);
  EXPECT_EQ(controller.phase(), phase_e::normal);
  EXPECT_EQ(controller.transition_reason(), "recovered");
  controller.reset();
  EXPECT_EQ(controller.transition_reason(), "reset");
  feed(7, {}, true);
  EXPECT_EQ(controller.transition_reason(), "external_focus");
  controller = video::qp_focus::controller_t(options(), 2);
  feed(7);
  EXPECT_EQ(controller.transition_reason(), "disabled");
}

TEST_F(QpFocusTest, ClockRegressionRestartsTheHoldWithoutInterpretingNegativeTime) {
  run(2, 47);
  run(5, 7);
  now -= 10s;
  feed(7);
  run(9, 7);
  EXPECT_EQ(controller.phase(), phase_e::coarse);
  feed(7);
  EXPECT_EQ(controller.phase(), phase_e::probe);
}
