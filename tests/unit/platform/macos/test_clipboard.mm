/**
 * @file tests/unit/platform/macos/test_clipboard.mm
 * @brief Deterministic lifecycle and private-pasteboard tests for macOS clipboard sharing.
 */
#ifdef __APPLE__
  #include "../../../tests_common.h"
  #include "src/platform/macos/clipboard.h"

  #import <AppKit/NSPasteboard.h>
  #include <chrono>
  #import <Foundation/Foundation.h>
  #include <functional>
  #include <future>
  #include <optional>
  #include <string>
  #include <utility>

using namespace std::chrono_literals;

namespace {
  /**
   * @brief Deterministic adapter for IPC failures, permission changes, and read/disconnect interleavings.
   */
  class fake_clipboard_t: public platf::macos::clipboard_backend_t {
  public:
    std::uint64_t version = 1;  ///< Simulated content/access generation.
    std::string text = "host";  ///< Current simulated clipboard.
    int revision_calls = 0;  ///< Metadata accesses.
    int reads = 0;  ///< Text reads.
    int writes = 0;  ///< Write attempts.
    bool fail_revision = false;  ///< Simulated metadata IPC failure.
    bool fail_read = false;  ///< Simulated text IPC failure.
    bool fail_write = false;  ///< Simulated busy clipboard.
    std::function<void()> on_read;  ///< Optional interleaving before returning a captured snapshot.
    std::optional<std::string> copy_during_write;  ///< External copy immediately after a successful write.

    std::optional<std::uint64_t> revision() override {
      ++revision_calls;
      return fail_revision ? std::nullopt : std::optional {version};
    }

    std::optional<platf::macos::clipboard_snapshot_t> read() override {
      ++reads;
      auto result = platf::macos::clipboard_snapshot_t {version, text};
      if (on_read) {
        auto callback = std::exchange(on_read, {});
        callback();
      }
      return fail_read ? std::nullopt : std::optional {result};
    }

    bool write(std::string_view incoming) override {
      ++writes;
      if (fail_write) {
        return false;
      }
      text = copy_during_write.value_or(std::string(incoming));
      ++version;
      return true;
    }
  };

  /**
   * @brief Own a service and two mailboxes without accessing the native clipboard.
   */
  class ClipboardMacOS: public testing::Test {
  protected:
    int directions = 3;  ///< Mutable host policy.
    std::shared_ptr<safe::mail_raw_t> mail = std::make_shared<safe::mail_raw_t>();  ///< Session mailboxes.
    platf::clipboard_queue_t first = mail->queue<platf::clipboard_text_t>("first");  ///< Owner mailbox.
    platf::clipboard_queue_t second = mail->queue<platf::clipboard_text_t>("second");  ///< Competing mailbox.
    fake_clipboard_t *backend = nullptr;  ///< Adapter owned by the service.
    std::unique_ptr<platf::macos::clipboard_service_t> service;  ///< Manually ticked service.

    void SetUp() override {
      auto adapter = std::make_unique<fake_clipboard_t>();
      backend = adapter.get();
      service = std::make_unique<platf::macos::clipboard_service_t>(std::move(adapter), [this] {
        return directions;
      },
                                                                    false);
    }
  };

  /**
   * @brief Own an isolated named NSPasteboard; never access the user's general pasteboard.
   */
  class ClipboardMacOSNative: public testing::Test {
  protected:
    NSPasteboard *board = nil;  ///< Retained private pasteboard.
    std::string name;  ///< Unique pasteboard name supplied to the native adapter.
    std::shared_ptr<safe::mail_raw_t> mail = std::make_shared<safe::mail_raw_t>();  ///< Session mailbox storage.
    platf::clipboard_queue_t queue = mail->queue<platf::clipboard_text_t>("native");  ///< Test client mailbox.

    void SetUp() override {
      @autoreleasepool {
        NSString *unique = [@"dev.sunshine.clipboard.tests." stringByAppendingString:NSUUID.UUID.UUIDString];
        name = unique.UTF8String;
        board = [[NSPasteboard pasteboardWithName:unique] retain];
        ASSERT_NE(board, nil);
        ASSERT_GE([board clearContents], 0);
        ASSERT_TRUE([board writeObjects:@[@"initial"]]);
      }
    }

    void TearDown() override {
      @autoreleasepool {
        [board releaseGlobally];
        [board release];
      }
    }

