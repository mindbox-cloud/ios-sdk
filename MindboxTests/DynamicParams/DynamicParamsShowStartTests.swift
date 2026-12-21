//
//  DynamicParamsShowStartTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 09.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import Testing
import UIKit
@testable import Mindbox

@Suite("Dynamic params at the start of the show", .serialized)
struct DynamicParamsShowStartTests {

    private final class HostApp {
        var isInBackground = false
        var clockOffset: TimeInterval = 0
        var now: Date { Date().addingTimeInterval(clockOffset) }
    }

    private let ticketSpy = TicketServiceSpy()
    private let presentationManagerMock = InAppPresentationManagerMock()
    private let budget: InappShowBudget
    private let host = HostApp()
    private let scheduleManager: InappScheduleManager

    init() {
        TestConfiguration.configure()

        budget = InappShowBudget(persistenceStorage: DI.injectOrFail(PersistenceStorage.self),
                                 trackingService: InAppTrackingServiceMock())
        let host = self.host
        scheduleManager = InappScheduleManager(
            presentationManager: presentationManagerMock,
            budget: budget,
            accountant: InappShowAccountant(tracker: DI.injectOrFail(InAppMessagesTracker.self), budget: budget),
            failureManager: InappShowFailureManagerMock(),
            ticketService: ticketSpy,
            isInBackground: { host.isInBackground },
            now: { host.now }
        )

        SessionTemporaryStorage.shared.erase()
    }

    // MARK: - Helpers

    private var reservations: [InappShowBudgetOwner: InappShowReservation] {
        SessionTemporaryStorage.shared.ledger.showBudget.reservations
    }

    private var scheduledCount: Int {
        var count = 0
        scheduleManager.queue.sync { count = self.scheduleManager.inappsByPresentationTime.count }
        return count
    }

    private func inapp(id: String,
                       strategy: DynamicParamsLoadingStrategy? = nil,
                       delayTime: String? = nil) -> InAppFormData {
        let layer = WebviewContentBackgroundLayer(baseUrl: "https://inapp.local/popup",
                                                  contentUrl: "https://mindbox.ru/c.html",
                                                  params: [:],
                                                  dynamicParamsLoadingStrategy: strategy)
        let layers: [ContentBackgroundLayer] = strategy == nil ? [] : [.webview(layer)]
        let content = InappFormVariantContent(background: ContentBackground(layers: layers), elements: nil)
        return InAppFormData(inAppId: id,
                             isPriority: false,
                             delayTime: delayTime,
                             imagesDict: [:],
                             firstImageValue: "",
                             content: .modal(ModalFormVariant(content: content)),
                             frequency: .once(OnceFrequency(kind: .session)),
                             tags: nil)
    }

    private func strategy(required: Bool, timeout: TimeInterval = 2) -> DynamicParamsLoadingStrategy {
        let json = """
        { "$type": "ByOperationLoadingStrategy", "ticket": { "required": \(required), "timeout": "\(timeSpan(timeout))" } }
        """
        return try! JSONDecoder().decode(DynamicParamsLoadingStrategy.self, from: Data(json.utf8))
    }

