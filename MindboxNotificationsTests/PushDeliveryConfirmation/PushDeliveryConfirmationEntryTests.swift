//
//  PushDeliveryConfirmationEntryTests.swift
//  MindboxNotificationsTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
import UserNotifications
@_spi(Internal) @testable import MindboxNotifications

@Suite("Push delivery confirmation: one entry point for the series", .tags(.notifications, .pushDeliveryConfirmation))
struct PushDeliveryConfirmationEntryTests {

    private func makeService(store: PushDeliveryConfirmationStore) -> MindboxNotificationService {
        let service = MindboxNotificationService()
        service.deliveryRegistry = PushDeliveryConfirmationRegistry()
        service.deliveryConfirmer = PushDeliveryConfirmer(sender: .stubbed(), store: store, attemptInterval: 0)
        return service
    }

    private func makeRequest(identifier: String = "test", deliveredUrl: String?, includeImageUrl: Bool = false) -> UNNotificationRequest {
        var userInfo = NotificationTestFixtures.currentFormatUserInfo(includeImageUrl: includeImageUrl)
        if let deliveredUrl {
            userInfo["callbacks"] = ["deliveredUrl": deliveredUrl]
        }
        let content = NotificationTestFixtures.makeContent(userInfo: userInfo, title: "Test title", body: "Test description")
        return UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    }