    /**
     * @brief Read the private clipboard.
     * @return Its current text.
     */
    std::string current() {
      @autoreleasepool {
        NSString *value = [board stringForType:NSPasteboardTypeString];
        return value ? std::string(value.UTF8String) : std::string {};
      }
    }
  };
}  // namespace

TEST_F(ClipboardMacOS, DisabledAndIdleNeverAccessClipboard) {
  service->poll();
  EXPECT_EQ(backend->revision_calls, 0);
  directions = 0;
  EXPECT_FALSE(service->subscribe(first));
  EXPECT_FALSE(service->set("client", first));
  service->poll();
  EXPECT_EQ(backend->reads, 0);
  EXPECT_EQ(backend->writes, 0);
  EXPECT_EQ(backend->revision_calls, 0);
}

TEST_F(ClipboardMacOS, InitialSnapshotChangesAndRepeatedSubscriptionsMatchWindows) {
  EXPECT_FALSE(service->subscribe({}));
  ASSERT_TRUE(service->subscribe(first));
  service->poll();
  ASSERT_TRUE(first->peek());
  EXPECT_EQ(first->pop()->text, "host");
  ASSERT_TRUE(service->subscribe(first));
  service->poll();
  EXPECT_FALSE(first->peek());
  EXPECT_EQ(backend->reads, 1);
  backend->text = "日本語 😀\r\n";
  ++backend->version;
  service->poll();
  ASSERT_TRUE(first->peek());
  EXPECT_EQ(first->pop()->text, "日本語 😀\r\n");
  ++backend->version;  // Same contents copied again.
  service->poll();
  EXPECT_FALSE(first->peek());
}

TEST_F(ClipboardMacOS, HostOnlyRejectsWritesAndClientOnlyNeverReadsHostContents) {
  directions = SS_CLIPBOARD_HOST_TO_CLIENT;
  ASSERT_TRUE(service->subscribe(first));
  EXPECT_FALSE(service->set("client", first));
  service->poll();
  ASSERT_TRUE(first->peek());
  EXPECT_EQ(first->pop()->text, "host");
  EXPECT_EQ(backend->writes, 0);
  service->unsubscribe(first);
  directions = SS_CLIPBOARD_CLIENT_TO_HOST;
  ASSERT_TRUE(service->subscribe(second));
  int reads = backend->reads;
  int revisions = backend->revision_calls;
  service->poll();
  EXPECT_FALSE(second->peek());
  ASSERT_TRUE(service->set("client", second));
  service->poll();
  EXPECT_EQ(backend->text, "client");
  EXPECT_EQ(backend->reads, reads);
  EXPECT_EQ(backend->revision_calls, revisions);
}

TEST_F(ClipboardMacOS, RemoteWritesSuppressEchoAndDoNotSwallowConcurrentLocalCopy) {
  ASSERT_TRUE(service->subscribe(first));
  ASSERT_TRUE(service->set("client", first));
  service->poll();
  EXPECT_EQ(backend->text, "client");
  EXPECT_FALSE(first->peek());
  backend->copy_during_write = "new host copy";
  ASSERT_TRUE(service->set("client two", first));
  service->poll();
  ASSERT_TRUE(first->peek());
  EXPECT_EQ(first->pop()->text, "new host copy");
}

TEST_F(ClipboardMacOS, OnlyOwnerCanWriteAndNewOwnerGetsFreshSnapshot) {
  ASSERT_TRUE(service->subscribe(first));
  EXPECT_FALSE(service->subscribe(second));
  EXPECT_FALSE(service->set("intruder", second));
  service->unsubscribe(second);
  ASSERT_TRUE(service->set("owner", first));
  service->unsubscribe(first);
  service->poll();
  EXPECT_EQ(backend->writes, 0);
  ASSERT_TRUE(service->subscribe(second));
  service->poll();
  EXPECT_FALSE(first->peek());
  ASSERT_TRUE(second->peek());
  EXPECT_EQ(second->pop()->text, "host");
  service->unsubscribe(second);
  EXPECT_FALSE(service->set("late", second));
  ASSERT_TRUE(service->subscribe(first));
  service->poll();
  ASSERT_TRUE(first->peek());
  EXPECT_EQ(first->pop()->text, "host");
}

