/**
 * @file src/platform/macos/clipboard.h
 * @brief Serialized macOS clipboard service with an injectable pasteboard backend.
 */
#pragma once

#include "src/platform/clipboard_policy.h"
#include "src/platform/clipboard_session.h"

#include <chrono>
#include <condition_variable>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>

namespace platf::macos {
  /**
   * @brief Stable text and revision observed during one pasteboard read.
   */
  struct clipboard_snapshot_t {
    std::uint64_t revision;  ///< Content generation including the OS access policy.
    std::string text;  ///< Valid bounded UTF-8, or empty for unsupported or denied content.
  };

  /**
   * @brief Pasteboard operations, invoked serially by one polling worker.
   */
  class clipboard_backend_t {
  public:
    /**
     * @brief Destroy backend resources.
     */
    virtual ~clipboard_backend_t() = default;
    /**
     * @brief Get content/access generation without reading clipboard data.
     * @return Revision, or no value on IPC failure.
     */
    virtual std::optional<std::uint64_t> revision() = 0;
    /**
     * @brief Read a consistent text snapshot.
     * @return Snapshot, or no value when a concurrent change or IPC failure requires retry.
     */
    virtual std::optional<clipboard_snapshot_t> read() = 0;
    /**
     * @brief Write validated UTF-8.
     * @param text Complete bounded text.
     * @return Whether the OS accepted the write.
     */
    virtual bool write(std::string_view text) = 0;
  };

  /**
   * @brief Create the native adapter without accessing pasteboard contents.
   * @param name Empty for the general pasteboard, otherwise an isolated named pasteboard.
   * @return Native backend owned by one service.
   */
  std::unique_ptr<clipboard_backend_t> make_clipboard_backend(std::string name = {});

  /**
   * @brief One clipboard owner with Windows-equivalent polling, retries, and disconnect fences.
   */
  class clipboard_service_t {
  public:
    using clock = std::chrono::steady_clock;  ///< Clock used for bounded retries.
    /**
     * @brief Construct a service, optionally starting its polling worker.
     * @param backend Native or deterministic test adapter.
     * @param permissions Direction policy evaluated before each operation.
     * @param background Whether to poll every 250ms; false allows deterministic test ticks.
     */
    explicit clipboard_service_t(std::unique_ptr<clipboard_backend_t> backend, std::function<int()> permissions = clipboard_permissions, bool background = true);
    /**
     * @brief Stop and join the worker before destroying session state.
     */
    ~clipboard_service_t() = default;
    /**
     * @brief Claim sharing for a session.
     * @param queue Session mailbox.
     * @return Whether accepted.
     */
    bool subscribe(const clipboard_queue_t &queue);
    /**
     * @brief Stage the latest remote value.
     * @param text UTF-8 text.
     * @param origin Session mailbox.
     * @param now Retry clock.
     * @return Whether accepted.
     */
    bool set(std::string_view text, const clipboard_queue_t &origin, clock::time_point now = clock::now());
    /**
     * @brief Drop all session data, fencing pending writes.
     * @param queue Disconnected mailbox.
     */
    void unsubscribe(const clipboard_queue_t &queue);
    /**
     * @brief Perform one serialized tick.
     * @param now Retry clock.
     */
    void poll(clock::time_point now = clock::now());

  private:
    std::unique_ptr<clipboard_backend_t> backend;  ///< Accessed only under poll_lock.
    std::function<int()> permissions;  ///< Host direction configuration.
    std::mutex poll_lock;  ///< Serializes native reads and writes.
    std::mutex lock;  ///< Protects ownership, pending writes, and generation.
    clipboard_session_t state;  ///< Existing shared ownership and echo suppression.
    std::optional<std::uint64_t> seen;  ///< Last successfully inspected native revision.
    std::uint64_t generation = 0;  ///< Changes when ownership ends or a new owner subscribes.
    clock::time_point deadline {};  ///< Latest remote write expires after two seconds.
    std::mutex wait_lock;  ///< Protects the interruptible polling wait.
    std::condition_variable_any wake;  ///< Woken by a stop request during destruction.
    std::jthread worker;  ///< Destroyed and joined before other members.
  };

#ifdef SUNSHINE_TESTS
  /**
   * @brief Isolate the platform entry points before their first enabled subscription.
   * @param name Nonempty private pasteboard name; call only before starting test threads.
   * @return False if the process-wide service already exists or the name is empty.
   */
  bool set_test_pasteboard_name(std::string name);
#endif
}  // namespace platf::macos
