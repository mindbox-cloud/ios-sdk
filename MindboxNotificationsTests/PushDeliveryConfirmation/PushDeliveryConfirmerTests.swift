//
//  PushDeliveryConfirmerTests.swift
//  MindboxNotificationsTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
import UserNotifications
@_spi(Internal) @testable import MindboxNotifications

@Suite("Push delivery confirmation: sending, file and the push itself", .tags(.notifications, .pushDeliveryConfirmation))
struct PushDeliveryConfirmerTests {

    private func confirmation(host: String, receivedAt: Date = Date()) throws -> PushDeliveryConfirmation {
        PushDeliveryConfirmation(url: try #require(URL(string: "https://\(host)/delivered?id=42")), receivedAt: receivedAt)
    }

    // MARK: - Sender

    @Test("The sender makes one POST with the body {} and the SDK headers and returns the status code")
    func senderSendsRequest() async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(200))

        let statusCode = await PushDeliveryConfirmationSender.stubbed().send(try confirmation(host: host))

        let requests = PushDeliveryConfirmationStub.requests(to: host)
        #expect(statusCode == 200)
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.httpMethod == "POST")
        #expect(PushDeliveryConfirmationStub.body(of: request) == Data("{}".utf8))
        #expect(request.value(forHTTPHeaderField: "Mindbox-Integration") == "iOS-SDK")
        #expect(request.value(forHTTPHeaderField: "Mindbox-Integration-Version") == SDKVersionProvider.sdkVersion)
        #expect(request.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("mindbox.sdk/") == true)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json; charset=utf-8")
        #expect(request.url?.query?.hasPrefix("id=42&dateTimeOffset=") == true)
    }

    @Test("The sender returns the status code of any answer", arguments: [204, 400, 404, 429, 500, 503])
    func senderReturnsStatusCode(code: Int) async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(code))

        #expect(await PushDeliveryConfirmationSender.stubbed().send(try confirmation(host: host)) == code)
    }

    @Test("The sender follows a redirect and returns the status code of the final answer")
    func senderFollowsRedirect() async throws {
        let target = PushDeliveryConfirmationStub.makeHost(answering: .status(204))
        let host = PushDeliveryConfirmationStub.makeHost(answering: .redirect(to: "https://\(target)/elsewhere"))

        let statusCode = await PushDeliveryConfirmationSender.stubbed().send(try confirmation(host: host))

        #expect(statusCode == 204)
        #expect(PushDeliveryConfirmationStub.requests(to: target).count == 1)
    }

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

    @Test("Without an answer the sender returns nil")
    func senderReturnsNilWithoutAnswer() async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .failure(.notConnectedToInternet))

        #expect(await PushDeliveryConfirmationSender.stubbed().send(try confirmation(host: host)) == nil)
    }

    @Test("The sender waits for the answer for 3 seconds by default")
    func defaultTimeoutIsThreeSeconds() {
        #expect(PushDeliveryConfirmationSender.responseTimeout == 3)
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

    @Test("The status code decides the outcome", arguments: [
        (200, PushDeliveryConfirmer.Outcome.delivered), (204, .delivered), (299, .delivered),
        (300, .rejected), (301, .rejected), (302, .rejected), (399, .rejected),
        (400, .rejected), (404, .rejected), (410, .rejected), (428, .rejected), (430, .rejected), (499, .rejected),
        (429, .retry), (500, .retry), (503, .retry), (199, .retry), (600, .retry)
    ])
    func outcome(code: Int, expected: PushDeliveryConfirmer.Outcome) {
        #expect(PushDeliveryConfirmer.outcome(of: code) == expected)
    }

    @Test("No answer means another attempt")
    func outcomeWithoutAnswer() {
        #expect(PushDeliveryConfirmer.outcome(of: nil) == .retry)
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

    @Test("The first success removes the record and marks the success")
    func succeedsAtOnce() async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        let store = PushDeliveryConfirmationStore.temporary()
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0)

        await confirmer.start(try confirmation(host: host)).value

        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 1)
        #expect(store.fileNames == ["last-success"])
    }

    @Test("A success on the third attempt is still a success")
    func succeedsOnThirdAttempt() async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .sequence([.status(500), .status(500), .status(200)]))
        let store = PushDeliveryConfirmationStore.temporary()
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0)

        await confirmer.start(try confirmation(host: host)).value

        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 3)
        #expect(store.fileNames == ["last-success"])
    }

    @Test("Three failures hand the record over with the last answer", arguments: [429, 500, 503])
    func handsOver(code: Int) async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(code))
        let store = PushDeliveryConfirmationStore.temporary()
        let now = Date(timeIntervalSince1970: 1_800_000_010)
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0, now: { now })
        let confirmation = try confirmation(host: host)

        await confirmer.start(confirmation).value

        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 3)
        #expect(store.fileNames == [store.fileURL(for: confirmation, state: .released).lastPathComponent])
        let json = try jsonObject(at: store.fileURL(for: confirmation, state: .released))
        #expect(json["lastStatusCode"] as? Int == code)
        #expect(json["lastAttemptAt"] as? Int64 == 1_800_000_010_000)
    }

    @Test("A final refusal stops the attempts and removes the record", arguments: [400, 404])
    func refusalStops(code: Int) async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(code))
        let store = PushDeliveryConfirmationStore.temporary()
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0)

        await confirmer.start(try confirmation(host: host)).value

        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 1)
        #expect(store.fileNames.isEmpty)
    }

    @Test("K57: a 307 redirect repeats the POST with the body {} on the second host and the confirmation counts as delivered")
    func redirect307RepeatsPost() async throws {
        let target = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        let host = PushDeliveryConfirmationStub.makeHost(answering: .redirect(to: "https://\(target)/delivered?id=42", status: 307))
        let store = PushDeliveryConfirmationStore.temporary()
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0)

        await confirmer.start(try confirmation(host: host)).value

        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 1)
        let requests = PushDeliveryConfirmationStub.requests(to: target)
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.httpMethod == "POST")
        #expect(PushDeliveryConfirmationStub.body(of: request) == Data("{}".utf8))
        #expect(store.fileNames == ["last-success"])
    }

    @Test("K58: a 302 redirect goes to the second host with a GET and the confirmation counts as delivered")
    func redirect302ChangesToGet() async throws {
        let target = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        let host = PushDeliveryConfirmationStub.makeHost(answering: .redirect(to: "https://\(target)/delivered?id=42"))
        let store = PushDeliveryConfirmationStore.temporary()
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0)

        await confirmer.start(try confirmation(host: host)).value

        let requests = PushDeliveryConfirmationStub.requests(to: target)
        #expect(requests.count == 1)
        #expect(requests.first?.httpMethod == "GET")
        #expect(store.fileNames == ["last-success"])
    }

    @Test("K58: a 302 redirect to a host that answers 500 is a failure and the attempts go on")
    func redirectToFailingHostRetries() async throws {
        let target = PushDeliveryConfirmationStub.makeHost(answering: .status(500))
        let host = PushDeliveryConfirmationStub.makeHost(answering: .redirect(to: "https://\(target)/delivered?id=42"))
        let store = PushDeliveryConfirmationStore.temporary()
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0)
        let confirmation = try confirmation(host: host)

        await confirmer.start(confirmation).value

        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 3)
        #expect(PushDeliveryConfirmationStub.requests(to: target).count == 3)
        #expect(store.fileNames == [store.fileURL(for: confirmation, state: .released).lastPathComponent])
        let json = try jsonObject(at: store.fileURL(for: confirmation, state: .released))
        #expect(json["lastStatusCode"] as? Int == 500)
    }

    @Test("K59: a 302 without a new address makes one request, removes the record and does not repeat")
    func redirectWithoutLocationIsRefusal() async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(302))
        let store = PushDeliveryConfirmationStore.temporary()
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0)

        await confirmer.start(try confirmation(host: host)).value

        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 1)
        #expect(store.fileNames.isEmpty)
    }

    @Test("Three attempts without an answer hand the record over without a status code")
    func silenceHandsOver() async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .failure(.timedOut))
        let store = PushDeliveryConfirmationStore.temporary()
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0)
        let confirmation = try confirmation(host: host)

        await confirmer.start(confirmation).value

        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 3)
        #expect(store.fileNames == [store.fileURL(for: confirmation, state: .released).lastPathComponent])
        let json = try jsonObject(at: store.fileURL(for: confirmation, state: .released))
        #expect(json["lastStatusCode"] == nil)
        #expect(json["lastAttemptAt"] != nil)
    }

    @Test("The attempts start 3 seconds apart by default")
    func defaultAttemptIntervalIsThreeSeconds() {
        #expect(PushDeliveryConfirmer.attemptInterval == 3)
    }

    @Test("After a fast failure the next attempt waits for its time", arguments: [429, 500])
    func fastFailureWaitsForNextAttempt(code: Int) async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(code))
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

    @Test("A success or a final refusal is not followed by a wait", arguments: [200, 404])
    func closedConfirmationDoesNotWait(code: Int) async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(code))
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: PushDeliveryConfirmationStore.temporary(), attemptInterval: 30)
        let started = Date()

        await confirmer.start(try confirmation(host: host)).value

        #expect(Date().timeIntervalSince(started) < 15)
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

    @Test("The same push handled twice leaves one consistent record")
    func samePushTwiceLeavesOneConsistentRecord() async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(500))
        let store = PushDeliveryConfirmationStore.temporary()
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0)
        let confirmation = try confirmation(host: host)

        let first = confirmer.start(confirmation)
        let second = confirmer.start(confirmation)
        await first.value
        await second.value

        #expect(store.fileNames == [store.fileURL(for: confirmation, state: .released).lastPathComponent])
        let data = try Data(contentsOf: store.fileURL(for: confirmation, state: .released))
        let record = try JSONDecoder().decode(PushDeliveryConfirmationRecord.self, from: data)
        #expect(record.url == confirmation.url.absoluteString)
        #expect(record.lastStatusCode == 500)
    }

    @Test("Two pushes with the same URL that both fail leave two records, each with its own receive time")
    func sameUrlTwoFailedPushesLeaveTwoRecords() async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(500))
        let store = PushDeliveryConfirmationStore.temporary()
        let confirmer = PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0)
        let first = try confirmation(host: host, receivedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let second = try confirmation(host: host, receivedAt: Date(timeIntervalSince1970: 1_800_000_007))

        let firstTask = confirmer.start(first)
        let secondTask = confirmer.start(second)
        await firstTask.value
        await secondTask.value

        #expect(store.fileNames.sorted() == [
            store.fileURL(for: first, state: .released).lastPathComponent,
            store.fileURL(for: second, state: .released).lastPathComponent
        ].sorted())
        for (push, receivedAt) in [(first, Int64(1_800_000_000_000)), (second, Int64(1_800_000_007_000))] {
            let data = try Data(contentsOf: store.fileURL(for: push, state: .released))
            let record = try JSONDecoder().decode(PushDeliveryConfirmationRecord.self, from: data)
            #expect(record.receivedAt == receivedAt)
            #expect(record.url == push.url.absoluteString)
            #expect(record.lastStatusCode == 500)
        }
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

    @Test("The request is finished and the record is removed after the confirmer is released")
    func requestOutlivesConfirmer() async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        let store = PushDeliveryConfirmationStore.temporary()
        var confirmer: PushDeliveryConfirmer? = PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0)

        let sending = confirmer?.start(try confirmation(host: host))
        confirmer = nil
        await sending?.value

        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 1)
        #expect(store.fileNames == ["last-success"])
    }

    // MARK: - didReceive

    private func show(userInfo: [AnyHashable: Any], confirmer: PushDeliveryConfirmer) async -> UNNotificationContent {
        let service = MindboxNotificationService()
        service.deliveryConfirmer = confirmer
        let request = NotificationTestFixtures.makeRequest(userInfo: userInfo, title: "Test title", body: "Test description")
        return await withCheckedContinuation { continuation in
            service.didReceive(request) { continuation.resume(returning: $0) }
        }
    }

    private func userInfo(host: String?) -> [AnyHashable: Any] {
        var userInfo = NotificationTestFixtures.currentFormatUserInfo(includeImageUrl: false)
        if let host {
            userInfo["callbacks"] = ["deliveredUrl": "https://\(host)/delivered"]
        }
        return userInfo
    }

    @Test("didReceive confirms the delivery and then shows the push", arguments: [200, 404, 429, 500])
    func didReceiveConfirmsThenShows(code: Int) async {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(code))
        let store = PushDeliveryConfirmationStore.temporary()

        let content = await show(userInfo: userInfo(host: host), confirmer: PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0))

        let outcome = PushDeliveryConfirmer.outcome(of: code)
        #expect(PushDeliveryConfirmationStub.requests(to: host).count == (outcome == .retry ? 3 : 1))
        switch outcome {
        case .delivered:
            #expect(store.fileNames == ["last-success"])
        case .rejected:
            #expect(store.fileNames.isEmpty)
        case .retry:
            #expect(store.fileExtensions == ["json"])
        }
        #expect(content.title == "Test title")
        #expect(content.categoryIdentifier == Constants.categoryIdentifier)
    }

    @Test("didReceive shows the push when the confirmation gets no answer in time")
    func didReceiveShowsWithoutAnswer() async {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .silence)
        let store = PushDeliveryConfirmationStore.temporary()

        let content = await show(userInfo: userInfo(host: host), confirmer: PushDeliveryConfirmer(sender: .stubbed(timeout: 0.05), store: store, attemptInterval: 0))

        #expect(store.fileExtensions == ["json"])
        #expect(content.categoryIdentifier == Constants.categoryIdentifier)
    }

    @Test("didReceive sends nothing and writes nothing for a push without the delivered URL")
    func didReceiveWithoutUrl() async {
        let store = PushDeliveryConfirmationStore.temporary()

        let content = await show(userInfo: userInfo(host: nil), confirmer: PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0))

        #expect(store.fileNames.isEmpty)
        #expect(content.categoryIdentifier == Constants.categoryIdentifier)
    }

    @Test("didReceive reads the delivered URL of a push in the legacy format")
    func didReceiveLegacyFormat() async {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        var userInfo = NotificationTestFixtures.legacyFormatUserInfo()
        var aps = userInfo["aps"] as? [String: Any] ?? [:]
        aps["callbacks"] = ["deliveredUrl": "https://\(host)/delivered"]
        aps["imageUrl"] = nil
        userInfo["aps"] = aps

        _ = await show(userInfo: userInfo, confirmer: PushDeliveryConfirmer(sender: .stubbed(), store: nil, attemptInterval: 0))

        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 1)
    }
}
