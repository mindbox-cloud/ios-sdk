//
//  GuaranteedDeliveryTestCase.swift
//  MindboxTests
//
//  Created by Maksim Kazachkov on 08.02.2021.
//  Copyright © 2021 Mindbox. All rights reserved.
//

import CoreData
@testable import Mindbox
import XCTest

// swiftlint:disable force_try

private let middleOfRange: (ClosedRange<Double>) -> Double = { ($0.lowerBound + $0.upperBound) / 2 }

class GuaranteedDeliveryTestCase: XCTestCase {

    var databaseRepository: DatabaseRepositoryProtocol!
    var guaranteedDeliveryManager: GuaranteedDeliveryManager!
    var persistenceStorage: PersistenceStorage!
    var eventGenerator: EventGenerator!
    var isDelivering: Bool!

    override func setUp() {
        super.setUp()
        Mindbox.logger.logLevel = .none

        databaseRepository = DI.injectOrFail(DatabaseRepositoryProtocol.self)
        guaranteedDeliveryManager = DI.injectOrFail(GuaranteedDeliveryManager.self)
        persistenceStorage = DI.injectOrFail(PersistenceStorage.self)
        eventGenerator = EventGenerator()
        isDelivering = guaranteedDeliveryManager.state.isDelivering

        let configuration = try! MBConfiguration(plistName: "TestEventConfig")
        persistenceStorage.configuration = configuration
        persistenceStorage.configuration?.previousDeviceUUID = configuration.previousDeviceUUID
        persistenceStorage.deviceUUID = "0593B5CC-1479-4E45-A7D3-F0E8F9B40898"
        try! databaseRepository.erase()
    }

    override func tearDown() {
        databaseRepository = nil
        guaranteedDeliveryManager = nil
        persistenceStorage = nil
        eventGenerator = nil
        isDelivering = nil
        super.tearDown()
    }