    private func currentMillisecond() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded())
    }

    private func waitForNextMillisecond(after millisecond: Int64) {
        while currentMillisecond() == millisecond {}
    }

    private func pushDelivered<Snapshot>(
        _ request: UNNotificationRequest,
        via service: MindboxNotificationService,
        calls: CallCounter = CallCounter(),
        observing observe: @escaping () -> Snapshot
    ) async -> Snapshot {
        await withCheckedContinuation { continuation in
            service.pushDelivered(request) {
                if calls.record() == 1 {
                    continuation.resume(returning: observe())
                }
            }
        }
    }

    @Test("A new service uses the shared registry")
    func newServiceUsesSharedRegistry() {
        #expect(MindboxNotificationService().deliveryRegistry === PushDeliveryConfirmationRegistry.shared)
    }

    @Test("A push without a usable delivered URL starts nothing and writes nothing", arguments: [nil, "http://example.com/delivered"])
    func noConfirmationStartsNothing(deliveredUrl: String?) {
        let store = PushDeliveryConfirmationStore.temporary()
        let service = makeService(store: store)

        let task = service.startDeliveryConfirmation(for: makeRequest(deliveredUrl: deliveredUrl))

        #expect(task == nil)
        #expect(store.fileNames.isEmpty)
    }

    @Test("Starting twice for the same push runs one series")
    func startingTwiceRunsOneSeries() async {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(500))
        let store = PushDeliveryConfirmationStore.temporary()
        let service = makeService(store: store)
        let request = makeRequest(deliveredUrl: "https://\(host)/delivered")

        let first = service.startDeliveryConfirmation(for: request)
        let second = service.startDeliveryConfirmation(for: request)
        await first?.value
        await second?.value

        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 3)
        #expect(store.fileExtensions == ["json"])
    }

    @Test("didReceive twice for the same push runs one series")
    func didReceiveTwiceRunsOneSeries() async {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(500))
        let store = PushDeliveryConfirmationStore.temporary()
        let service = makeService(store: store)
        let request = makeRequest(deliveredUrl: "https://\(host)/delivered")

        service.didReceive(request) { _ in }
        service.didReceive(request) { _ in }
        await service.startDeliveryConfirmation(for: request)?.value

        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 3)
        #expect(store.fileExtensions == ["json"])
    }

    @Test("Two pushes with the same address run two series")
    func differentIdentifiersRunTwoSeries() async {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(500))
        let store = PushDeliveryConfirmationStore.temporary()
        let service = makeService(store: store)

        let first = service.startDeliveryConfirmation(for: makeRequest(identifier: "first", deliveredUrl: "https://\(host)/delivered"))
        waitForNextMillisecond(after: currentMillisecond())
        let second = service.startDeliveryConfirmation(for: makeRequest(identifier: "second", deliveredUrl: "https://\(host)/delivered"))
        await first?.value
        await second?.value

        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 6)
        #expect(store.fileExtensions == ["json", "json"])
    }

    @Test("One identifier with two addresses runs a series for each address")
    func differentAddressesRunTwoSeries() async {
        let firstHost = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        let secondHost = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        let service = makeService(store: PushDeliveryConfirmationStore.temporary())

        let first = service.startDeliveryConfirmation(for: makeRequest(deliveredUrl: "https://\(firstHost)/delivered"))
        let second = service.startDeliveryConfirmation(for: makeRequest(deliveredUrl: "https://\(secondHost)/delivered"))
        await first?.value
        await second?.value

        #expect(PushDeliveryConfirmationStub.requests(to: firstHost).count == 1)
        #expect(PushDeliveryConfirmationStub.requests(to: secondHost).count == 1)
    }

    @Test("didReceive after an earlier start waits for that series and shows the push")
    func didReceiveJoinsEarlierSeries() async {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        let service = makeService(store: PushDeliveryConfirmationStore.temporary())
        let request = makeRequest(deliveredUrl: "https://\(host)/delivered")

        _ = service.startDeliveryConfirmation(for: request)
        let received: UNNotificationContent = await withCheckedContinuation { continuation in
            service.didReceive(request) { continuation.resume(returning: $0) }
        }

        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 1)
        #expect(received.title == "Test title")
        #expect(received.body == "Test description")
        #expect(received.categoryIdentifier == Constants.categoryIdentifier)
    }

    @Test("pushDelivered(_:completion:) with a 200 answer sends one POST and calls completion after the success is marked")
    func pushDeliveredCompletesAfterSuccess() async {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        let store = PushDeliveryConfirmationStore.temporary()
        let service = makeService(store: store)
        let calls = CallCounter()

        let atCompletion = await pushDelivered(makeRequest(deliveredUrl: "https://\(host)/delivered"), via: service, calls: calls) {
            (requests: PushDeliveryConfirmationStub.requests(to: host), files: store.fileNames)
        }

        #expect(atCompletion.requests.map(\.httpMethod) == ["POST"])
        #expect(atCompletion.files == ["last-success"])
        #expect(calls.count == 1)
    }

    @Test("pushDelivered(_:completion:) with a 500 answer calls completion after the third attempt hands the record over")
    func pushDeliveredCompletesAfterHandOver() async throws {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(500))
        let store = PushDeliveryConfirmationStore.temporary()
        let service = makeService(store: store)
        let calls = CallCounter()

        let atCompletion = await pushDelivered(makeRequest(deliveredUrl: "https://\(host)/delivered"), via: service, calls: calls) {
            (requests: PushDeliveryConfirmationStub.requests(to: host).count, files: store.fileNames)
        }

        #expect(atCompletion.requests == 3)
        #expect(atCompletion.files.map { ($0 as NSString).pathExtension } == ["json"])
        let file = try #require(atCompletion.files.first)
        let data = try Data(contentsOf: store.directory.appendingPathComponent(file))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["lastStatusCode"] as? Int == 500)
        #expect(calls.count == 1)
    }

    @Test("pushDelivered(_:completion:) with a 404 answer stops after one request and leaves no record")
    func pushDeliveredCompletesAfterRefusal() async {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(404))
        let store = PushDeliveryConfirmationStore.temporary()
        let service = makeService(store: store)
        let calls = CallCounter()

        let atCompletion = await pushDelivered(makeRequest(deliveredUrl: "https://\(host)/delivered"), via: service, calls: calls) {
            (requests: PushDeliveryConfirmationStub.requests(to: host).count, files: store.fileNames)
        }

        #expect(atCompletion.requests == 1)
        #expect(atCompletion.files.isEmpty)
        #expect(calls.count == 1)
    }

    @Test("pushDelivered(_:completion:) with nothing to confirm calls completion before it returns", arguments: [nil, "http"])
    func pushDeliveredWithoutConfirmationCompletesAtOnce(scheme: String?) {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        let store = PushDeliveryConfirmationStore.temporary()
        let service = makeService(store: store)
        let calls = CallCounter()

        service.pushDelivered(makeRequest(deliveredUrl: scheme.map { "\($0)://\(host)/delivered" })) {
            calls.record()
        }

        #expect(calls.count == 1)
        #expect(PushDeliveryConfirmationStub.requests(to: host).isEmpty)
        #expect(store.fileNames.isEmpty)
    }

    @Test("pushDelivered(_:completion:) without a store sends the request and calls completion")
    func pushDeliveredWithoutStore() async {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        let service = MindboxNotificationService()
        service.deliveryRegistry = PushDeliveryConfirmationRegistry()
        service.deliveryConfirmer = PushDeliveryConfirmer(sender: .stubbed(), store: nil, attemptInterval: 0)
        let calls = CallCounter()

        let requests = await pushDelivered(makeRequest(deliveredUrl: "https://\(host)/delivered"), via: service, calls: calls) {
            PushDeliveryConfirmationStub.requests(to: host).count
        }

        #expect(requests == 1)
        #expect(calls.count == 1)
    }

    @Test("Five pushDelivered(_:completion:) calls for one push run one series and call each completion once")
    func pushDeliveredFiveTimesRunsOneSeries() async {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(500))
        let store = PushDeliveryConfirmationStore.temporary()
        let service = makeService(store: store)
        let request = makeRequest(deliveredUrl: "https://\(host)/delivered")
        let calls = (0..<5).map { _ in CallCounter() }

        await withCheckedContinuation { continuation in
            let remaining = Countdown(5) { continuation.resume() }
            for counter in calls {
                service.pushDelivered(request) {
                    counter.record()
                    remaining.tick()
                }
            }
        }

        #expect(calls.map(\.count) == [1, 1, 1, 1, 1])
        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 3)
        #expect(store.fileExtensions == ["json"])
    }

    @Test("pushDelivered(_:completion:) before didReceive with an image runs one series and shows the push with the image once")
    func pushDeliveredThenDidReceiveWithImage() async {
        StubURLProtocol.reset()
        StubURLProtocol.stubResponseData = NotificationTestFixtures.tinyPNGData()
        URLProtocol.registerClass(StubURLProtocol.self)
        defer {
            URLProtocol.unregisterClass(StubURLProtocol.self)
            StubURLProtocol.reset()
        }

        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        let service = makeService(store: PushDeliveryConfirmationStore.temporary())
        let request = makeRequest(deliveredUrl: "https://\(host)/delivered", includeImageUrl: true)
        let completions = CallCounter()
        let handlers = CallCounter()
        let received = ContentBox()

        await withCheckedContinuation { continuation in
            let remaining = Countdown(2) { continuation.resume() }
            service.pushDelivered(request) {
                completions.record()
                remaining.tick()
            }
            service.didReceive(request) { content in
                handlers.record()
                received.content = content
                remaining.tick()
            }
        }

        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 1)
        #expect(completions.count == 1)
        #expect(handlers.count == 1)
        #expect(received.content?.attachments.count == 1)
    }

    @Test("pushDelivered(_:completion:) after didReceive joins its series")
    func didReceiveThenPushDelivered() async {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        let service = makeService(store: PushDeliveryConfirmationStore.temporary())
        let request = makeRequest(deliveredUrl: "https://\(host)/delivered")
        let calls = CallCounter()

        service.didReceive(request) { _ in }
        let requests = await pushDelivered(request, via: service, calls: calls) {
            PushDeliveryConfirmationStub.requests(to: host).count
        }

        #expect(requests == 1)
        #expect(calls.count == 1)
    }

    @Test("pushDelivered(_:completion:) through two services with one registry runs one series")
    func twoServicesShareOneSeries() async {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(500))
        let store = PushDeliveryConfirmationStore.temporary()
        let first = makeService(store: store)
        let second = makeService(store: store)
        second.deliveryRegistry = first.deliveryRegistry
        let request = makeRequest(deliveredUrl: "https://\(host)/delivered")
        let calls = [CallCounter(), CallCounter()]

        await withCheckedContinuation { continuation in
            let remaining = Countdown(2) { continuation.resume() }
            for (service, counter) in zip([first, second], calls) {
                service.pushDelivered(request) {
                    counter.record()
                    remaining.tick()
                }
            }
        }

        #expect(calls.map(\.count) == [1, 1])
        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 3)
        #expect(store.fileExtensions == ["json"])
    }

    @Test("pushDelivered(_:completion:) after a finished series sends nothing and calls completion")
    func pushDeliveredAfterFinishedSeries() async {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        let service = makeService(store: PushDeliveryConfirmationStore.temporary())
        let request = makeRequest(deliveredUrl: "https://\(host)/delivered")
        let calls = CallCounter()

        _ = await pushDelivered(request, via: service) {}
        let requests = await pushDelivered(request, via: service, calls: calls) {
            PushDeliveryConfirmationStub.requests(to: host).count
        }

        #expect(requests == 1)
        #expect(calls.count == 1)
    }

    @Test("pushDelivered(_:completion:) from 20 threads at once runs one series and calls every completion")
    func pushDeliveredFromManyThreads() async {
        let host = PushDeliveryConfirmationStub.makeHost(answering: .status(200))
        nonisolated(unsafe) let service = makeService(store: PushDeliveryConfirmationStore.temporary())
        nonisolated(unsafe) let request = makeRequest(deliveredUrl: "https://\(host)/delivered")
        let calls = CallCounter()

        await withCheckedContinuation { continuation in
            let remaining = Countdown(20) { continuation.resume() }
            DispatchQueue.concurrentPerform(iterations: 20) { _ in
                service.pushDelivered(request) {
                    calls.record()
                    remaining.tick()
                }
            }
        }

        #expect(calls.count == 20)
        #expect(PushDeliveryConfirmationStub.requests(to: host).count == 1)
    }

    @Test("A foreign service type gets pushDelivered(_:completion:) that calls completion")
    func foreignServiceCallsCompletion() {
        let service = ForeignNotificationService()
        let calls = CallCounter()

        service.pushDelivered(makeRequest(deliveredUrl: nil)) {
            calls.record()
        }

        #expect(calls.count == 1)
    }

    @Test("pushDelivered(_:completion:) is reachable from Objective-C")
    func pushDeliveredIsReachableFromObjectiveC() {
        #expect(MindboxNotificationService().responds(to: NSSelectorFromString("pushDelivered:completion:")))
    }
}

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    var count: Int {
        lock.withLock { calls }
    }

    @discardableResult
    func record() -> Int {
        lock.withLock {
            calls += 1
            return calls
        }
    }
}

private final class Countdown: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: Int
    private let onZero: () -> Void

    init(_ count: Int, onZero: @escaping () -> Void) {
        remaining = count
        self.onZero = onZero
    }

    func tick() {
        let reachedZero = lock.withLock {
            remaining -= 1
            return remaining == 0
        }
        if reachedZero {
            onZero()
        }
    }
}

private final class ContentBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: UNNotificationContent?

    var content: UNNotificationContent? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

private struct ForeignNotificationService: MindboxNotificationServiceProtocol {
    var contentHandler: ((UNNotificationContent) -> Void)?
    var bestAttemptContent: UNMutableNotificationContent?

    func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {}

    func serviceExtensionTimeWillExpire() {}

    func pushDelivered(_ request: UNNotificationRequest) {}

    func isMindboxPush(userInfo: [AnyHashable: Any]) -> Bool { false }

    func getMindboxPushData(userInfo: [AnyHashable: Any]) -> MBPushNotification? { nil }
}
