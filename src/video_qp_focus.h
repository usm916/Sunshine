/**
 * @file src/video_qp_focus.h
 * @brief Sustained H.264/HEVC QP pressure and bounded unfiltered recovery checks.
 */
#pragma once

#include "nvenc/quality_diagnostics.h"
#include "video_cursor_focus.h"

#include <chrono>
#include <optional>
#include <string_view>
#include <utility>

namespace video::qp_focus {
  /**
   * @brief Presentation state; probing temporarily restores the unfiltered image.
   */
  enum class phase_e {
    normal,  ///< Preserve the original presentation policy.
    coarse,  ///< Preserve a sharp rectangle over a live coarse background.
    probe  ///< Check original-image QP before releasing pressure mode.
  };

  /**
   * @brief Name a logged policy transition.
   * @param phase Current phase.
   * @return Stable log token.
   */
  inline std::string_view phase_name(phase_e phase) {
    switch (phase) {
      case phase_e::coarse:
        return "coarse";
      case phase_e::probe:
        return "probe";
      default:
        return "normal";
    }
  }

  /**
   * @brief Encoder-thread policy with no pixel analysis, extra encode, or transport-budget changes.
   * @details Filtered QP never directly releases the effect. Low filtered QP permits a short
   * unfiltered check after 10 seconds; failed checks back off to 20, 40, then 60 seconds.
   * Accepted bitrate/FPS changes do not cancel recovery when every normal frame remains low-QP.
   */
  class controller_t {
  public:
    using clock_t = std::chrono::steady_clock;  ///< Monotonic summary observation clock.
    using time_point_t = clock_t::time_point;  ///< Timestamp after encoding a completed window.

    /**
     * @brief Snapshot saved thresholds and detail geometry for this encoder instance.
     * @param configured Saved master switch, QP options, and rectangle geometry.
     * @param codec Sunshine codec identifier; only H.264 and HEVC are calibrated.
     */
    controller_t(cursor_focus::settings_t configured, int codec):
        configured_(std::move(configured)),
        codec_(codec) {
    }

    /**
     * @brief Whether this codec and saved settings allow the feature.
     * @return Policy availability.
     */
    bool enabled() const {
      return configured_.enabled && configured_.qp_enabled && (codec_ == 0 || codec_ == 1) &&
             configured_.qp_exit >= 0 && configured_.qp_enter <= 51 && configured_.qp_exit < configured_.qp_enter;
    }

    /**
     * @brief Return the active presentation phase.
     * @return Current phase.
     */
    phase_e phase() const {
      return phase_;
    }

    /**
     * @brief Return the entry threshold for diagnostics.
     * @return Frame-average QP.
     */
    int enter_qp() const {
      return configured_.qp_enter;
    }

    /**
     * @brief Return the release threshold for diagnostics.
     * @return Frame-average QP.
     */
    int exit_qp() const {
      return configured_.qp_exit;
    }

    /**
     * @brief Return the codec used for threshold interpretation.
     * @return Sunshine codec identifier.
     */
    int codec() const {
      return codec_;
    }

    /**
     * @brief Explain the most recent transition without logging every sample.
     * @return Stable diagnostic reason token.
     */
    std::string_view transition_reason() const {
      return transition_reason_;
    }

    /**
     * @brief Drop evidence after an external focus-policy update or encoder replacement.
     */
    void reset() {
      phase_ = phase_e::normal;
      transition_reason_ = "reset";
      high_ms_ = low_ms_ = phase_ms_ = 0;
      probe_delay_ms_ = 10000;
      settling_ = false;
      last_time_.reset();
      last_rate_.reset();
      last_frame_.reset();
    }

