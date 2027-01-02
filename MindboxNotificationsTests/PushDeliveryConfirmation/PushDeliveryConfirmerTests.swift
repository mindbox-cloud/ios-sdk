//
//  PushDeliveryConfirmerTests.swift
//  MindboxNotificationsTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
@_spi(Internal) @testable import MindboxNotifications

@Suite("Push delivery confirmation: attempts and the record on disk", .tags(.notifications, .pushDeliveryConfirmation))
struct PushDeliveryConfirmerTests {

    private func confirmation(host: String, receivedAt: Date = Date()) throws -> PushDeliveryConfirmation {
        PushDeliveryConfirmation(url: try #require(URL(string: "https://\(host)/delivered?id=42")), receivedAt: receivedAt)
    }

    // MARK: - Sender

    // FIXME: Takes 6 s of real time. Let PushDeliveryConfirmationSender.init build its URLSessionConfiguration
    // in an internal static function, then check timeoutIntervalForResource here instead of waiting for it.
    @Test("The time limit covers the whole redirect chain, the redirect hop gets no fresh time")
    func timeoutCoversRedirectChain() async throws {
        let target = PushDeliveryConfirmationStub.makeHost(answering: .silence)
        let host = PushDeliveryConfirmationStub.makeHost(
            answering: .redirect(to: "https://\(target)/elsewhere", status: 307, after: 3)
        )
        let started = Date()

        let statusCode = await PushDeliveryConfirmationSender.stubbed(timeout: 6).send(try confirmation(host: host))

        let elapsed = Date().timeIntervalSince(started)
        #expect(statusCode == nil)
        #expect(PushDeliveryConfirmationStub.requests(to: target).count == 1)
        #expect(elapsed < 9)
    }

    @Test("The sender stops waiting when the time is over")
    func senderStopsWaiting() async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .silence)
        let started = Date()

        let statusCode = await PushDeliveryConfirmationSender.stubbed(timeout: 0.3).send(try confirmation(host: host))

