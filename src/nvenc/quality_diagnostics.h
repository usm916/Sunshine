/**
 * @file src/nvenc/quality_diagnostics.h
 * @brief Fixed-storage, one-second summaries of driver-reported frame QP and encoded bytes.
 */
#pragma once

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <optional>

namespace nvenc::quality_diagnostics {
  /** @brief The last rate-control configuration actually accepted by the encoder. */
  struct rate_t {
    std::uint32_t target_kbps = 0;  ///< Codec payload target, excluding transport/FEC.
    std::uint32_t fps_num = 0;  ///< Configured FPS numerator.
    std::uint32_t fps_den = 0;  ///< Configured FPS denominator; zero means unavailable.
    /** @brief Compare the full rate-control context. */
    bool operator==(const rate_t &) const = default;
  };

  /** @brief Aggregate output metadata without retaining frames or allocating memory. */
  struct moments_t {
    std::uint64_t frames = 0;  ///< Encoded frames, including frames with unusable QP metadata.
    std::uint64_t bytes = 0;  ///< Encoded bytes before packetization/FEC.
    std::uint32_t max_frame_bytes = 0;  ///< Largest output frame in this interval.
    std::uint64_t qp_samples = 0;  ///< QP values inside the broad 0..255 metadata range.
    std::uint64_t qp_sum = 0;  ///< Sum of accepted driver QP values.
    int qp_min = -1;  ///< Lowest reported QP, or minus one without usable samples.
    int qp_max = -1;  ///< Highest reported QP, or minus one without usable samples.

    /**
     * @brief Accumulate one returned frame without interpreting codec-specific quality thresholds.
     * @param qp Raw frameAvgQP reported by NVENC; zero remains a valid value.
     * @param size Encoded output size in bytes.
     */
    void add(std::uint32_t qp, std::uint32_t size) {
      ++frames;
      bytes += size;
      max_frame_bytes = std::max(max_frame_bytes, size);
      if (qp <= 255) {
        ++qp_samples;
        qp_sum += qp;
        qp_min = qp_min < 0 ? static_cast<int>(qp) : std::min(qp_min, static_cast<int>(qp));
        qp_max = std::max(qp_max, static_cast<int>(qp));
      }
    }

    /** @brief Return the frame-weighted QP mean, or minus one without usable samples. @return Mean QP. */
    double mean_qp() const {
      return qp_samples ? static_cast<double>(qp_sum) / qp_samples : -1.0;
    }
  };

  /** @brief One non-overlapping interval; mixed rate-control contexts are explicitly identified. */
  struct summary_t {
    moments_t all;  ///< Every encoded frame.
    moments_t idr;  ///< IDR frames, separated from steady-state output.
    moments_t non_idr;  ///< Other frame types; not assumed to be exclusively P frames.
    rate_t first_rate;  ///< Rate-control context at the first frame.
    rate_t last_rate;  ///< Rate-control context at the last frame.
    bool mixed_profile = false;  ///< At least one frame used a different context from the first.
    std::uint64_t first_frame = 0;  ///< First output timestamp/index in the interval.
    std::uint64_t last_frame = 0;  ///< Last output timestamp/index in the interval.
    std::uint64_t elapsed_ms = 0;  ///< Actual interval duration, including idle time.
  };

  /** @brief Summarize metadata at most once per second without pixel reads or extra driver calls. */
  class window_t {
  public:
    using clock_t = std::chrono::steady_clock;  ///< Monotonic observation clock.
    using time_point_t = clock_t::time_point;  ///< Observation timestamp.

    /** @brief Reset the interval when an encoder is created. @param now Creation time. */
    void reset(time_point_t now) {
      start_ = now;
      current_ = {};
    }

    /**
     * @brief Add a frame and return a completed interval, never replaying missed intervals.
     * @param now Observation time after the existing bitstream read/unlock.
     * @param frame Output timestamp/index.
     * @param qp Raw frame-average quantization metadata.
     * @param bytes Encoded frame size.
     * @param idr Whether the returned picture is an IDR.
     * @param rate Last successful rate-control context.
     * @return A summary at most once per second, or no completed interval.
     */
    std::optional<summary_t> observe(time_point_t now, std::uint64_t frame, std::uint32_t qp, std::uint32_t bytes, bool idr, rate_t rate) {
      if (!start_ || now < *start_) {
        reset(now);
      }
      if (current_.all.frames == 0) {
        current_.first_frame = frame;
        current_.first_rate = rate;
      }
      current_.last_frame = frame;
      current_.last_rate = rate;
      current_.mixed_profile |= rate != current_.first_rate;
      current_.all.add(qp, bytes);
      (idr ? current_.idr : current_.non_idr).add(qp, bytes);
      const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(now - *start_);
      if (elapsed < std::chrono::seconds(1)) {
        return std::nullopt;
      }
      current_.elapsed_ms = static_cast<std::uint64_t>(elapsed.count());
      auto result = current_;
      reset(now);
      return result;
    }

  private:
    std::optional<time_point_t> start_;  ///< Current interval origin, empty before the first observation.
    summary_t current_;  ///< Bounded aggregates only; source images and text are never stored.
  };
}  // namespace nvenc::quality_diagnostics
