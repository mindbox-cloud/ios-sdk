//
//  PushDeliveryConfirmationQueueTestSenderTests.swift
//  MindboxTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation
import Testing
@_spi(Internal) @testable import Mindbox
#if SWIFT_PACKAGE
@_spi(Internal)
import MindboxShared
#endif

@Suite("Push delivery confirmation queue: the test sender")
struct PushDeliveryConfirmationQueueTestSenderTests {
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var raised = false

        var isRaised: Bool {
            lock.withLock { raised }
        }

        func raise() {
            lock.withLock { raised = true }
        }
    }

    @Test(
        "a release right after waitForCalls is never lost",
        arguments: [QueueTestSender.Reply.hold, .holdIgnoringCancellation]
    )
    func releaseRightAfterWaitForCalls(reply: QueueTestSender.Reply) async throws {
        let confirmation = try #require(
            PushDeliveryConfirmation(deliveredUrl: QueueTestFolder.url("a"), receivedAt: Date(timeIntervalSince1970: 1_800_000_000))
        )
        for iteration in 0..<2000 {
            let sender = QueueTestSender(reply)
            let sending = Task { await sender.send(confirmation, sentAt: Date(timeIntervalSince1970: 1_800_000_001)) }
            await sender.waitForCalls(1)
            sender.release(200 + iteration % 2)
            let timedOut = Flag()
            let watchdog = Task {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { return }
                timedOut.raise()
                sender.release(nil)
                sending.cancel()
            }
            let answer = await sending.value
            watchdog.cancel()
            guard !timedOut.isRaised else {
                Issue.record("The release was lost at iteration \(iteration)")
                return
            }
            #expect(answer == 200 + iteration % 2)
        }
    }
}
