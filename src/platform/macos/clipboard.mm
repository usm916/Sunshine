/**
 * @file src/platform/macos/clipboard.mm
 * @brief Native text clipboard polling for one authenticated macOS streaming session.
 */
#include "clipboard.h"

#include "src/logging.h"

#import <AppKit/NSPasteboard.h>
#include <atomic>
#import <Foundation/Foundation.h>
#include <utility>

namespace platf::macos {
  namespace {
    /**
     * @brief Read the OS permission without triggering a paste operation.
     * @param board Pasteboard to inspect.
     * @return Native access policy, or zero on older systems.
     */
    unsigned int access_policy(NSPasteboard *board) {
#if MAC_OS_X_VERSION_MAX_ALLOWED >= 150400
      if (@available(macOS 15.4, *)) {
        return static_cast<unsigned int>(board.accessBehavior);
      }
#endif
      return 0;
    }

    /**
     * @brief Include OS permission changes in the observed revision, so granting access retries the same text.
     * @param board Pasteboard to inspect.
     * @return Combined content/access revision, or no value on IPC failure.
     */
    std::optional<std::uint64_t> board_revision(NSPasteboard *board) {
      if (!board || board.changeCount < 0) {
        return std::nullopt;
      }
      return (static_cast<std::uint64_t>(board.changeCount) << 2) | (access_policy(board) & 3);
    }

    /**
     * @brief Cocoa adapter. Each operation owns its autorelease pool and never logs contents.
     */
    class pasteboard_backend_t final: public clipboard_backend_t {
    public:
      /**
       * @brief Store the board name without opening or reading it.
       * @param name Empty for the general pasteboard.
       */
      explicit pasteboard_backend_t(std::string name):
          name(std::move(name)) {}

      std::optional<std::uint64_t> revision() override {
        @autoreleasepool {
          @try {
            return board_revision(board());
          } @catch (NSException *) {
            return std::nullopt;
          }
        }
      }

      std::optional<clipboard_snapshot_t> read() override {
        @autoreleasepool {
          @try {
            auto *pasteboard = board();
            const auto before = board_revision(pasteboard);
            if (!before) {
              return std::nullopt;
            }
            // AlwaysDeny is 3. Respect it without requesting or reading data.
            if (access_policy(pasteboard) == 3) {
              if (!denied_reported) {
                BOOST_LOG(warning) << "macOS clipboard access is denied. Allow Sunshine's clipboard access in System Settings.";
                denied_reported = true;
              }
              return clipboard_snapshot_t {*before, {}};
            }
            denied_reported = false;
            NSString *value = [pasteboard stringForType:NSPasteboardTypeString];
            const auto after = board_revision(pasteboard);
            if (!after || (*before >> 2) != (*after >> 2)) {
              return std::nullopt;
            }
            // A denied prompt or non-text clipboard is inspected once per
            // revision. Repeated polling must not repeatedly ask for access.
            if (!value || value.length == 0 || value.length > SS_CLIPBOARD_TEXT_MAX || access_policy(pasteboard) == 3) {
              return clipboard_snapshot_t {*after, {}};
            }
            NSData *utf8 = [value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
            if (!utf8 || !SsClipboardTextValid(static_cast<const char *>(utf8.bytes), utf8.length)) {
              return clipboard_snapshot_t {*after, {}};
            }
            return clipboard_snapshot_t {*after, std::string(static_cast<const char *>(utf8.bytes), utf8.length)};
          } @catch (NSException *) {
            return std::nullopt;
          }
        }
      }

      bool write(std::string_view text) override {
        if (text.empty() || !SsClipboardTextValid(text.data(), text.size())) {
          return false;
        }
        @autoreleasepool {
          @try {
            NSString *value = [[[NSString alloc] initWithBytes:text.data() length:text.size() encoding:NSUTF8StringEncoding] autorelease];
            auto *pasteboard = board();
            if (!value || !pasteboard || [pasteboard clearContents] < 0) {
              return false;
            }
            return [pasteboard writeObjects:@[value]] == YES;
          } @catch (NSException *) {
            return false;
          }
        }
      }

    private:
      /**
       * @brief Obtain the board on the polling thread.
       * @return General or named pasteboard.
       */
      NSPasteboard *board() {
        if (name.empty()) {
          return NSPasteboard.generalPasteboard;
        }
        NSString *board_name = [[[NSString alloc] initWithBytes:name.data() length:name.size() encoding:NSUTF8StringEncoding] autorelease];
        return board_name ? [NSPasteboard pasteboardWithName:board_name] : nil;
      }

      std::string name;  ///< Empty for the user's clipboard; tests supply private names.
      bool denied_reported = false;  ///< Report explicit denial once without logging clipboard contents.
    };
  }  // namespace