    func testDeliverMultipleEvents() {
        let retryDeadline: TimeInterval = 3
        guaranteedDeliveryManager = GuaranteedDeliveryManager(
            persistenceStorage: DI.injectOrFail(PersistenceStorage.self),
            databaseRepository: DI.injectOrFail(DatabaseRepositoryProtocol.self),
            eventRepository: DI.injectOrFail(EventRepository.self),
            retryDeadline: retryDeadline,
            random: middleOfRange
        )
        let events = eventGenerator.generateEvents(count: 10)
        events.forEach {
            do {
                try databaseRepository.create(event: $0)
            } catch {
                XCTFail(error.localizedDescription)
            }
        }
        let deliveringExpectation = NSPredicate(format: "%K == %@", argumentArray: [#keyPath(state), GuaranteedDeliveryManager.State.idle.rawValue])
        expectation(for: deliveringExpectation, evaluatedWith: self, handler: nil)
        waitForExpectations(timeout: 20, handler: nil)
    }

    var state: NSString {
        NSString(string: guaranteedDeliveryManager.state.rawValue)
    }

    func testEventEqualsMockEvent() {
        let type: Event.Operation = .installed
        let body = UUID().uuidString

        let event: EventProtocol = Event(type: type, body: body)
        let mockEvent: EventProtocol = MockEvent(type: type, body: body, enqueueTimeStamp: event.enqueueTimeStamp)

        XCTAssertEqual(!event.transactionId.isEmpty, !mockEvent.transactionId.isEmpty, "Transaction Ids should not be empty")

        XCTAssertEqual(event.serialNumber, mockEvent.serialNumber, "Serial numbers should be equal")
        XCTAssertEqual(event.body, mockEvent.body, "Bodies should be equal")
        XCTAssertEqual(event.type, mockEvent.type, "Types should be equal")
        XCTAssertEqual(event.isRetry, mockEvent.isRetry, "Flags `isRetry` should be equal")
        let before = mockEvent.dateTimeOffset
        let offset = event.dateTimeOffset
        let after = mockEvent.dateTimeOffset
        XCTAssertTrue((before...after).contains(offset), "Date time offsets should be equal")
        XCTAssertEqual(event.retryTimestamp, mockEvent.retryTimestamp, "Retry timestamps should be equal")
    }
    
    func testEventRetryTimestampLogic() {
        let type: Event.Operation = .installed
        let body = UUID().uuidString

        let event: EventProtocol = Event(type: type, body: body)
        let mockEvent: EventProtocol = MockEvent(type: type, body: body, retryTimestamp: Date().timeIntervalSince1970)
        
        XCTAssertFalse(event.isRetry, "If `retryTimestamp` is zero, `isRetry` must be false")
        XCTAssertTrue(mockEvent.isRetry, "if `retryTimestamp` is NOT zero, `isRetry` must be true")
    }
    
    func testDateTimeOffset_OfNewEvent_isItsAge() {
        let event = Event(type: .installed, body: "foo")
        XCTAssertFalse(event.isRetry)
        let offset = event.dateTimeOffset
        let age = (Date().timeIntervalSince1970 - event.enqueueTimeStamp) * 1000
        XCTAssertLessThanOrEqual(Double(offset), age + 1, "Offset of a new event must be its age, got \(offset) ms.")
    }

    func test_dateTimeOffset_WhenRetry_usingMockClock() {
        let fixedEnqueue: Double = 1_000
        
        let mockNow = Date(timeIntervalSince1970: 1_000.5)
        let clock = MockClock(now: mockNow)
        
        let event = MockEvent(
            type: .installed,
            body: "baz",
            enqueueTimeStamp: fixedEnqueue,
            retryTimestamp: 100,
            clock: clock
        )
        
        let offset = event.dateTimeOffset
        
        XCTAssertEqual(offset, 500,
                       "When enqueueTimeStamp=1000 and now=1000.5, it should be exactly 500 ms.")
    }

    func testScheduleByTimer() throws {
        let retryDeadline: TimeInterval = 2
        guaranteedDeliveryManager = GuaranteedDeliveryManager(
            persistenceStorage: DI.injectOrFail(PersistenceStorage.self),
            databaseRepository: DI.injectOrFail(DatabaseRepositoryProtocol.self),
            eventRepository: DI.injectOrFail(EventRepository.self),
            retryDeadline: retryDeadline,
            random: middleOfRange
        )
        
        try databaseRepository.erase()
        let events = eventGenerator.generateEvents(count: 10)
        try events.forEach { try databaseRepository.create(event: $0) }
        
        let expectedStates: [GuaranteedDeliveryManager.State] = [.delivering, .idle]
        let expectations = expectedStates.map { expectation(description: "Expect state \($0.rawValue)") }
        var idx = 0
        
        var token: NSKeyValueObservation?
        token = guaranteedDeliveryManager.observe(\.stateObserver, options: [.new]) { mgr, change in
            guard
                idx < expectedStates.count,
                let raw = change.newValue as String?,
                let state = GuaranteedDeliveryManager.State(rawValue: raw),
                state == expectedStates[idx]
            else {
                XCTFail("New state is not expected type. ExpectedStates: \(expectedStates), index: \(idx). Received: \(String(describing: change.newValue))")
                return
            }
            expectations[idx].fulfill()
            idx += 1
            
            if idx == expectedStates.count {
                mgr.canScheduleOperations = false
                token?.invalidate()
                token = nil
            }
        }
        
        guaranteedDeliveryManager.canScheduleOperations = true
        waitForExpectations(timeout: 30)
    }

    func testFailureAndRetryScheduleByTimer() throws {
        let fetcher = MockFailureNetworkFetcher()
        let fakeDB  = RetryByTimerScriptedDatabaseRepository()
        let storage = DI.injectOrFail(PersistenceStorage.self)
        let eventRepo = MBEventRepository(
            fetcher: fetcher,
            persistenceStorage: storage,
            trackingIdsResolver: TrackingIdsResolver(),
            trackingHostResolver: TrackingHostResolver(persistenceStorage: storage, declaredTrackingDomains: [])
        )
        let manager = GuaranteedDeliveryManager(
            persistenceStorage: storage,
            databaseRepository: fakeDB,
            eventRepository: eventRepo,
            retryDeadline: 2,
            random: middleOfRange
        )

        try fakeDB.erase()
        let events = eventGenerator.generateEvents(count: 10)
        try events.forEach { try fakeDB.create(event: $0) }

        var seenStates = [GuaranteedDeliveryManager.State]()
        var deliveringCount = 0
        var didSeeWaitingForRetry = false

        let expectation = expectation(
            description: "Manager delivers, waits for retry, delivers again and returns to idle"
        )

        var token: NSKeyValueObservation?
        token = manager.observe(\.stateObserver, options: [.new]) { mgr, change in
            guard
                let raw = change.newValue as String?,
                let state = GuaranteedDeliveryManager.State(rawValue: raw)
            else {
                return
            }

            seenStates.append(state)

            switch state {
            case .delivering:
                deliveringCount += 1

            case .waitingForRetry:
                didSeeWaitingForRetry = true

            case .idle:
                if deliveringCount >= 2 && didSeeWaitingForRetry {
                    mgr.canScheduleOperations = false
                    token?.invalidate()
                    token = nil
                    expectation.fulfill()
                }
            }
        }

        manager.canScheduleOperations = true
        wait(for: [expectation], timeout: 60)

        XCTAssertGreaterThanOrEqual(
            deliveringCount,
            2,
            "Expected at least two `.delivering` states, but saw: \(seenStates)"
        )

        XCTAssertTrue(
            didSeeWaitingForRetry,
            "Expected to observe `.waitingForRetry` state, but saw: \(seenStates)"
        )

        XCTAssertEqual(
            seenStates.last,
            .idle,
            "Expected final state to be `.idle`, but saw: \(seenStates)"
        )
    }
}

final class DeliveryPauseTestCase: XCTestCase {

    private var now: TimeInterval = 1_000_000
    private var databaseRepository: MockDatabaseRepository!
    private var eventRepository: ScriptedEventRepository!
    private var pauseManager: DeliveryPauseManager!
    private var retryDelayManager: DeliveryRetryDelayManager!

    override func setUp() {
        super.setUp()
        Mindbox.logger.logLevel = .none
        databaseRepository = try! MockDatabaseRepository(inMemory: true)
        try! databaseRepository.erase()
        eventRepository = ScriptedEventRepository()
        pauseManager = DeliveryPauseManager(now: { [unowned self] in self.now }, random: middleOfRange)
        retryDelayManager = DeliveryRetryDelayManager(random: middleOfRange)
    }

    override func tearDown() {
        databaseRepository = nil
        eventRepository = nil
        pauseManager = nil
        retryDelayManager = nil
        super.tearDown()
    }

    func testResponseClassification() {
        let cases: [(MindboxError, DeliveryResult)] = [
            (.protocolError(protocolError(429)), .throttled),
            (.protocolError(protocolError(400)), .discarded),
            (.protocolError(protocolError(404)), .discarded),
            (.serverError(protocolError(500)), .serverFailure),
            (.serverError(protocolError(503)), .serverFailure),
            (.validationError(ValidationError(status: .validationError, validationMessages: [])), .retryLater),
            (.connectionError, .noResponse),
            (.invalidResponse(nil), .retryLater),
            (.unknown(NSError(domain: "test", code: 0)), .retryLater),
        ]
        cases.forEach { error, expected in
            XCTAssertEqual(DeliveryResult(error: error), expected, "\(error)")
        }
    }

    func testThrottlingPausesTheOperationAndDoublesUpToOneHour() throws {
        let key = "operation"
        let first = pauseManager.register(.throttled, for: key)!

        XCTAssertEqual(first, 200)
        XCTAssertEqual(try XCTUnwrap(pauseManager.remainingPause(for: key)), first, accuracy: 0.001)
        XCTAssertEqual(pauseManager.register(.throttled, for: key), first * 2)
        let pauses = (0..<10).compactMap { _ in pauseManager.register(.throttled, for: key) }
        XCTAssertEqual(pauses.last, 3600)
        XCTAssertTrue(pauses.allSatisfy { $0 <= 3600 })
    }

    func testPauseEndsWithTimeAndDeliveryResetsTheInterval() {
        let key = "operation"
        let first = pauseManager.register(.throttled, for: key)!

        now += first + 1
        XCTAssertNil(pauseManager.remainingPause(for: key))

        pauseManager.register(.delivered, for: key)
        let afterDelivery = pauseManager.register(.throttled, for: key)!
        XCTAssertEqual(afterDelivery, 200)
    }

    func testServerErrorsKeepTheEventWithoutPausingTheOperation() throws {
        let broken1 = customEvent("Down")
        let broken2 = customEvent("Down")
        let healthy = customEvent("Down")
        try [broken1, broken2, healthy].forEach { try databaseRepository.create(event: $0) }
        eventRepository.results[broken1.transactionId] = .failure(.serverError(protocolError(500)))
        eventRepository.results[broken2.transactionId] = .failure(.serverError(protocolError(503)))

        [broken1, broken2, healthy].forEach(run)

        XCTAssertEqual(eventRepository.sentTransactionIds, [broken1, broken2, healthy].map(\.transactionId))
        XCTAssertEqual(try databaseRepository.countEvents(), 2)
        XCTAssertNil(pauseManager.remainingPause(for: healthy.deliveryOperationKey))
    }

    func testNextThrottlingAfterThePauseExpiredDoublesThePause() throws {
        let key = "operation"
        let first = try XCTUnwrap(pauseManager.register(.throttled, for: key))

        now += first + 1
        XCTAssertNil(pauseManager.remainingPause(for: key))

        XCTAssertEqual(pauseManager.register(.throttled, for: key), first * 2)
    }

    func testRetryLaterDoesNotResetTheInterval() throws {
        let key = "operation"
        let first = try XCTUnwrap(pauseManager.register(.throttled, for: key))
        now += first + 1

        pauseManager.register(.retryLater, for: key)

        XCTAssertEqual(pauseManager.register(.throttled, for: key), first * 2)
    }

    func testDiscardedEventResetsTheInterval() throws {
        let key = "operation"
        pauseManager.register(.throttled, for: key)

        pauseManager.register(.discarded, for: key)

        XCTAssertNil(pauseManager.remainingPause(for: key))
        XCTAssertEqual(pauseManager.register(.throttled, for: key), 200)
    }

    func testResetClearsEveryPause() throws {
        pauseManager.register(.throttled, for: "first")
        pauseManager.register(.throttled, for: "second")

        pauseManager.reset()

        XCTAssertNil(pauseManager.remainingPause(for: "first"))
        XCTAssertNil(pauseManager.remainingPause(for: "second"))
        XCTAssertEqual(pauseManager.register(.throttled, for: "first"), 200)
    }

    func testTooManyRequestsKeepsTheEventAndPausesOnlyItsOperation() throws {
        let throttled = customEvent("Throttled")
        let other = customEvent("Other")
        try databaseRepository.create(event: throttled)
        try databaseRepository.create(event: other)
        eventRepository.results[throttled.transactionId] = .failure(.protocolError(protocolError(429)))
        eventRepository.results[other.transactionId] = .success(())

        run(throttled)
        run(other)

        XCTAssertEqual(try databaseRepository.countEvents(), 1)
        XCTAssertNotNil(pauseManager.remainingPause(for: throttled.deliveryOperationKey))
        XCTAssertNil(pauseManager.remainingPause(for: other.deliveryOperationKey))
    }

    func testClientErrorStillDeletesTheEvent() throws {
        let event = customEvent("Rejected")
        try databaseRepository.create(event: event)
        eventRepository.results[event.transactionId] = .failure(.protocolError(protocolError(400)))

        run(event)

        XCTAssertEqual(try databaseRepository.countEvents(), 0)
        XCTAssertNil(pauseManager.remainingPause(for: event.deliveryOperationKey))
    }

    func testDeliveryThroughTheOperationReturnsThePauseOfItsOperationToTheFirstValue() throws {
        let event = customEvent("Recovering")
        try databaseRepository.create(event: event)
        eventRepository.results[event.transactionId] = .failure(.protocolError(protocolError(429)))
        run(event)
        now += 201
        eventRepository.results[event.transactionId] = .success(())

        run(try storedEvent(event))

        XCTAssertEqual(try databaseRepository.countEvents(), 0)
        XCTAssertEqual(pauseManager.register(.throttled, for: event.deliveryOperationKey), 200)
    }

    func testThrottledInstallEventStaysInTheQueueAndIsDeliveredAfterThePause() throws {
        let install = Event(type: .installed, body: "{}")
        try databaseRepository.create(event: install)
        eventRepository.results[install.transactionId] = .failure(.protocolError(protocolError(429)))

        run(install)
        XCTAssertEqual(try databaseRepository.countEvents(), 1)
        XCTAssertNotNil(pauseManager.remainingPause(for: install.deliveryOperationKey))

        now += 201
        eventRepository.results[install.transactionId] = .success(())
        run(try storedEvent(install))

        XCTAssertEqual(try databaseRepository.countEvents(), 0)
        XCTAssertEqual(eventRepository.sentTransactionIds, [install.transactionId, install.transactionId])
    }

    func testTrackingIdsEventIsDeletedAfterAnyFailureWithoutPausingItsOperation() throws {
        let errors: [MindboxError] = [
            .protocolError(protocolError(429)),
            .serverError(protocolError(503)),
            .connectionError,
            .validationError(ValidationError(status: .validationError, validationMessages: []))
        ]
        for error in errors {
            let event = Event(type: .trackingIdsUpdated, body: "{}")
            try databaseRepository.create(event: event)
            eventRepository.results[event.transactionId] = .failure(error)

            run(event)

            XCTAssertEqual(try databaseRepository.countEvents(), 0, "\(error)")
            XCTAssertNil(pauseManager.remainingPause(for: event.deliveryOperationKey), "\(error)")
            XCTAssertEqual(retryDelayManager.completeRound(), 60, "\(error)")
        }
    }

    func testEventOfPausedOperationIsPostponedWithoutSending() throws {
        let event = customEvent("Paused")
        try databaseRepository.create(event: event)
        pauseManager.register(.throttled, for: event.deliveryOperationKey)

        run(event)

        XCTAssertTrue(eventRepository.sentTransactionIds.isEmpty)
        let stored = try databaseRepository.query(fetchLimit: 10, retryDeadline: -60)
        XCTAssertEqual(stored.map(\.transactionId), [event.transactionId])
        XCTAssertTrue(stored[0].isRetry)
    }

    func testServerFailuresOnRetriesDoubleTheRetryDelayUpToOneHour() {
        let delays: [TimeInterval] = (0..<8).map { _ in
            retryDelayManager.register(.serverFailure, transactionId: "failed", isRetry: true)
            return retryDelayManager.completeRound()
        }

        XCTAssertEqual(delays, [120, 240, 480, 960, 1920, 3600, 3600, 3600])
        XCTAssertEqual(retryDelayManager.current, 3600)
    }

    func testServerFailureOnFirstAttemptKeepsTheRetryDelay() {
        retryDelayManager.register(.serverFailure, transactionId: "new", isRetry: false)

        XCTAssertEqual(retryDelayManager.completeRound(), 60)
    }

    func testSeveralServerFailuresInOneRoundDoubleTheRetryDelayOnce() {
        (0..<20).forEach { retryDelayManager.register(.serverFailure, transactionId: "\($0)", isRetry: true) }

        XCTAssertEqual(retryDelayManager.completeRound(), 120)
        XCTAssertEqual(retryDelayManager.completeRound(), 120)
    }

    func testServerFailureOfTheSameEventTwiceInOneRoundDoublesTheRetryDelayWithoutWaitingForTheRoundToEnd() {
        retryDelayManager.register(.serverFailure, transactionId: "first", isRetry: true)
        retryDelayManager.register(.serverFailure, transactionId: "second", isRetry: true)
        XCTAssertEqual(retryDelayManager.current, 60)

        retryDelayManager.register(.serverFailure, transactionId: "first", isRetry: true)
        XCTAssertEqual(retryDelayManager.current, 120)

        retryDelayManager.register(.serverFailure, transactionId: "second", isRetry: true)

        XCTAssertEqual(retryDelayManager.current, 120)
        XCTAssertEqual(retryDelayManager.completeRound(), 240)
        XCTAssertEqual(retryDelayManager.completeRound(), 240)
    }

    func testServerFailedRetryDeliveredBeforeTheRoundEndsDoesNotDoubleTheRetryDelay() {
        retryDelayManager.register(.serverFailure, transactionId: "recovered", isRetry: true)

        retryDelayManager.register(.delivered, transactionId: "recovered", isRetry: true)

        XCTAssertEqual(retryDelayManager.completeRound(), 60)
    }

    func testServerFailedRetryThatLeavesServerFailureBeforeTheRoundEndsDoesNotDoubleTheRetryDelayWhileANewEventIsServerFailed() {
        let answers: [(String, (DeliveryRetryDelayManager) -> Void)] = [
            ("delivered", { $0.register(.delivered, transactionId: "retried", isRetry: true) }),
            ("discarded", { $0.register(.discarded, transactionId: "retried", isRetry: true) }),
            ("throttled", { $0.register(.throttled, transactionId: "retried", isRetry: true) }),
            ("retryLater", { $0.register(.retryLater, transactionId: "retried", isRetry: true) }),
            ("postponed", { $0.registerPostponed(transactionId: "retried", isRetry: true) }),
        ]
        answers.forEach { name, answer in
            let manager = DeliveryRetryDelayManager(random: middleOfRange)
            manager.register(.serverFailure, transactionId: "retried", isRetry: true)
            manager.register(.serverFailure, transactionId: "new", isRetry: false)

            answer(manager)

            XCTAssertEqual(manager.completeRound(), 60, name)
            manager.register(.serverFailure, transactionId: "new", isRetry: true)
            XCTAssertEqual(manager.completeRound(), 120, name)
        }
    }

    func testServerFailedRetryDoublesTheRetryDelayWhenAnotherServerFailedRetryIsDeliveredInTheSameRound() {
        retryDelayManager.register(.serverFailure, transactionId: "recovered", isRetry: true)
        retryDelayManager.register(.serverFailure, transactionId: "failed", isRetry: true)

        retryDelayManager.register(.delivered, transactionId: "recovered", isRetry: true)

        XCTAssertEqual(retryDelayManager.completeRound(), 120)
    }

    func testThrottlingNoResponseAndOtherKeptAnswersDoNotGrowTheRetryDelay() {
        [DeliveryResult.throttled, .noResponse, .retryLater].forEach { result in
            (0..<5).forEach { _ in
                retryDelayManager.register(result, transactionId: "event", isRetry: true)
                XCTAssertEqual(retryDelayManager.completeRound(), 60, "\(result)")
            }
        }
    }

    func testResultsOfOtherEventsKeepTheRetryDelayWhileAServerFailedEventIsStored() {
        [DeliveryResult.delivered, .discarded, .throttled, .retryLater, .noResponse].forEach { result in
            let manager = retryDelayManager(grownBy: ["failed"])

            manager.register(result, transactionId: "another", isRetry: true)
            manager.registerPostponed(transactionId: "postponed", isRetry: false)

            XCTAssertEqual(manager.current, 480, "\(result)")
            XCTAssertEqual(manager.completeRound(), 480, "\(result)")
        }
    }

    func testRetryDelayReturnsToTheFirstValueOnlyAfterTheLastServerFailedEventGetsAnotherServerAnswer() {
        [DeliveryResult.delivered, .discarded, .throttled, .retryLater].forEach { result in
            let manager = retryDelayManager(grownBy: ["first", "second"])

            manager.register(result, transactionId: "first", isRetry: true)
            XCTAssertEqual(manager.current, 480, "\(result)")

            manager.register(result, transactionId: "second", isRetry: true)
            XCTAssertEqual(manager.current, 60, "\(result)")
            XCTAssertEqual(manager.completeRound(), 60, "\(result)")
        }
    }

    func testServerFailedEventPostponedByPauseNoLongerHoldsTheRetryDelay() {
        let manager = retryDelayManager(grownBy: ["failed"])

        manager.registerPostponed(transactionId: "failed", isRetry: true)

        XCTAssertEqual(manager.current, 60)
    }

    func testForgettingOneOfTwoServerFailedEventsKeepsTheRetryDelay() {
        let manager = retryDelayManager(grownBy: ["removed", "stored"])

        manager.forget(transactionIds: ["removed", "unknown"])

        XCTAssertEqual(manager.current, 480)
        XCTAssertEqual(manager.trackedTransactionIds, ["stored"])
        XCTAssertEqual(manager.completeRound(), 480)
    }

    func testNoResponseKeepsTheServerFailedEventHoldingTheRetryDelay() {
        let manager = retryDelayManager(grownBy: ["failed"])

        manager.register(.noResponse, transactionId: "failed", isRetry: true)

        XCTAssertEqual(manager.current, 480)
        XCTAssertEqual(manager.completeRound(), 480)
    }

    func testResetReturnsTheRetryDelayToTheFirstValueAndForgetsServerFailedEvents() {
        let manager = retryDelayManager(grownBy: ["failed"])
        manager.register(.serverFailure, transactionId: "failed", isRetry: true)

        manager.reset()

        XCTAssertEqual(manager.current, 60)
        XCTAssertEqual(manager.completeRound(), 60)
        manager.register(.serverFailure, transactionId: "next", isRetry: true)
        _ = manager.completeRound()
        manager.register(.delivered, transactionId: "next", isRetry: true)
        XCTAssertEqual(manager.current, 60)
    }

    func testServerErrorOnRetriedEventDoublesTheRetryDelayAndOnNewEventKeepsIt() throws {
        let new = customEvent("Down")
        try databaseRepository.create(event: new)
        eventRepository.results[new.transactionId] = .failure(.serverError(protocolError(503)))

        run(new)
        XCTAssertEqual(retryDelayManager.completeRound(), 60)

        run(try storedEvent(new))
        XCTAssertEqual(retryDelayManager.completeRound(), 120)
    }

    func testNoResponseOnRetriedEventKeepsTheRetryDelay() throws {
        let event = try retriedEvent("Offline")
        eventRepository.results[event.transactionId] = .failure(.connectionError)

        run(event)

        XCTAssertEqual(retryDelayManager.completeRound(), 60)
    }

    func testThrottledAndPostponedRetriedEventsKeepTheRetryDelay() throws {
        let throttled = try retriedEvent("Throttled")
        let postponed = try retriedEvent("Throttled")
        eventRepository.results[throttled.transactionId] = .failure(.protocolError(protocolError(429)))

        run(throttled)
        run(postponed)

        XCTAssertEqual(eventRepository.sentTransactionIds, [throttled.transactionId])
        XCTAssertEqual(retryDelayManager.completeRound(), 60)
    }

    func testDeliveryOfTheServerFailedEventReturnsTheRetryDelayToTheFirstValue() throws {
        let event = try retriedEvent("Recovered")
        eventRepository.results[event.transactionId] = .failure(.serverError(protocolError(503)))
        run(event)
        XCTAssertEqual(retryDelayManager.completeRound(), 120)

        eventRepository.results[event.transactionId] = .success(())
        run(try storedEvent(event))

        XCTAssertEqual(try databaseRepository.countEvents(), 0)
        XCTAssertEqual(retryDelayManager.current, 60)
    }

    func testValidationErrorAfterServerFailureReturnsTheRetryDelayToTheFirstValue() throws {
        let event = try retriedEvent("Rejected")
        eventRepository.results[event.transactionId] = .failure(.serverError(protocolError(503)))
        run(event)
        XCTAssertEqual(retryDelayManager.completeRound(), 120)

        eventRepository.results[event.transactionId] = .failure(
            .validationError(ValidationError(status: .validationError, validationMessages: []))
        )
        run(try storedEvent(event))

        XCTAssertEqual(try databaseRepository.countEvents(), 1)
        XCTAssertEqual(retryDelayManager.current, 60)
    }

    func testDeliveryOfAnotherEventKeepsTheRetryDelayWhileTheServerFailedEventIsStored() throws {
        let failed = try retriedEvent("Down")
        let another = customEvent("Up")
        try databaseRepository.create(event: another)
        eventRepository.results[failed.transactionId] = .failure(.serverError(protocolError(503)))
        run(failed)
        XCTAssertEqual(retryDelayManager.completeRound(), 120)

        run(another)

        XCTAssertEqual(eventRepository.sentTransactionIds, [failed.transactionId, another.transactionId])
        XCTAssertEqual(retryDelayManager.current, 120)
        XCTAssertEqual(retryDelayManager.completeRound(), 120)
    }

    func testServerFailedEventOfPausedOperationDoesNotHoldTheRetryDelay() throws {
        let event = try retriedEvent("Down")
        eventRepository.results[event.transactionId] = .failure(.serverError(protocolError(503)))
        run(event)
        XCTAssertEqual(retryDelayManager.completeRound(), 120)
        pauseManager.register(.throttled, for: event.deliveryOperationKey)

        run(try storedEvent(event))

        XCTAssertEqual(eventRepository.sentTransactionIds, [event.transactionId])
        XCTAssertEqual(retryDelayManager.current, 60)
    }

    func testNewEventPostponedByPauseKeepsTheRetryDelayOnItsFirstServerFailure() throws {
        let event = customEvent("Paused")
        try databaseRepository.create(event: event)
        pauseManager.register(.throttled, for: event.deliveryOperationKey)
        run(event)
        run(try storedEvent(event))
        now += 200
        eventRepository.results[event.transactionId] = .failure(.serverError(protocolError(503)))

        run(try storedEvent(event))
        XCTAssertEqual(retryDelayManager.completeRound(), 60)

        run(try storedEvent(event))
        XCTAssertEqual(eventRepository.sentTransactionIds, [event.transactionId, event.transactionId])
        XCTAssertEqual(retryDelayManager.completeRound(), 120)
    }

    func testEventRetriedBeforeItWasPostponedByPauseDoublesTheRetryDelayOnTheNextServerFailure() throws {
        let event = try retriedEvent("Paused")
        pauseManager.register(.throttled, for: event.deliveryOperationKey)
        run(event)
        now += 200
        eventRepository.results[event.transactionId] = .failure(.serverError(protocolError(503)))

        run(try storedEvent(event))

        XCTAssertEqual(eventRepository.sentTransactionIds, [event.transactionId])
        XCTAssertEqual(retryDelayManager.completeRound(), 120)
    }

    func testQueryAndTimerOfAStepUseTheSpreadValueAndItStaysWhileTheStepIsUnchanged() throws {
        let database = try ScriptedQueryDatabaseRepository()
        try database.create(event: customEvent("Waiting"))
        let manager = GuaranteedDeliveryManager(
            persistenceStorage: DI.injectOrFail(PersistenceStorage.self),
            databaseRepository: database,
            eventRepository: eventRepository,
            retryDeadline: 60,
            maxRetryDeadline: 3200,
            random: { $0.lowerBound < 1 ? 0.8 : ($0.lowerBound + $0.upperBound) / 2 }
        )

        runPass(of: manager, on: database) { manager.canScheduleOperations = true }
        runPass(of: manager, on: database) { manager.performScheduleIfNeeded() }

        XCTAssertEqual(database.emptyQueryRetryDeadlines, [48, 48])
        manager.canScheduleOperations = false
    }

    func testRetriesOfAServerFailedEventGrowTheRetryDelayAndDeliveryOfAnotherEventKeepsIt() throws {
        let database = try ScriptedQueryDatabaseRepository()
        let failing = customEvent("Down")
        let delivered = customEvent("Up")
        eventRepository.results[failing.transactionId] = .failure(.serverError(protocolError(503)))
        try database.create(event: failing)
        try database.update(event: failing)
        let manager = scriptedManager(database)

        database.makeDue([failing.transactionId])
        runPass(of: manager, on: database) { manager.canScheduleOperations = true }
        database.makeDue([failing.transactionId])
        runPass(of: manager, on: database) { manager.performScheduleIfNeeded() }
        database.makeDue([delivered.transactionId])
        runPass(of: manager, on: database) { try? database.create(event: delivered) }

        XCTAssertEqual(database.emptyQueryRetryDeadlines, [100, 200, 400])
        XCTAssertEqual(eventRepository.sentTransactionIds, [failing.transactionId, failing.transactionId, delivered.transactionId])
        manager.canScheduleOperations = false
    }

    func testRetryDelayReturnsToTheFirstValueWhenTheQueueBecomesEmptyWithoutDelivery() throws {
        let database = try ScriptedQueryDatabaseRepository()
        let removed = customEvent("Down")
        let next = customEvent("Down")
        eventRepository.results[removed.transactionId] = .failure(.serverError(protocolError(503)))
        eventRepository.results[next.transactionId] = .failure(.serverError(protocolError(503)))
        try database.create(event: removed)
        try database.update(event: removed)
        let manager = scriptedManager(database)
        database.makeDue([removed.transactionId])
        runPass(of: manager, on: database) { manager.canScheduleOperations = true }
        database.makeDue([removed.transactionId])
        runPass(of: manager, on: database) { manager.performScheduleIfNeeded() }
        XCTAssertEqual(database.emptyQueryRetryDeadlines.last, 200)

        try database.delete(event: removed)
        database.makeDue([next.transactionId])
        runPass(of: manager, on: database) { try? database.create(event: next) }

        XCTAssertEqual(database.emptyQueryRetryDeadlines.last, 100)
        manager.canScheduleOperations = false
    }

    func testRetryDelayReturnsToTheFirstValueWhenTheLastServerFailedEventIsRemovedByTheDatabaseCleanUp() throws {
        let database = try ScriptedQueryDatabaseRepository()
        let removed = customEvent("Down")
        let kept = customEvent("Rejected")
        eventRepository.results[removed.transactionId] = .failure(.serverError(protocolError(503)))
        eventRepository.results[kept.transactionId] = .failure(
            .validationError(ValidationError(status: .validationError, validationMessages: []))
        )
        try [removed, kept].forEach {
            try database.create(event: $0)
            try database.update(event: $0)
        }
        let manager = scriptedManager(database)
        database.makeDue([removed.transactionId, kept.transactionId])

        runPass(of: manager, on: database) { manager.canScheduleOperations = true }
        runPass(of: manager, on: database) { manager.performScheduleIfNeeded() }
        XCTAssertEqual(database.emptyQueryRetryDeadlines.last, 200)

        database.limitOverride = 1
        runPass(of: manager, on: database) { manager.performScheduleIfNeeded() }
        XCTAssertEqual(try database.storedTransactionIds(among: [removed.transactionId, kept.transactionId]), [kept.transactionId])
        runPass(of: manager, on: database) { manager.performScheduleIfNeeded() }

        XCTAssertEqual(database.emptyQueryRetryDeadlines.last, 100)
        manager.canScheduleOperations = false
    }

    func testResetOfPausesAndRetryDelayReturnsTheRetryDelayToTheFirstValue() throws {
        let database = try ScriptedQueryDatabaseRepository()
        let failed = customEvent("Down")
        eventRepository.results[failed.transactionId] = .failure(.serverError(protocolError(503)))
        try database.create(event: failed)
        try database.update(event: failed)
        let manager = scriptedManager(database)
        database.makeDue([failed.transactionId])
        runPass(of: manager, on: database) { manager.canScheduleOperations = true }
        runPass(of: manager, on: database) { manager.performScheduleIfNeeded() }
        XCTAssertEqual(database.emptyQueryRetryDeadlines.last, 200)

        manager.resetDeliveryPausesAndRetryDelay()
        runPass(of: manager, on: database) { manager.performScheduleIfNeeded() }

        XCTAssertEqual(database.emptyQueryRetryDeadlines.last, 100)
        manager.canScheduleOperations = false
    }

    func testEventCreatedWhileAnEmptyPassIsFinishingIsSentWithoutWaitingForTheRetryDelay() throws {
        let database = try ScriptedQueryDatabaseRepository()
        let waiting = customEvent("Waiting")
        try database.create(event: waiting)
        try database.update(event: waiting)
        let manager = scriptedManager(database)
        let new = customEvent("New")
        let newEventSent = expectation(description: "new event is sent")
        eventRepository.onSend = { event in
            if event.transactionId == new.transactionId { newEventSent.fulfill() }
        }
        database.onNextEmptyQuery {
            database.makeDue([new.transactionId])
            try? database.create(event: new)
        }

        manager.canScheduleOperations = true

        wait(for: [newEventSent], timeout: 10)
        manager.canScheduleOperations = false
    }

    func testEventCreatedWhileAnEmptyPassCancelledOnBackgroundTaskExpirationIsFinishingWaitsForTheRetryDelay() throws {
        let database = try ScriptedQueryDatabaseRepository()
        let waiting = customEvent("Waiting")
        try database.create(event: waiting)
        try database.update(event: waiting)
        let manager = scriptedManager(database)
        let new = customEvent("New")
        database.onNextEmptyQuery {
            manager.cancelAllOperations(restartsRequestedPass: false)
            database.makeDue([new.transactionId])
            try? database.create(event: new)
        }

        manager.canScheduleOperations = true
        waitUntil { manager.state.isWaitingForRetry }
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))

        XCTAssertTrue(manager.state.isWaitingForRetry)
        XCTAssertEqual(eventRepository.sentTransactionIds, [])
        XCTAssertEqual(database.emptyQueryRetryDeadlines.count, 1)
        manager.canScheduleOperations = false
    }