TEST_F(ClipboardMacOS, LatestWriteRetriesForTwoSecondsWithoutPublishingOldHostText) {
  const auto start = platf::macos::clipboard_service_t::clock::time_point {};
  backend->fail_write = true;
  ASSERT_TRUE(service->subscribe(first));
  ASSERT_TRUE(service->set("old", first, start));
  service->poll(start);
  EXPECT_EQ(backend->writes, 1);
  EXPECT_EQ(backend->reads, 0);
  ASSERT_TRUE(service->set("latest", first, start + 250ms));
  service->poll(start + 500ms);
  EXPECT_EQ(backend->writes, 2);
  backend->fail_write = false;
  service->poll(start + 750ms);
  EXPECT_EQ(backend->text, "latest");
  EXPECT_FALSE(first->peek());
  backend->fail_write = true;
  ASSERT_TRUE(service->set("expired", first, start + 1s));
  service->poll(start + 3s);
  EXPECT_EQ(backend->writes, 3);  // Expired value was not written.
  backend->fail_write = false;
  service->poll(start + 4s);
  EXPECT_EQ(backend->text, "latest");
}

TEST_F(ClipboardMacOS, DisabledPolicyCancelsPendingWritesAndStillAllowsDisconnectCleanup) {
  ASSERT_TRUE(service->subscribe(first));
  ASSERT_TRUE(service->set("pending", first));
  directions = 0;
  service->poll();
  EXPECT_EQ(backend->revision_calls, 0);
  EXPECT_EQ(backend->writes, 0);
  service->unsubscribe(first);
  directions = 3;
  ASSERT_TRUE(service->subscribe(second));
  service->poll();
  EXPECT_EQ(backend->text, "host");
  EXPECT_TRUE(second->peek());
}

TEST_F(ClipboardMacOS, InvalidRemoteTextDoesNotReplaceCurrentClipboard) {
  ASSERT_TRUE(service->subscribe(first));
  for (const auto &text : {std::string {}, std::string("a\0b", 3), std::string("\xc0\x80", 2), std::string(SS_CLIPBOARD_TEXT_MAX + 1, 'a')}) {
    EXPECT_FALSE(service->set(text, first));
  }
  service->poll();
  EXPECT_EQ(backend->writes, 0);
  EXPECT_EQ(backend->text, "host");
  first->pop();
  ASSERT_TRUE(service->set(std::string(SS_CLIPBOARD_TEXT_MAX, 'a'), first));
  service->poll();
  EXPECT_EQ(backend->text.size(), SS_CLIPBOARD_TEXT_MAX);
  EXPECT_FALSE(first->peek());
}

TEST_F(ClipboardMacOS, EmptyContentAndDeniedReadAreNotRepeatedUntilRevisionChanges) {
  backend->text.clear();  // Native adapter also represents denied and non-text values as empty.
  ASSERT_TRUE(service->subscribe(first));
  service->poll();
  service->poll();
  EXPECT_EQ(backend->reads, 1);
  EXPECT_FALSE(first->peek());
  backend->text = "permitted after OS policy change";
  ++backend->version;
  service->poll();
  ASSERT_TRUE(first->peek());
  EXPECT_EQ(first->pop()->text, backend->text);
}

TEST_F(ClipboardMacOS, IpcFailuresAndQueueBackpressureRetryWithoutLosingSnapshot) {
  ASSERT_TRUE(service->subscribe(first));
  backend->fail_revision = true;
  service->poll();
  EXPECT_EQ(backend->reads, 0);
  backend->fail_revision = false;
  backend->fail_read = true;
  service->poll();
  EXPECT_FALSE(first->peek());
  backend->fail_read = false;
  service->poll();
  EXPECT_TRUE(first->peek());
  first->pop();
  first->stop();
  backend->text = "not queued";
  ++backend->version;
  service->poll();
  int reads = backend->reads;
  service->poll();
  EXPECT_EQ(backend->reads, reads + 1);
}

TEST_F(ClipboardMacOS, ReadResultCannotCrossDisconnectEvenWhenSameMailboxIsReused) {
  ASSERT_TRUE(service->subscribe(first));
  backend->on_read = [&] {
    service->unsubscribe(first);
    ASSERT_TRUE(service->subscribe(first));
  };
  service->poll();
  EXPECT_FALSE(first->peek());
  backend->text = "fresh session";
  ++backend->version;
  service->poll();
  ASSERT_TRUE(first->peek());
  EXPECT_EQ(first->pop()->text, "fresh session");
}