    private func timeSpan(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds)
        let fraction = seconds - TimeInterval(whole)
        let fractionPart = fraction > 0 ? String(format: ".%03d", Int((fraction * 1000).rounded())) : ""
        return String(format: "00:%02d:%02d", whole / 60, whole % 60) + fractionPart
    }

    private func awaitMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func awaitSchedule() async {
        scheduleManager.queue.sync {}
        await awaitMainQueue()
    }

    private func firstPresentationTime() -> TimeInterval? {
        var time: TimeInterval?
        scheduleManager.queue.sync { time = self.scheduleManager.inappsByPresentationTime.keys.first }
        return time
    }

    private func showScheduled(_ inapp: InAppFormData) async {
        scheduleManager.scheduleInApp(inapp, processingDuration: 0)
        if let time = firstPresentationTime() {
            scheduleManager.showEligibleInapp(time)
        }
        await awaitSchedule()
    }

    private func holdScheduled(_ inapp: InAppFormData) {
        scheduleManager.scheduleInApp(inapp, processingDuration: 0)
        if let time = firstPresentationTime() {
            scheduleManager.holdEligibleInapp(time)
        }
        scheduleManager.queue.sync {}
    }

    private func comeToForeground() async {
        SessionTemporaryStorage.shared.isInitializationCalled = true
        host.clockOffset += 5
        scheduleManager.checkExpiredInapps()
        await awaitSchedule()
    }

    private func goToBackground() async {
        host.isInBackground = true
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                self.scheduleManager.holdInappAwaitingTicket()
                continuation.resume()
            }
        }
        await awaitSchedule()
    }

    private func returnToForeground(sessionExpired: Bool) async {
        host.isInBackground = false
        SessionTemporaryStorage.shared.configSessionExpirationTime = sessionExpired ? Date().addingTimeInterval(1) : nil
        await comeToForeground()
    }

    // MARK: - Tests

    @Test("A required ticket is requested once the show starts and the in-app waits for the answer")
    func requiredTicketIsRequested() async {
        await showScheduled(inapp(id: "1", strategy: strategy(required: true, timeout: 2)))

        #expect(ticketSpy.timeouts == [2])
        #expect(presentationManagerMock.presentCallsCount == 0)
        #expect(reservations[.overlay("1")] != nil)

        ticketSpy.answerAll(with: .ticket("dummy"))
        await awaitMainQueue()

        #expect(presentationManagerMock.presentCallsCount == 1)
        #expect(presentationManagerMock.receivedInAppUIModel?.inAppId == "1")
    }

    @Test("The in-app is presented after any outcome of the ticket request",
          arguments: [TicketOutcome.noTicket, .timedOut, .noProvider, .providerFailed(errorType: "NSError")])
    func presentedAfterAnyOutcome(outcome: TicketOutcome) async {
        await showScheduled(inapp(id: "1", strategy: strategy(required: true)))

        #expect(presentationManagerMock.presentCallsCount == 0)

        ticketSpy.answerAll(with: outcome)
        await awaitMainQueue()

        #expect(presentationManagerMock.presentCallsCount == 1)
        #expect(presentationManagerMock.receivedInAppUIModel?.inAppId == "1")
    }

    @Test("The ticket timeout comes from the strategy")
    func timeoutComesFromTheStrategy() async {
        await showScheduled(inapp(id: "1", strategy: strategy(required: true, timeout: 0.5)))

        #expect(ticketSpy.timeouts == [0.5])
    }

    @Test("A strategy without a required ticket requests nothing and is presented")
    func ticketNotRequired() async {
        await showScheduled(inapp(id: "1", strategy: strategy(required: false)))

        #expect(ticketSpy.timeouts.isEmpty)
        #expect(presentationManagerMock.presentCallsCount == 1)
        #expect(reservations[.overlay("1")] != nil)
    }

    @Test("An ordinary in-app requests no ticket and is presented")
    func ordinaryInappIsPresented() async {
        await showScheduled(inapp(id: "1"))

        #expect(ticketSpy.timeouts.isEmpty)
        #expect(presentationManagerMock.presentCallsCount == 1)
        #expect(reservations[.overlay("1")] != nil)
    }

    @Test("Another in-app on screen means no ticket request")
    func anotherInappOnScreen() async {
        presentationManagerMock.hasActivePresentation = true

        await showScheduled(inapp(id: "1", strategy: strategy(required: true)))

        #expect(ticketSpy.timeouts.isEmpty)
        #expect(presentationManagerMock.presentCallsCount == 0)
        #expect(reservations.isEmpty)
    }

    @Test("A refused slot means no ticket request")
    func refusedSlot() async {
        SessionTemporaryStorage.shared.inAppSettings = Settings.InAppSettings(maxInappsPerSession: 1, maxInappsPerDay: nil, minIntervalBetweenShows: nil)
        SessionTemporaryStorage.shared.sessionShownInApps = ["already-shown"]

        await showScheduled(inapp(id: "1", strategy: strategy(required: true)))

        #expect(ticketSpy.timeouts.isEmpty)
        #expect(presentationManagerMock.presentCallsCount == 0)
        #expect(reservations.isEmpty)
    }

    @Test("A delayed strategy in-app requests the ticket only when its time comes")
    func delayedStrategyInapp() async throws {
        scheduleManager.scheduleInApp(inapp(id: "1", strategy: strategy(required: true), delayTime: "00:00:02"), processingDuration: 0)

        #expect(ticketSpy.timeouts.isEmpty)
        #expect(presentationManagerMock.presentCallsCount == 0)
        #expect(scheduledCount == 1)

        let time = try #require(firstPresentationTime())
        scheduleManager.showEligibleInapp(time)
        await awaitSchedule()

        #expect(ticketSpy.timeouts == [2])
        #expect(presentationManagerMock.presentCallsCount == 0)

        ticketSpy.answerAll(with: .noTicket)
        await awaitMainQueue()

        #expect(presentationManagerMock.presentCallsCount == 1)
    }

    @Test("In the background the ticket waits for the foreground")
    func backgroundHoldsTheRequest() async {
        host.isInBackground = true
        holdScheduled(inapp(id: "1", strategy: strategy(required: true), delayTime: "00:00:02"))

        #expect(ticketSpy.timeouts.isEmpty)
        #expect(presentationManagerMock.presentCallsCount == 0)
        #expect(reservations[.overlay("1")] != nil)

        host.isInBackground = false
        await comeToForeground()

        #expect(ticketSpy.timeouts == [2])
        #expect(presentationManagerMock.presentCallsCount == 0)

        ticketSpy.answerAll(with: .noTicket)
        await awaitMainQueue()

        #expect(presentationManagerMock.presentCallsCount == 1)
    }

    @Test("While a ticket is awaited no other scheduled in-app takes the screen")
    func awaitedTicketKeepsTheScreen() async {
        await showScheduled(inapp(id: "1", strategy: strategy(required: true)))
        await showScheduled(inapp(id: "2"))

        #expect(presentationManagerMock.presentCallsCount == 0)

        ticketSpy.answerAll(with: .ticket("dummy"))
        await awaitMainQueue()

        #expect(presentationManagerMock.presentCallsCount == 1)
        #expect(presentationManagerMock.receivedInAppUIModel?.inAppId == "1")
    }

    @Test("An in-app that took the screen during the wait wins and the slot is released")
    func screenTakenDuringTheWait() async {
        await showScheduled(inapp(id: "1", strategy: strategy(required: true)))

        presentationManagerMock.hasActivePresentation = true
        ticketSpy.answerAll(with: .ticket("dummy"))
        await awaitMainQueue()

        #expect(presentationManagerMock.presentCallsCount == 0)
        #expect(reservations[.overlay("1")] == nil)
    }

    @Test("Every show start of a strategy in-app requests a ticket")
    func everyShowStartRequestsATicket() async {
        await showScheduled(inapp(id: "1", strategy: strategy(required: true)))
        ticketSpy.answerAll(with: .ticket("dummy"))
        await awaitMainQueue()
        presentationManagerMock.hasActivePresentation = false
        await showScheduled(inapp(id: "2", strategy: strategy(required: true)))
        ticketSpy.answerAll(with: .ticket("dummy"))
        await awaitMainQueue()

        #expect(ticketSpy.timeouts.count == 2)
        #expect(presentationManagerMock.presentCallsCount == 2)
    }

    @Test("Going to the background during the ticket wait cancels the request and returns the in-app to the queue")
    func backgroundDuringTheWaitAbandonsIt() async {
        await showScheduled(inapp(id: "1", strategy: strategy(required: true)))
        #expect(scheduledCount == 0)

        await goToBackground()

        #expect(ticketSpy.cancelledCount == 1)
        #expect(scheduledCount == 1)
        #expect(reservations[.overlay("1")] != nil)
        #expect(presentationManagerMock.presentCallsCount == 0)
    }

    @Test("A completion that races with the cancel presents nothing and keeps the slot")
    func lateCompletionAfterAbandonIsIgnored() async {
        await showScheduled(inapp(id: "1", strategy: strategy(required: true)))
        await goToBackground()

        ticketSpy.answerAll(with: .ticket("dummy"))
        await awaitSchedule()

        #expect(presentationManagerMock.presentCallsCount == 0)
        #expect(reservations[.overlay("1")] != nil)
        #expect(scheduledCount == 1)
    }

    @Test("Return with a live session requests the ticket anew and presents the in-app once")
    func returnWithLiveSession() async {
        await showScheduled(inapp(id: "1", strategy: strategy(required: true)))
        await goToBackground()

        await returnToForeground(sessionExpired: false)

        #expect(ticketSpy.timeouts == [2, 2])
        #expect(presentationManagerMock.presentCallsCount == 0)

        ticketSpy.answerAll(with: .ticket("dummy"))
        await awaitMainQueue()

        #expect(presentationManagerMock.presentCallsCount == 1)
        #expect(presentationManagerMock.receivedInAppUIModel?.inAppId == "1")
    }

    @Test("Return with an expired session drops the in-app and releases the slot")
    func returnWithExpiredSession() async {
        await showScheduled(inapp(id: "1", strategy: strategy(required: true)))
        await goToBackground()

        await returnToForeground(sessionExpired: true)

        #expect(ticketSpy.timeouts == [2])
        #expect(presentationManagerMock.presentCallsCount == 0)
        #expect(scheduledCount == 0)
        #expect(reservations[.overlay("1")] == nil)
    }

    @Test("After the abandon no stale waiting state blocks another in-app")
    func abandonLeavesNoStaleWaiting() async {
        await showScheduled(inapp(id: "1", strategy: strategy(required: true)))
        await goToBackground()
        await returnToForeground(sessionExpired: true)

        await showScheduled(inapp(id: "2"))

        #expect(presentationManagerMock.presentCallsCount == 1)
        #expect(presentationManagerMock.receivedInAppUIModel?.inAppId == "2")
    }

    @Test("Holding without a pending wait changes nothing")
    func holdWithoutPendingWait() async {
        await goToBackground()

        #expect(ticketSpy.cancelledCount == 0)
        #expect(scheduledCount == 0)
        #expect(reservations.isEmpty)
    }

    @Test("The didEnterBackground notification abandons the wait")
    func notificationAbandonsTheWait() async {
        await showScheduled(inapp(id: "1", strategy: strategy(required: true)))
        host.isInBackground = true

        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        await awaitSchedule()

        #expect(ticketSpy.cancelledCount == 1)
        #expect(scheduledCount == 1)
        #expect(reservations[.overlay("1")] != nil)
        #expect(presentationManagerMock.presentCallsCount == 0)
    }

    @Test("A session reset during the ticket wait drops the in-app and frees the screen")
    func sessionResetDropsTheWait() async {
        await showScheduled(inapp(id: "1", strategy: strategy(required: true)))

        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .shouldDiscardInapps, object: nil)
                SessionTemporaryStorage.shared.erase()
                continuation.resume()
            }
        }
        await awaitSchedule()

        #expect(ticketSpy.cancelledCount == 1)
        #expect(scheduledCount == 0)

        ticketSpy.answerAll(with: .ticket("dummy"))
        await awaitMainQueue()

        #expect(presentationManagerMock.presentCallsCount == 0)

        await showScheduled(inapp(id: "2"))

        #expect(presentationManagerMock.presentCallsCount == 1)
        #expect(presentationManagerMock.receivedInAppUIModel?.inAppId == "2")
    }
}