    func testEventCreatedWhileACancelledPassIsFinishingIsSentWithoutWaitingForTheRetryDelay() throws {
        let database = try ScriptedQueryDatabaseRepository()
        let inFlight = customEvent("InFlight")
        let new = customEvent("New")
        try database.create(event: inFlight)
        let manager = scriptedManager(database)
        let newEventSent = expectation(description: "new event is sent")
        eventRepository.onSend = { event in
            if event.transactionId == inFlight.transactionId {
                manager.cancelAllOperations(restartsRequestedPass: true)
                database.makeDue([new.transactionId])
                try? database.create(event: new)
            } else if event.transactionId == new.transactionId {
                newEventSent.fulfill()
            }
        }
        database.makeDue([inFlight.transactionId])

        manager.canScheduleOperations = true

        wait(for: [newEventSent], timeout: 10)
        manager.canScheduleOperations = false
    }

    func testEventCreatedWhileAPassCancelledOnBackgroundTaskExpirationIsFinishingIsNotSent() throws {
        let database = try ScriptedQueryDatabaseRepository()
        let inFlight = customEvent("InFlight")
        let new = customEvent("New")
        try database.create(event: inFlight)
        let manager = scriptedManager(database)
        eventRepository.onSend = { event in
            if event.transactionId == inFlight.transactionId {
                manager.cancelAllOperations(restartsRequestedPass: false)
                database.makeDue([new.transactionId])
                try? database.create(event: new)
            }
        }
        database.makeDue([inFlight.transactionId])

        manager.canScheduleOperations = true
        waitUntil { self.eventRepository.sentTransactionIds.count == 1 && manager.state.isIdle }
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))

        XCTAssertTrue(manager.state.isIdle)
        XCTAssertEqual(eventRepository.sentTransactionIds, [inFlight.transactionId])
        manager.canScheduleOperations = false
    }

    func testCancelledPassWithoutNewEventsIsNotRestartedByItsOwnDeliveries() throws {
        let database = try ScriptedQueryDatabaseRepository()
        let delivered = customEvent("Delivered")
        let inFlight = customEvent("InFlight")
        try database.create(event: delivered)
        try database.create(event: inFlight)
        let manager = scriptedManager(database)
        eventRepository.onSend = { event in
            if event.transactionId == inFlight.transactionId { manager.cancelAllOperations(restartsRequestedPass: true) }
        }
        database.makeDue([delivered.transactionId, inFlight.transactionId])

        manager.canScheduleOperations = true
        waitUntil { self.eventRepository.sentTransactionIds.count == 2 && manager.state.isIdle }
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))

        XCTAssertTrue(manager.state.isIdle)
        XCTAssertEqual(eventRepository.sentTransactionIds, [delivered.transactionId, inFlight.transactionId])
        XCTAssertEqual(database.emptyQueryRetryDeadlines, [])
        manager.canScheduleOperations = false
    }

    func testEventCreatedWhileTheQueryOfAPassFailsIsSentWithoutWaitingForTheRetryDelay() throws {
        let database = try ScriptedQueryDatabaseRepository()
        let waiting = customEvent("Waiting")
        let new = customEvent("New")
        try database.create(event: waiting)
        let manager = scriptedManager(database)
        let newEventSent = expectation(description: "new event is sent")
        eventRepository.onSend = { event in
            if event.transactionId == new.transactionId { newEventSent.fulfill() }
        }
        database.failNextQuery {
            database.makeDue([new.transactionId])
            try? database.create(event: new)
        }

        manager.canScheduleOperations = true

        wait(for: [newEventSent], timeout: 10)
        manager.canScheduleOperations = false
    }

    func testInstallLiftsThePauseOfAnOperation() throws {
        let persistenceStorage = MockPersistenceStorage()
        let sessionStorage = SessionTemporaryStorage.shared
        let isInitializationCalled = sessionStorage.isInitializationCalled
        let isInstalledBeforeInit = sessionStorage.isInstalledFromPersistenceStorageBeforeInitSDK
        addTeardownBlock {
            sessionStorage.isInitializationCalled = isInitializationCalled
            sessionStorage.isInstalledFromPersistenceStorageBeforeInitSDK = isInstalledBeforeInit
        }
        let throttled = customEvent("Paused")
        eventRepository.results[throttled.transactionId] = .failure(.protocolError(protocolError(429)))
        let manager = GuaranteedDeliveryManager(
            persistenceStorage: persistenceStorage,
            databaseRepository: databaseRepository,
            eventRepository: eventRepository,
            retryDeadline: 100,
            maxRetryDeadline: 3200,
            random: middleOfRange
        )
        let controllerQueue = DispatchQueue(label: "test-install-lifts-pause")
        let coreController = CoreController(
            persistenceStorage: persistenceStorage,
            utilitiesFetcher: DI.injectOrFail(UtilitiesFetcher.self),
            databaseRepository: databaseRepository,
            guaranteedDeliveryManager: manager,
            sessionManager: MockSessionManager(),
            inAppMessagesManager: DI.injectOrFail(InAppCoreManagerProtocol.self),
            uuidDebugService: DI.injectOrFail(UUIDDebugService.self),
            trackingIdsResolver: DI.injectOrFail(TrackingIdsResolver.self),
            trackingHostResolver: DI.injectOrFail(TrackingHostResolver.self),
            pushDeliveryConfirmationQueue: DI.injectOrFail(PushDeliveryConfirmationQueue.self),
            controllerQueue: controllerQueue,
            userVisitManager: DI.injectOrFail(UserVisitManagerProtocol.self)
        )
        manager.canScheduleOperations = true
        try databaseRepository.create(event: throttled)
        waitUntil { manager.state.isWaitingForRetry && self.eventRepository.sentTransactionIds == [throttled.transactionId] }

        coreController.initialization(configuration: try MBConfiguration(plistName: "TestConfig1"))
        let initialized = expectation(description: "controller initialization")
        controllerQueue.async { initialized.fulfill() }
        wait(for: [initialized], timeout: 10)
        let next = customEvent("Paused")
        let nextSent = expectation(description: "event of the paused operation is sent after install")
        eventRepository.onSend = { event in
            if event.transactionId == next.transactionId { nextSent.fulfill() }
        }
        try databaseRepository.create(event: next)

        wait(for: [nextSent], timeout: 10)
        manager.canScheduleOperations = false
    }

    func testTrackVisitAndCustomOperationWithTheSameNameAreDifferentOperations() {
        let visit = Event(type: .trackVisit, body: "{}")
        let custom = customEvent(Event.Operation.trackVisit.rawValue)

        XCTAssertEqual(custom.deliveryOperationName, visit.deliveryOperationName)
        XCTAssertNotEqual(custom.deliveryOperationKey, visit.deliveryOperationKey)
    }

    private func run(_ event: Event) {
        let queue = OperationQueue()
        queue.addOperation(DeliveryOperation(
            databaseRepository: databaseRepository,
            eventRepository: eventRepository,
            event: event,
            pauseManager: pauseManager,
            retryDelayManager: retryDelayManager
        ))
        queue.waitUntilAllOperationsAreFinished()
    }

    private func scriptedManager(_ database: ScriptedQueryDatabaseRepository) -> GuaranteedDeliveryManager {
        GuaranteedDeliveryManager(
            persistenceStorage: DI.injectOrFail(PersistenceStorage.self),
            databaseRepository: database,
            eventRepository: eventRepository,
            retryDeadline: 100,
            maxRetryDeadline: 3200,
            random: middleOfRange
        )
    }

    private func runPass(
        of manager: GuaranteedDeliveryManager,
        on database: ScriptedQueryDatabaseRepository,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ trigger: () -> Void
    ) {
        let emptyQueries = database.emptyQueryRetryDeadlines.count
        trigger()
        waitUntil(file: file, line: line) {
            manager.state.isWaitingForRetry && database.emptyQueryRetryDeadlines.count > emptyQueries
        }
    }

    private func waitUntil(
        timeout: TimeInterval = 10,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    private func retryDelayManager(grownBy transactionIds: [String]) -> DeliveryRetryDelayManager {
        let manager = DeliveryRetryDelayManager(random: middleOfRange)
        (0..<3).forEach { _ in
            transactionIds.forEach { manager.register(.serverFailure, transactionId: $0, isRetry: true) }
            _ = manager.completeRound()
        }
        XCTAssertEqual(manager.current, 480)
        return manager
    }

    private func retriedEvent(_ name: String) throws -> Event {
        let event = customEvent(name)
        try databaseRepository.create(event: event)
        try databaseRepository.update(event: event)
        return try storedEvent(event)
    }

    private func storedEvent(_ event: Event) throws -> Event {
        try XCTUnwrap(
            try databaseRepository.query(fetchLimit: 100, retryDeadline: -60).first { $0.transactionId == event.transactionId }
        )
    }

    private func customEvent(_ name: String) -> Event {
        let body = BodyEncoder(encodable: CustomEvent(name: name, payload: "{}")).body
        return Event(type: .customEvent, body: body)
    }

    private func protocolError(_ code: Int) -> ProtocolError {
        ProtocolError(status: code >= 500 ? .internalServerError : .protocolError, errorMessage: "", httpStatusCode: code)
    }
}

