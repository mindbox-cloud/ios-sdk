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

    private let ticketSpy = TicketServiceSpy()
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
            ticketService: ticketSpy,
            isInBackground: { false }
        )

        SessionTemporaryStorage.shared.erase()
    }

    // MARK: - Helpers

    private func inapp(id: String, required: Bool? = nil) -> InAppFormData {
        let strategy = required.map { required -> DynamicParamsLoadingStrategy in
            let json = """
            { "$type": "ByOperationLoadingStrategy", "ticket": { "required": \(required), "timeout": "00:00:02" } }
            """
            return try! JSONDecoder().decode(DynamicParamsLoadingStrategy.self, from: Data(json.utf8))
        }
        let layer = WebviewContentBackgroundLayer(baseUrl: "https://inapp.local/popup",
                                                  contentUrl: "https://mindbox.ru/c.html",
                                                  params: [:],
                                                  dynamicParamsLoadingStrategy: strategy)
        let layers: [ContentBackgroundLayer] = strategy == nil ? [] : [.webview(layer)]
        let content = InappFormVariantContent(background: ContentBackground(layers: layers), elements: nil)
        return InAppFormData(inAppId: id,
                             isPriority: false,
                             delayTime: nil,
                             imagesDict: [:],
                             firstImageValue: "",
                             content: .modal(ModalFormVariant(content: content)),
                             frequency: .unlimited,
                             tags: nil)
    }

    private func awaitMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func startShow(_ inapp: InAppFormData) async {
        scheduleManager.scheduleInApp(inapp, processingDuration: 0)
        await showScheduled()
    }

    private func showScheduled() async {
        var time: TimeInterval?
        scheduleManager.queue.sync { time = self.scheduleManager.inappsByPresentationTime.keys.first }
        if let time {
            scheduleManager.showEligibleInapp(time)
        }
        scheduleManager.queue.sync {}
        await awaitMainQueue()
    }

    private func goToBackground() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                self.scheduleManager.holdInappAwaitingTicket()
                continuation.resume()
            }
        }
        scheduleManager.queue.sync {}
    }

    private func showAfterTicket(_ outcome: TicketOutcome) async {
        await startShow(inapp(id: "1", required: true))
        ticketSpy.answerAll(with: outcome)
        await awaitMainQueue()
        presentationManagerMock.receivedOnPresent?()
    }

    // MARK: - Tests

    @Test("A rejected ticket request puts ticket_provider_failed with the error domain and code into Inapp.Show")
    func providerFailed() async {
        await showAfterTicket(.providerFailed(errorCode: "NSURLErrorDomain -1004"))

        #expect(tracker.views.count == 1)
        #expect(tracker.views.first?.warnings == [InappShowWarning(reason: .ticketProviderFailed, details: "NSURLErrorDomain -1004")])
    }

    @Test("A timed out ticket request puts ticket_provider_timeout into Inapp.Show")
    func timedOut() async {
        await showAfterTicket(.timedOut)

        #expect(tracker.views.count == 1)
        #expect(tracker.views.first?.warnings == [InappShowWarning(reason: .ticketProviderTimeout, details: nil)])
    }

    @Test("A ticket, no ticket or no provider sends Inapp.Show without warnings",
          arguments: [TicketOutcome.ticket("dummy"), .noTicket, .noProvider])
    func noWarnings(outcome: TicketOutcome) async {
        await showAfterTicket(outcome)

        #expect(tracker.views.count == 1)
        #expect(tracker.views.first?.warnings == [])
    }

    @Test("A strategy without a required ticket sends Inapp.Show without warnings")
    func ticketNotRequired() async {
        await startShow(inapp(id: "1", required: false))
        presentationManagerMock.receivedOnPresent?()

        #expect(ticketSpy.timeouts.isEmpty)
        #expect(tracker.views.count == 1)
        #expect(tracker.views.first?.warnings == [])
    }

    @Test("An ordinary in-app sends Inapp.Show without warnings")
    func ordinaryInapp() async {
        await startShow(inapp(id: "1"))
        presentationManagerMock.receivedOnPresent?()

        #expect(tracker.views.count == 1)
        #expect(tracker.views.first?.warnings == [])
    }

    @Test("A failed presentation after the provider failure sends no Inapp.Show")
    func presentationFailed() async {
        await startShow(inapp(id: "1", required: true))
        ticketSpy.answerAll(with: .providerFailed(errorCode: "NSURLErrorDomain -1004"))
        await awaitMainQueue()
        presentationManagerMock.receivedOnError?(.webviewLoadFailed("timeout"))

        #expect(tracker.views.isEmpty)
    }

    @Test("After a return from the background Inapp.Show carries only the outcome of the last ticket request",
          arguments: [
            (TicketOutcome.timedOut, [InappShowWarning(reason: .ticketProviderTimeout, details: nil)]),
            (.ticket("dummy"), [])
          ])
    func lastRequestAfterBackground(outcome: TicketOutcome, expected: [InappShowWarning]) async {
        await startShow(inapp(id: "1", required: true))
        await goToBackground()
        await showScheduled()
        #expect(ticketSpy.timeouts == [2, 2])

        ticketSpy.answerFirst(with: .providerFailed(errorCode: "NSURLErrorDomain -1004"))
        await awaitMainQueue()
        #expect(presentationManagerMock.presentCallsCount == 0)

        ticketSpy.answerAll(with: outcome)
        await awaitMainQueue()
        presentationManagerMock.receivedOnPresent?()

        #expect(tracker.views.count == 1)
        #expect(tracker.views.first?.warnings == expected)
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