  std::unique_ptr<clipboard_backend_t> make_clipboard_backend(std::string name) {
    return std::make_unique<pasteboard_backend_t>(std::move(name));
  }

  clipboard_service_t::clipboard_service_t(std::unique_ptr<clipboard_backend_t> backend, std::function<int()> permissions, bool background):
      backend(std::move(backend)),
      permissions(std::move(permissions)) {
    if (background) {
      worker = std::jthread([this](std::stop_token stop) {
        while (!stop.stop_requested()) {
          poll();
          std::unique_lock wait_guard(wait_lock);
          wake.wait_for(wait_guard, stop, std::chrono::milliseconds(250), [] {
            return false;
          });
        }
      });
    }
  }

  bool clipboard_service_t::subscribe(const clipboard_queue_t &queue) {
    std::lock_guard guard(lock);
    if (!permissions()) {
      return false;
    }
    auto previous = state.owner;
    if (!state.subscribe(queue)) {
      return false;
    }
    if (previous != queue) {
      ++generation;
      seen.reset();
    }
    return true;
  }

  bool clipboard_service_t::set(std::string_view text, const clipboard_queue_t &origin, clock::time_point now) {
    std::lock_guard guard(lock);
    if (!(permissions() & SS_CLIPBOARD_CLIENT_TO_HOST) || !state.stage(origin, text)) {
      return false;
    }
    deadline = now + std::chrono::seconds(2);
    return true;
  }

  void clipboard_service_t::unsubscribe(const clipboard_queue_t &queue) {
    std::lock_guard guard(lock);
    if (state.owner && state.owner == queue) {
      state.unsubscribe(queue);
      ++generation;
      seen.reset();
    }
  }

  void clipboard_service_t::poll(clock::time_point now) {
    std::lock_guard poll_guard(poll_lock);
    clipboard_queue_t owner;
    std::uint64_t current_generation;
    std::optional<std::uint64_t> previous_revision;
    {
      std::lock_guard guard(lock);
      if (!state.owner) {
        return;
      }
      const auto directions = permissions();
      if (!(directions & SS_CLIPBOARD_CLIENT_TO_HOST) || now >= deadline) {
        state.pending.reset();
      }
      if (state.pending) {
        // Writes are fenced against unsubscribe. A blocked read never owns
        // this mutex, so a permission prompt cannot block disconnect.
        if (backend->write(*state.pending)) {
          state.applied(true);
          seen.reset();  // Inspect any concurrent local copy instead of swallowing it.
        }
      }
      if (!(directions & SS_CLIPBOARD_HOST_TO_CLIENT) || state.pending) {
        return;
      }
      owner = state.owner;
      current_generation = generation;
      previous_revision = seen;
    }

    const auto revision = backend->revision();
    if (!revision || revision == previous_revision) {
      return;
    }
    auto snapshot = backend->read();
    if (!snapshot) {
      return;
    }
    std::lock_guard guard(lock);
    if (state.owner != owner || generation != current_generation || state.pending || !(permissions() & SS_CLIPBOARD_HOST_TO_CLIENT)) {
      return;
    }
    if (snapshot->text.empty() || (state.has_snapshot && state.last == snapshot->text) || state.publish(snapshot->text)) {
      seen = snapshot->revision;
    }
  }
}  // namespace platf::macos

namespace platf {
  namespace {
    std::atomic<macos::clipboard_service_t *> active_service {};  ///< Published only after an enabled subscription creates the service.
#ifdef SUNSHINE_TESTS
    std::string test_pasteboard_name;  ///< Configured once before any test creates the process-wide service.
#endif

    /**
     * @brief Lazily start the process-wide worker.
     * @return Service for the logged-in user's pasteboard.
     */
    macos::clipboard_service_t &clipboard_service() {
#ifdef SUNSHINE_TESTS
      static macos::clipboard_service_t service(macos::make_clipboard_backend(test_pasteboard_name));
#else
      static macos::clipboard_service_t service(macos::make_clipboard_backend());
#endif
      active_service.store(&service);
      return service;
    }
  }  // namespace

#ifdef SUNSHINE_TESTS
  bool macos::set_test_pasteboard_name(std::string name) {
    if (name.empty() || active_service.load()) {
      return false;
    }
    test_pasteboard_name = std::move(name);
    return true;
  }
#endif

  void clipboard_subscribe(clipboard_queue_t queue) {
    if (clipboard_permissions()) {
      clipboard_service().subscribe(queue);
    }
  }

  void clipboard_set(std::string_view text, const clipboard_queue_t &origin) {
    if (auto *service = active_service.load()) {
      service->set(text, origin);
    }
  }

  void clipboard_unsubscribe(const clipboard_queue_t &queue) {
    if (auto *service = active_service.load()) {
      service->unsubscribe(queue);
    }
  }
}  // namespace platf