private final class ScriptedEventRepository: EventRepository {

    private let lock = NSLock()
    private var scriptedResults: [String: Result<Void, MindboxError>] = [:]
    private var attempts: [String] = []
    private var sendObserver: ((Event) -> Void)?

    var results: [String: Result<Void, MindboxError>] {
        get { locked { scriptedResults } }
        set { locked { scriptedResults = newValue } }
    }

    var onSend: ((Event) -> Void)? {
        get { locked { sendObserver } }
        set { locked { sendObserver = newValue } }
    }

    var sentTransactionIds: [String] {
        locked { attempts }
    }

    func send(event: Event, completion: @escaping (Result<Void, MindboxError>) -> Void) {
        locked { attempts.append(event.transactionId) }
        onSend?(event)
        completion(results[event.transactionId] ?? .success(()))
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func send<T>(type: T.Type, event: Event, completion: @escaping (Result<T, MindboxError>) -> Void) where T: Decodable {}

    func sendRaw(event: Event, completion: @escaping (Result<Data, MindboxError>) -> Void) {}

    func cancelAllRequests() {}
}

private final class ScriptedQueryDatabaseRepository: MBDatabaseRepository {

    private let lock = NSLock()
    private var dueTransactionIds: Set<String> = []
    private var recordedEmptyQueryRetryDeadlines: [TimeInterval] = []
    private var emptyQueryAction: (() -> Void)?
    private var failingQueryAction: (() -> Void)?
    private var scriptedLimit: Int?

