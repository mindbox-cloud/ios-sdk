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

    private func makeRequest(identifier: String = "test", deliveredUrl: String?) -> UNNotificationRequest {
        var userInfo = NotificationTestFixtures.currentFormatUserInfo(includeImageUrl: false)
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
}