    /**
     * @brief Consume one non-overlapping completed metadata window.
     * @param summary Driver metadata with the last successfully accepted bitrate/FPS.
     * @param now Monotonic time at receipt of the summary.
     * @param external_focus Whether manual or low-bandwidth focus already owns presentation.
     */
    void observe(const nvenc::quality_diagnostics::summary_t &summary, time_point_t now, bool external_focus = false) {
      if (!enabled() || external_focus) {
        reset();
        transition_reason_ = external_focus ? "external_focus" : "disabled";
        return;
      }
      const bool regressed = last_time_ && now <= *last_time_;
      const bool discontinuity = regressed || (last_time_ && now - *last_time_ > std::chrono::seconds(3));
      if (regressed) {
        phase_ms_ = 0;
      } else if (last_time_ && phase_ != phase_e::normal) {
        const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(now - *last_time_).count();
        phase_ms_ = std::min<std::uint64_t>(60000, phase_ms_ + static_cast<std::uint64_t>(elapsed));
      }
      const bool repeated = last_frame_ && summary.last_frame <= *last_frame_;
      last_time_ = now;
      last_frame_ = summary.last_frame;
      const auto &normal = summary.non_idr;
      const bool valid = !discontinuity && !repeated && summary.elapsed_ms >= 1000 && summary.elapsed_ms <= 2500 &&
                         summary.first_rate.target_kbps > 0 && summary.first_rate.fps_num > 0 && summary.first_rate.fps_den > 0 &&
                         summary.last_rate.target_kbps > 0 && summary.last_rate.fps_num > 0 && summary.last_rate.fps_den > 0 &&
                         normal.frames >= 2 && normal.qp_samples == normal.frames && normal.qp_min >= 0 && normal.qp_max <= 51;
      const bool changed_rate = last_rate_ && *last_rate_ != summary.last_rate;
      const bool stable_profile = !summary.mixed_profile && summary.first_rate == summary.last_rate && !changed_rate;
      if (valid) {
        last_rate_ = summary.last_rate;
      }
      if (!valid) {
        high_ms_ = low_ms_ = 0;
        if (phase_ == phase_e::probe) {
          fail_probe("invalid_metadata");
        }
        return;
      }

      const auto qp = normal.mean_qp();
      const auto elapsed = summary.elapsed_ms;
      // Across accepted profile changes, require every normal frame to meet the recovery threshold.
      const bool recovery_low = qp <= configured_.qp_exit && (stable_profile || normal.qp_max <= configured_.qp_exit);
      if (phase_ == phase_e::normal) {
        high_ms_ = stable_profile && summary.idr.frames == 0 && qp >= configured_.qp_enter ? high_ms_ + elapsed : 0;
        if (high_ms_ >= 2000) {
          phase_ = phase_e::coarse;
          transition_reason_ = "high_qp";
          high_ms_ = low_ms_ = phase_ms_ = 0;
        }
      } else if (phase_ == phase_e::coarse) {
        low_ms_ = recovery_low ? low_ms_ + elapsed : 0;
        if (phase_ms_ >= probe_delay_ms_ && low_ms_ >= 3000) {
          phase_ = phase_e::probe;
          transition_reason_ = "recovery_check";
          low_ms_ = phase_ms_ = 0;
          settling_ = true;
        }
      } else {
        if (settling_) {
          // Discard the first full unfiltered window after the reference-image change.
          settling_ = false;
          return;
        }
        low_ms_ = recovery_low ? low_ms_ + elapsed : 0;
        if (low_ms_ >= 3000) {
          reset();
          transition_reason_ = "recovered";
        } else if (qp >= configured_.qp_enter || phase_ms_ >= 5000) {
          fail_probe(qp >= configured_.qp_enter ? "high_qp_during_probe" : "probe_timeout");
        }
      }
    }

    /**
     * @brief Overlay QP focus without weakening an existing manual or low-bandwidth policy.
     * @param base Last external focus request.
     * @return Effective settings; probe and normal phases preserve the unmodified base.
     */
    cursor_focus::settings_t focus_settings(cursor_focus::settings_t base) const {
      if (!base.enabled && phase_ == phase_e::coarse) {
        base = configured_;
        base.enabled = true;
        base.automatic = false;
        base.shape = "rectangle";
        base.background_scale = std::clamp(configured_.qp_background_scale, 2, 16);
        base.background_loop_ms = 0;
        base.background_loop_frames = 0;
      }
      return base;
    }

  private:
    /**
     * @brief Restore coarse presentation and bound repeated full-image checks.
     * @param reason Diagnostic token explaining why the original-image check failed.
     */
    void fail_probe(std::string_view reason) {
      phase_ = phase_e::coarse;
      transition_reason_ = reason;
      high_ms_ = low_ms_ = phase_ms_ = 0;
      settling_ = false;
      probe_delay_ms_ = std::min<std::uint64_t>(60000, probe_delay_ms_ * 2);
    }

    cursor_focus::settings_t configured_;  ///< Immutable original geometry and QP thresholds.
    int codec_;  ///< Codec whose QP scale is interpreted.
    phase_e phase_ = phase_e::normal;  ///< Current presentation phase.
    std::uint64_t high_ms_ = 0;  ///< Consecutive clean high-QP unfiltered evidence.
    std::uint64_t low_ms_ = 0;  ///< Consecutive low-QP evidence within the current phase.
    std::uint64_t phase_ms_ = 0;  ///< Monotonic hold/probe age; accepted rate updates do not restart it.
    std::string_view transition_reason_ = "initial";  ///< Reason for the latest phase transition.
    std::uint64_t probe_delay_ms_ = 10000;  ///< Minimum coarse hold time before a recovery check.
    bool settling_ = false;  ///< Ignore the first window after restoring the original image.
    std::optional<time_point_t> last_time_;  ///< Previous summary receipt time.
    std::optional<nvenc::quality_diagnostics::rate_t> last_rate_;  ///< Previous accepted encoding context.
    std::optional<std::uint64_t> last_frame_;  ///< Last consumed output frame index.
  };
}  // namespace video::qp_focus