TEST_F(ClipboardMacOS, NewRemoteWriteAndRevokedDirectionInvalidateInFlightHostReads) {
  ASSERT_TRUE(service->subscribe(first));
  backend->on_read = [&] {
    EXPECT_TRUE(service->set("new client", first));
  };
  service->poll();
  EXPECT_FALSE(first->peek());
  service->poll();
  EXPECT_EQ(backend->text, "new client");
  EXPECT_FALSE(first->peek());
  backend->text = "not permitted";
  ++backend->version;
  backend->on_read = [&] {
    directions = SS_CLIPBOARD_CLIENT_TO_HOST;
  };
  service->poll();
  EXPECT_FALSE(first->peek());
}

TEST_F(ClipboardMacOS, BlockedReadDoesNotBlockDisconnectOrPublishAfterward) {
  ASSERT_TRUE(service->subscribe(first));
  std::promise<void> reading;
  std::promise<void> release;
  auto released = release.get_future().share();
  backend->on_read = [&] {
    reading.set_value();
    released.wait();
  };
  auto polling = std::async(std::launch::async, [&] {
    service->poll();
  });
  reading.get_future().wait();
  auto disconnect = std::async(std::launch::async, [&] {
    service->unsubscribe(first);
  });
  const auto status = disconnect.wait_for(500ms);
  release.set_value();
  disconnect.get();
  polling.get();
  EXPECT_EQ(status, std::future_status::ready);
  EXPECT_FALSE(first->peek());
}

TEST_F(ClipboardMacOSNative, NativeUnicodeRoundTripAndEchoSuppression) {
  @autoreleasepool {
    [board clearContents];
    ASSERT_TRUE([board writeObjects:@[@"Host 日本語 😀\r\n"]]);
    platf::macos::clipboard_service_t service(platf::macos::make_clipboard_backend(name), [] {
      return 3;
    },
                                              false);
    ASSERT_TRUE(service.subscribe(queue));
    service.poll();
    ASSERT_TRUE(queue->peek());
    EXPECT_EQ(queue->pop()->text, "Host 日本語 😀\r\n");
    ASSERT_TRUE(service.set("Client 日本語 😀\r\n", queue));
    service.poll();
    EXPECT_EQ(current(), "Client 日本語 😀\r\n");
    EXPECT_FALSE(queue->peek());
    service.unsubscribe(queue);
    EXPECT_FALSE(service.set("after disconnect", queue));
    service.poll();
    EXPECT_EQ(current(), "Client 日本語 😀\r\n");
  }
}

TEST_F(ClipboardMacOSNative, NativeBoundariesEmptyAndNonTextPreserveRemoteClipboard) {
  @autoreleasepool {
    auto adapter = platf::macos::make_clipboard_backend(name);
    const std::string maximum(SS_CLIPBOARD_TEXT_MAX, 'a');
    ASSERT_TRUE(adapter->write(maximum));
    auto snapshot = adapter->read();
    ASSERT_TRUE(snapshot);
    EXPECT_EQ(snapshot->text, maximum);
    EXPECT_FALSE(adapter->write(std::string(SS_CLIPBOARD_TEXT_MAX + 1, 'b')));
    EXPECT_FALSE(adapter->write(std::string("a\0b", 3)));
    EXPECT_FALSE(adapter->write("\xc0\x80"));
    EXPECT_FALSE(adapter->write(""));
    EXPECT_EQ(current(), maximum);
    for (NSString *value in @[[NSString stringWithUTF8String:std::string(SS_CLIPBOARD_TEXT_MAX + 1, 'b').c_str()], [@"日" stringByPaddingToLength:20000
                                                                                                                                       withString:@"日"
                                                                                                                                  startingAtIndex:0]]) {
      [board clearContents];
      ASSERT_TRUE([board writeObjects:@[value]]);
      snapshot = adapter->read();
      ASSERT_TRUE(snapshot);
      EXPECT_TRUE(snapshot->text.empty());
    }
    const unichar embedded_nul[] = {'a', 0, 'b'};
    NSString *with_nul = [NSString stringWithCharacters:embedded_nul length:3];
    [board clearContents];
    ASSERT_TRUE([board writeObjects:@[with_nul]]);
    snapshot = adapter->read();
    ASSERT_TRUE(snapshot);
    EXPECT_TRUE(snapshot->text.empty());
    [board clearContents];
    ASSERT_TRUE([board setData:[NSData dataWithBytes:"png" length:3] forType:NSPasteboardTypePNG]);
    snapshot = adapter->read();
    ASSERT_TRUE(snapshot);
    EXPECT_TRUE(snapshot->text.empty());
    [board clearContents];
    snapshot = adapter->read();
    ASSERT_TRUE(snapshot);
    EXPECT_TRUE(snapshot->text.empty());
  }
}