    convenience init() throws {
        try self.init(persistentContainer: DI.injectOrFail(DatabaseLoaderProtocol.self).makeInMemoryContainer())
    }

    override var limit: Int {
        locked { scriptedLimit } ?? super.limit
    }

    var limitOverride: Int? {
        get { locked { scriptedLimit } }
        set { locked { scriptedLimit = newValue } }
    }

    var emptyQueryRetryDeadlines: [TimeInterval] {
        locked { recordedEmptyQueryRetryDeadlines }
    }

    func makeDue(_ transactionIds: Set<String>) {
        locked { dueTransactionIds.formUnion(transactionIds) }
    }

    func onNextEmptyQuery(_ action: @escaping () -> Void) {
        locked { emptyQueryAction = action }
    }

    func failNextQuery(_ action: @escaping () -> Void) {
        locked { failingQueryAction = action }
    }

    override func query(fetchLimit: Int, retryDeadline: TimeInterval) throws -> [Event] {
        if let action = locked({ () -> (() -> Void)? in
            defer { failingQueryAction = nil }
            return failingQueryAction
        }) {
            action()
            throw NSError(domain: "ScriptedQueryDatabaseRepository", code: 1)
        }
        let stored = try super.query(fetchLimit: 100, retryDeadline: -60)
        let events: [Event] = locked {
            let due = Array(stored.filter { dueTransactionIds.contains($0.transactionId) }.prefix(fetchLimit))
            dueTransactionIds.subtract(due.map(\.transactionId))
            if due.isEmpty {
                recordedEmptyQueryRetryDeadlines.append(retryDeadline)
            }
            return due
        }
        if events.isEmpty, let action = locked({ () -> (() -> Void)? in
            defer { emptyQueryAction = nil }
            return emptyQueryAction
        }) {
            action()
        }
        return events
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
