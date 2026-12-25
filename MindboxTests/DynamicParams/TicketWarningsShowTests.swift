//
//  TicketWarningsShowTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 21.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import Testing
@testable import Mindbox

@Suite("Ticket warnings in Inapp.Show", .serialized)
struct TicketWarningsShowTests {

    private final class TrackerSpy: InAppMessagesTrackerProtocol {
        private(set) var views: [(id: String, warnings: [InappShowWarning])] = []

        func trackView(id: String, timeToDisplay: String?, tags: [String: String]?, warnings: [InappShowWarning]) throws {
            views.append((id, warnings))
        }

        func trackClick(id: String, tags: [String: String]?) throws {}
    }

    private let presentationManagerMock = InAppPresentationManagerMock()
    private let tracker = TrackerSpy()
    private let scheduleManager: InappScheduleManager

    init() {
        TestConfiguration.configure()

        let budget = InappShowBudget(persistenceStorage: DI.injectOrFail(PersistenceStorage.self),
                                     trackingService: InAppTrackingServiceMock())
        scheduleManager = InappScheduleManager(
            presentationManager: presentationManagerMock,
            budget: budget,
            accountant: InappShowAccountant(tracker: tracker, budget: budget),
            failureManager: InappShowFailureManagerMock(),
            isInBackground: { false }
        )

        SessionTemporaryStorage.shared.erase()
    }

    // MARK: - Helpers

    private func inapp(warnings: [InappShowWarning]) -> InAppFormData {
        let content = InappFormVariantContent(background: ContentBackground(layers: []), elements: nil)
        return InAppFormData(inAppId: "1",
                             isPriority: false,
                             delayTime: nil,
                             imagesDict: [:],
                             firstImageValue: "",
                             content: .modal(ModalFormVariant(content: content)),
                             frequency: .unlimited,
                             tags: nil,
                             warnings: warnings)
    }

    private func startShow(_ inapp: InAppFormData) async {
        scheduleManager.scheduleInApp(inapp, processingDuration: 0)
        var time: TimeInterval?
        scheduleManager.queue.sync { time = self.scheduleManager.inappsByPresentationTime.keys.first }
        if let time {
            scheduleManager.showEligibleInapp(time)
        }
        scheduleManager.queue.sync {}
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    // MARK: - Tests

    @Test("Inapp.Show carries the warnings of the in-app", arguments: [
        [InappShowWarning(reason: .ticketProviderFailed, details: "NSURLErrorDomain -1004")],
        [InappShowWarning(reason: .ticketProviderTimeout, details: nil)],
        []
    ])
    func showCarriesWarnings(_ warnings: [InappShowWarning]) async {
        await startShow(inapp(warnings: warnings))
        presentationManagerMock.receivedOnPresent?()

        #expect(tracker.views.count == 1)
        #expect(tracker.views.first?.warnings == warnings)
    }

    @Test("A failed presentation of an in-app with warnings sends no Inapp.Show")
    func presentationFailed() async {
        await startShow(inapp(warnings: [InappShowWarning(reason: .ticketProviderTimeout, details: nil)]))
        presentationManagerMock.receivedOnError?(.webviewLoadFailed("timeout"))

        #expect(tracker.views.isEmpty)
    }

    @Test("Each outcome maps to its warnings",
          arguments: [
            (TicketOutcome.providerFailed(errorCode: "test 1"), [InappShowWarning(reason: .ticketProviderFailed, details: "test 1")]),
            (.timedOut, [InappShowWarning(reason: .ticketProviderTimeout, details: nil)]),
            (.ticket("dummy"), []),
            (.noTicket, []),
            (.noProvider, [])
          ])
    func mapping(outcome: TicketOutcome, expected: [InappShowWarning]) {
        #expect(InappShowWarning.warnings(for: outcome) == expected)
    }
}