TEST_F(ClipboardMacOSNative, InvalidBoardNameFailsWithoutAccessingGeneralPasteboard) {
  auto adapter = platf::macos::make_clipboard_backend(std::string("\xc0\x80", 2));
  EXPECT_FALSE(adapter->revision());
  EXPECT_FALSE(adapter->read());
  EXPECT_FALSE(adapter->write("unchanged"));
  EXPECT_EQ(current(), "initial");
}

TEST_F(ClipboardMacOSNative, AutomaticWorkerPollsChangesAndStopsPromptly) {
  @autoreleasepool {
    const auto started = std::chrono::steady_clock::now();
    {
      platf::macos::clipboard_service_t service(platf::macos::make_clipboard_backend(name), [] {
        return 3;
      });
      ASSERT_TRUE(service.subscribe(queue));
      auto initial = queue->pop(3s);
      ASSERT_TRUE(initial);
      EXPECT_EQ(initial->text, "initial");
      ASSERT_TRUE(service.set("automatic 日本語 😀", queue));
      // A later host change proves automatic polling continues after applying the remote write.
      for (int i = 0; i < 100 && current() != "automatic 日本語 😀"; ++i) {
        std::this_thread::sleep_for(10ms);
      }
      ASSERT_EQ(current(), "automatic 日本語 😀");
      [board clearContents];
      ASSERT_TRUE([board writeObjects:@[@"new host"]]);
      auto next = queue->pop(3s);
      ASSERT_TRUE(next);
      EXPECT_EQ(next->text, "new host");
      service.unsubscribe(queue);
    }
    EXPECT_LT(std::chrono::steady_clock::now() - started, 7s);
  }
}

TEST_F(ClipboardMacOSNative, PlatformEntryPointsAutomaticallyShareOnlyTheOwningSession) {
  const auto saved = config::input.clipboard_mode;
  auto second = mail->queue<platf::clipboard_text_t>("second native");
  auto cleanup = util::fail_guard([&] {
    platf::clipboard_unsubscribe(queue);
    platf::clipboard_unsubscribe(second);
    config::input.clipboard_mode = saved;
  });
  EXPECT_FALSE(platf::macos::set_test_pasteboard_name(""));
  ASSERT_TRUE(platf::macos::set_test_pasteboard_name(name));
  config::input.clipboard_mode = "disabled";
  platf::clipboard_subscribe(queue);
  platf::clipboard_set("disabled", queue);
  platf::clipboard_unsubscribe(queue);
  EXPECT_EQ(current(), "initial");
  config::input.clipboard_mode = "bidirectional";
  platf::clipboard_subscribe(queue);
  EXPECT_FALSE(platf::macos::set_test_pasteboard_name("cannot replace a live board"));
  auto initial = queue->pop(3s);
  ASSERT_TRUE(initial);
  EXPECT_EQ(initial->text, "initial");
  platf::clipboard_set("platform 日本語 😀", queue);
  for (int i = 0; i < 100 && current() != "platform 日本語 😀"; ++i) {
    std::this_thread::sleep_for(10ms);
  }
  ASSERT_EQ(current(), "platform 日本語 😀");
  EXPECT_FALSE(queue->pop(300ms));
  platf::clipboard_subscribe(second);
  platf::clipboard_set("other session", second);
  platf::clipboard_unsubscribe(second);
  EXPECT_FALSE(second->pop(300ms));
  EXPECT_EQ(current(), "platform 日本語 😀");
  platf::clipboard_unsubscribe(queue);
  platf::clipboard_set("late write", queue);
  std::this_thread::sleep_for(300ms);
  EXPECT_EQ(current(), "platform 日本語 😀");
  config::input.clipboard_mode = "host_to_client";
  platf::clipboard_subscribe(second);
  auto fresh = second->pop(3s);
  ASSERT_TRUE(fresh);
  EXPECT_EQ(fresh->text, "platform 日本語 😀");
  platf::clipboard_set("wrong direction", second);
  std::this_thread::sleep_for(300ms);
  EXPECT_EQ(current(), "platform 日本語 😀");
}
#endif  // __APPLE__