        #expect(statusCode == nil)
        #expect(Date().timeIntervalSince(started) < 30)
    }

    // MARK: - Confirmer

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        var value: Int { lock.withLock { count } }

        func increment() { lock.withLock { count += 1 } }
    }

    private func jsonObject(at url: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func offsets(to host: String) -> [Int64] {
        PushDeliveryConfirmationStub.requests(to: host).compactMap { request in
            request.url?.query?.components(separatedBy: "&").last?.components(separatedBy: "=").last.flatMap { Int64($0) }
        }
    }

    @Test("The file is on disk before the request is answered")
    func fileIsWrittenBeforeRequest() async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .silence)
        let store = PushDeliveryConfirmationStore.temporary()
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0)
        let confirmation = try confirmation(host: host)

        let sending = confirmer.start(confirmation)

        #expect(store.fileNames == [store.fileURL(for: confirmation, state: .pending).lastPathComponent])
        sending.cancel()
        await sending.value
    }

    @Test("A success on the third attempt is a success: nothing is left for the app but the time of it")
    func succeedsOnThirdAttempt() async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .sequence([.status(500), .status(500), .status(200)]))
        let store = PushDeliveryConfirmationStore.temporary()
        let now = Date(timeIntervalSince1970: 1_800_000_000.5)
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0, now: { now })

        await confirmer.start(try confirmation(host: host)).value

        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 3)
        #expect(store.fileNames == ["last-success"])
        #expect(try String(contentsOf: store.directory.appendingPathComponent("last-success"), encoding: .utf8) == "1800000000500")
    }

    @Test("Three failures hand the record over with the last answer", arguments: [429, 500, nil])
    func handsOver(code: Int?) async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: code.map { .status($0) } ?? .failure(.timedOut))
        let store = PushDeliveryConfirmationStore.temporary()
        let now = Date(timeIntervalSince1970: 1_800_000_010)
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0, now: { now })
        let confirmation = try confirmation(host: host, receivedAt: Date(timeIntervalSince1970: 1_800_000_000.5))

        await confirmer.start(confirmation).value

        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 3)
        #expect(store.fileNames == [store.fileURL(for: confirmation, state: .released).lastPathComponent])
        let json = try jsonObject(at: store.fileURL(for: confirmation, state: .released))
        #expect(json["version"] as? Int == 1)
        #expect(json["url"] as? String == "https://\(host)/delivered?id=42")
        #expect(json["receivedAt"] as? Int64 == 1_800_000_000_500)
        #expect(json["lastStatusCode"] as? Int == code)
        #expect(json["lastAttemptAt"] as? Int64 == 1_800_000_010_000)
    }

    @Test("A push is held for 9 seconds at most when the server does not answer")
    func pushIsHeldForNineSecondsAtMost() {
        let lastAttemptStartsAt = Double(PushDeliveryConfirmer.maxAttempts - 1) * PushDeliveryConfirmer.attemptInterval
        #expect(lastAttemptStartsAt + PushDeliveryConfirmationSender.responseTimeout == 9)
    }

    @Test("After a fast failure the next attempt waits for its time")
    func fastFailureWaitsForNextAttempt() async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(500))
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: PushDeliveryConfirmationStore.temporary(), attemptInterval: 0.5)
        let started = Date()

        await confirmer.start(try confirmation(host: host)).value

        let elapsed = Date().timeIntervalSince(started)
        let offsets = offsets(to: host)
        try #require(offsets.count == 3)
        #expect(offsets[1] >= 450)
        #expect(offsets[2] >= 950)
        #expect(elapsed >= 0.9)
    }

    // FIXME: Takes 5 s of real time. Inject the clock and the pause of PushDeliveryConfirmer (wait(until:), monotonicTime())
    // through its init, the way now is, then move the time by hand here.
    @Test("After an attempt that used up its time the next one goes at once")
    func slowFailureDoesNotAddPause() async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .sequence([.delayedStatus(500, after: 5.1), .status(200)]))
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: PushDeliveryConfirmationStore.temporary(), attemptInterval: 5)

        await confirmer.start(try confirmation(host: host)).value

        let offsets = offsets(to: host)
        try #require(offsets.count == 2)
        #expect(offsets[1] - offsets[0] < 10_000)
    }

    @Test("A confirmed or a refused delivery ends at once and leaves the app nothing to send", arguments: [(200, ["last-success"]), (404, [])])
    func closedDeliveryEndsAtOnce(code: Int, files: [String]) async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(code))
        let store = PushDeliveryConfirmationStore.temporary()
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 30)
        let started = Date()

        await confirmer.start(try confirmation(host: host)).value

        #expect(Date().timeIntervalSince(started) < 15)
        #expect(store.fileNames == files)
    }

    @Test("Every attempt recomputes dateTimeOffset from the receive time")
    func offsetGrows() async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .delayedStatus(500, after: 0.05))
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: PushDeliveryConfirmationStore.temporary(), attemptInterval: 0)

        await confirmer.start(try confirmation(host: host, receivedAt: Date().addingTimeInterval(-5))).value

        let offsets = offsets(to: host)
        try #require(offsets.count == 3)
        #expect(offsets[0] >= 5000)
        #expect(offsets[2] >= offsets[0] + 90)
    }

    @Test("Without a store the confirmer still tries three times")
    func withoutStoreStillTriesThreeTimes() async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(500))
        let completions = Counter()
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: nil, attemptInterval: 0)

        await confirmer.start(try confirmation(host: host)) { completions.increment() }.value

        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 3)
        #expect(completions.value == 1)
    }

    @Test("The record of an earlier failed push survives a later successful push with the same URL")
    func earlierRecordSurvivesLaterSuccess() async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(500))
        let store = PushDeliveryConfirmationStore.temporary()
        let earlier = try confirmation(host: host, receivedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let later = try confirmation(host: host, receivedAt: Date(timeIntervalSince1970: 1_800_000_007))
        await PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0).start(earlier).value
        let earlierBytes = try Data(contentsOf: store.fileURL(for: earlier, state: .released))
        PushDeliveryConfirmationStub.setAnswer(.status(204), for: host)

        await PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0).start(later).value

        #expect(store.fileNames.sorted() == [store.fileURL(for: earlier, state: .released).lastPathComponent, "last-success"].sorted())
        #expect(try Data(contentsOf: store.fileURL(for: earlier, state: .released)) == earlierBytes)
    }
}
