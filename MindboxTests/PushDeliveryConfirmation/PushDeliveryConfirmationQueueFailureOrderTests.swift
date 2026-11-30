//
//  PushDeliveryConfirmationQueueFailureOrderTests.swift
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

@Suite("Push delivery confirmation queue: a failed record goes to the end")
struct PushDeliveryConfirmationQueueFailureOrderTests {
    private let folder: QueueTestFolder
    private let clock = QueueTestClock(now: Date(timeIntervalSince1970: 1_800_000_000))
    private let sender = QueueTestSender()
    private let base: Int64 = 1_800_000_000_000

    init() throws {
        folder = try QueueTestFolder()
    }

    private func makeQueue() -> PushDeliveryConfirmationQueue {
        makeTestQueue(folder: folder, sender: sender, clock: clock)
    }

    private func names(_ sender: QueueTestSender) -> [String] {
        sender.urls.map { String($0.split(separator: "=").last ?? "") }
    }

    @Test("an old record that answers 500 lets the newer one go first on the next pass")
    func newerGoesFirstAfterFailure() async throws {
        let old = try folder.write("a", receivedAt: base - 2000)
        let new = try folder.write("b", receivedAt: base - 1000)
        sender.enqueue(500, 200, 500)
        let queue = makeQueue()

        await queue.enableAndWait()

        #expect(names(sender) == ["a"])

        await clock.waitForSleeps(1)
        await queue.passAtNextAttempt(clock: clock)

        #expect(names(sender) == ["a", "b", "a"])
        #expect(!folder.exists(new))
        #expect(folder.exists(old))
    }

    @Test("two records that answer 500 alternate and the pause doubles for the whole queue")
    func alternateAndDouble() async throws {
        try folder.write("a", receivedAt: base - 2000)
        try folder.write("b", receivedAt: base - 1000)
        sender.enqueue(500, 500, 500)
        let queue = makeQueue()

        await queue.enableAndWait()
        await clock.waitForSleeps(1)
        for count in 2...3 {
            await queue.passAtNextAttempt(clock: clock)
            await clock.waitForSleeps(count)
        }

        #expect(names(sender) == ["a", "b", "a"])
        #expect(clock.sleeps == [10, 20, 40])
    }

    @Test("three records: the first fails once, the order of the requests follows the rule")
    func threeRecords() async throws {
        try folder.write("a", receivedAt: base - 3000)
        try folder.write("b", receivedAt: base - 2000)
        try folder.write("c", receivedAt: base - 1000)
        sender.enqueue(500, 500)
        let queue = makeQueue()

        await queue.enableAndWait()
        await clock.waitForSleeps(1)
        await queue.passAtNextAttempt(clock: clock)
        await clock.waitForSleeps(2)
        await queue.passAtNextAttempt(clock: clock)

        #expect(names(sender) == ["a", "b", "c", "a", "b"])
    }

    @Test("a 429 does not move the record: after the pause the same record goes first")
    func throttleKeepsPlace() async throws {
        try folder.write("a", receivedAt: base - 2000)
        try folder.write("b", receivedAt: base - 1000)
        sender.enqueue(429, 200, 200)
        let queue = makeQueue()

        await queue.enableAndWait()
        await clock.waitForSleeps(1)
        await queue.passAtNextAttempt(clock: clock)

        #expect(names(sender) == ["a", "a", "b"])
    }

    @Test("a record that failed as pending keeps its place at the end after it becomes json")
    func pendingBecomesJson() async throws {
        let released = try folder.write("a", receivedAt: base - 10_000_000)
        let pending = released.deletingPathExtension().appendingPathExtension(PushDeliveryConfirmationRecord.pendingExtension)
        try FileManager.default.moveItem(at: released, to: pending)
        try folder.write("c", receivedAt: base - 1000)
        sender.enqueue(500, 200, 200)
        let queue = makeQueue()

        await queue.enableAndWait()

        #expect(names(sender) == ["a"])

        try FileManager.default.moveItem(at: pending, to: released)
        await clock.waitForSleeps(1)
        await queue.passAtNextAttempt(clock: clock)

        #expect(names(sender) == ["a", "c", "a"])
    }

    @Test("a new queue on the same folder starts from the order of receipt")
    func restartForgetsFailures() async throws {
        try folder.write("a", receivedAt: base - 2000)
        try folder.write("b", receivedAt: base - 1000)
        sender.enqueue(500, 500)

        await makeQueue().enableAndWait()
        await makeQueue().enableAndWait()

        #expect(names(sender) == ["a", "a"])
    }

    @Test("the count is forgotten when the record is deleted")
    func forgottenOnDelete() async throws {
        try folder.write("a", receivedAt: base - 3000)
        try folder.write("b", receivedAt: base - 2000)
        sender.enqueue(500, 200, 200)
        let queue = makeQueue()

        await queue.enableAndWait()
        await clock.waitForSleeps(1)
        await queue.passAtNextAttempt(clock: clock)

        #expect(names(sender) == ["a", "b", "a"])

        try folder.write("a", receivedAt: base - 3000)
        try folder.write("b", receivedAt: base - 2000)
        await queue.pass()

        #expect(names(sender) == ["a", "b", "a", "a", "b"])
    }

    @Test("the count is forgotten when the record disappears from the folder")
    func forgottenOnDisappear() async throws {
        let first = try folder.write("a", receivedAt: base - 3000)
        try folder.write("b", receivedAt: base - 2000)
        sender.enqueue(500, 200)
        let queue = makeQueue()

        await queue.enableAndWait()
        await clock.waitForSleeps(1)
        try FileManager.default.removeItem(at: first)
        await queue.passAtNextAttempt(clock: clock)

        #expect(names(sender) == ["a", "b"])

        try folder.write("a", receivedAt: base - 3000)
        try folder.write("b", receivedAt: base - 2000)
        await queue.pass()

        #expect(names(sender) == ["a", "b", "a", "b"])
    }
}
