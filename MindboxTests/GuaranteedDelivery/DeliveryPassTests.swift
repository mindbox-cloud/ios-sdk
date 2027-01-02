//
//  DeliveryPassTests.swift
//  MindboxTests
//
//  Copyright © 2021 Mindbox. All rights reserved.
//

import CoreData
import Testing
import class MindboxLogger.Locked
@testable import Mindbox

@Suite("A pass of the delivery queue", .tags(.customOperation))
final class DeliveryPassTests {
    private let server = ScriptedServer()
    private let persistenceStorage: PersistenceStorage
    private var deliveries: [GuaranteedDeliveryManager] = []

    init() {
        TestConfiguration.configure()
        persistenceStorage = DI.injectOrFail(PersistenceStorage.self)
    }

    deinit {
        deliveries.forEach { $0.canScheduleOperations = false }
    }

    // MARK: - One operation

    @Test("What the server answers decides whether an operation waits, and how long", arguments: [
        (.protocolError(protocolError(429)), .throttled),
        (.protocolError(protocolError(400)), .discarded),
        (.protocolError(protocolError(404)), .discarded),
        (.serverError(protocolError(500)), .serverFailure),
        (.serverError(protocolError(503)), .serverFailure),
        (.validationError(ValidationError(status: .validationError, validationMessages: [])), .retryLater),
        (.connectionError, .noResponse),
        (.invalidResponse(nil), .retryLater),
        (.unknown(NSError(domain: "test", code: 0)), .retryLater)
    ] as [(MindboxError, DeliveryResult)])
    func answerDecidesWhatHappensNext(error: MindboxError, expected: DeliveryResult) {
        #expect(DeliveryResult(error: error) == expected)
    }

    @Test("An operation the server asked to slow down is kept and sent after the pause, and only failures after it make the delay longer")
    func pausedOperationIsSentAfterThePause() throws {
        let order = try SingleOperation(server)

        order.pause()
        try order.send()
        try order.send()
        #expect(server.sent == [])

        order.now = 150
        try order.send(answer: .serverError(Self.protocolError(503)))
        #expect(order.delays.completeRound() == 60)
        try order.send(answer: .serverError(Self.protocolError(503)))
        #expect(order.delays.completeRound() == 120)

        try order.send(answer: .protocolError(Self.protocolError(429)))
        try order.send()
        #expect(server.sent.count == 3)
        #expect(order.delays.current == 60)

        order.now = 450
        try order.send()
        #expect(server.sent.count == 4)
        #expect(try order.isStored() == false)
        #expect(order.pause() == 150)
    }

    enum EndOfFailures: CaseIterable {
        case delivered
        case refusedForNow
        case pausedByAnotherOfItsName
    }

    @Test("The delay is the first one again once the failed operation is delivered, gets another answer or is paused", arguments: [
        (.delivered, false),
        (.refusedForNow, true),
        (.pausedByAnotherOfItsName, true)
    ] as [(EndOfFailures, Bool)])
    func delayEndsWithTheFailures(end: EndOfFailures, isStored: Bool) throws {
        let order = try SingleOperation(server)
        try order.send(answer: .serverError(Self.protocolError(503)))
        try order.send(answer: .serverError(Self.protocolError(503)))
        #expect(order.delays.completeRound() == 120)

        switch end {
        case .delivered:
            try order.send()
        case .refusedForNow:
            try order.send(answer: .validationError(ValidationError(status: .validationError, validationMessages: [])))
        case .pausedByAnotherOfItsName:
            order.pause()
            try order.send()
        }

        #expect(order.delays.current == 60)
        #expect(try order.isStored() == isStored)
    }

    @Test("A failure after a pause makes the delay longer when the operation has been sent before the pause")
    func pauseDoesNotForgetEarlierAttempts() throws {
        let order = try SingleOperation(server)
        try order.send(answer: .serverError(Self.protocolError(503)))
        order.pause()
        try order.send()

        order.now = 150
        try order.send(answer: .serverError(Self.protocolError(503)))

        #expect(server.sent.count == 2)
        #expect(order.delays.completeRound() == 120)
    }

    @Test("Advertising identifiers are never sent again, whatever the server answers", arguments: [
        .protocolError(protocolError(429)),
        .serverError(protocolError(503)),
        .connectionError,
        .validationError(ValidationError(status: .validationError, validationMessages: []))
    ] as [MindboxError])
    func identifiersAreNotSentAgain(error: MindboxError) throws {
        let pauses = DeliveryPauseManager()
        let database = try MockDatabaseRepository(inMemory: true)
        let identifiers = Event(type: .trackingIdsUpdated, body: "{}")
        try database.create(event: identifiers)
        server.answers[identifiers.transactionId] = .failure(error)

        OperationQueue().addOperations([DeliveryOperation(
            databaseRepository: database, eventRepository: server, event: identifiers, pauseManager: pauses, retryDelayManager: DeliveryRetryDelayManager()
        )], waitUntilFinished: true)

        #expect(server.sent == [identifiers.transactionId])
        #expect(try database.countEvents() == 0)
        #expect(pauses.remainingPause(for: identifiers.deliveryOperationKey) == nil)
    }

    @Test("An operation the app has named like a visit does not share its pause")
    func visitAndOperationOfTheSameNameHaveTheirOwnPauses() {
        let visit = Event(type: .trackVisit, body: "{}")
        let operation = Self.operation(visit.deliveryOperationName)

        #expect(operation.deliveryOperationName == visit.deliveryOperationName)
        #expect(operation.deliveryOperationKey != visit.deliveryOperationKey)
    }

    @MainActor
    @Test("An operation tells the server how long it has waited on the phone", arguments: [0, 100])
    func operationTellsItsAge(retriedAgo: TimeInterval) throws {
        let database = try MockDatabaseRepository(inMemory: true)
        let stored = CDEvent(context: database.persistentContainer.viewContext)
        stored.transactionId = "1"
        stored.type = Event.Operation.customEvent.rawValue
        stored.body = "{}"
        stored.timestamp = Date().timeIntervalSince1970 - 3600
        stored.retryTimestamp = retriedAgo == 0 ? 0 : Date().timeIntervalSince1970 - retriedAgo

        let event = try #require(Event(stored))

        #expect((3_600_000..<3_720_000).contains(event.dateTimeOffset))
    }

    // MARK: - Delay between the passes

    @Test("A failed operation waits for a delay, which grows when its repeat fails too and not when another one is sent")
    func failedOperationWaitsForTheDelay() async throws {
        let database = try ScriptedDatabase()
        let order = Self.operation("Order")
        let cart = Self.operation("Cart")
        server.answers[order.transactionId] = .failure(.serverError(Self.protocolError(503)))
        try database.create(event: order)
        let delivery = delivery(of: database, to: server, spread: 0.8)

        await runPass(of: delivery, on: database, due: order)
        await runPass(of: delivery, on: database, due: order)
        try await runPass(of: delivery, on: database, madeNow: cart)

        #expect(database.delays == [80, 80, 160])
        #expect(server.sent == [order, order, cart].map(\.transactionId))
    }

    @Test("An operation that waits is sent by itself when the delay is over")
    func waitingOperationIsSentAfterTheDelay() async throws {
        let database = try ScriptedDatabase()
        let order = Self.operation("Order")
        try database.create(event: order)
        database.onEmptyQuery = { database.makeDue(order) }
        let delivery = delivery(of: database, to: server, firstDelay: 0.1)

        delivery.canScheduleOperations = true
        let sent = await pollUntil { server.sent } condition: { !$0.isEmpty }

        #expect(sent == [order.transactionId])
        #expect(database.delays.first == 0.1)
    }

    enum EndOfFailure: CaseIterable {
        case nothingIsStored
        case databaseDroppedTheOldest
        case newInstallation
    }

    @Test("The delay is the first one again when no failed operation is left", arguments: EndOfFailure.allCases)
    func delayStartsAnew(after end: EndOfFailure) async throws {
        let database = try ScriptedDatabase()
        let order = Self.operation("Order")
        let cart = Self.operation("Cart")
        server.answers[order.transactionId] = .failure(.serverError(Self.protocolError(503)))
        server.answers[cart.transactionId] = .failure(.connectionError)
        try database.create(event: order)
        try database.update(event: order)
        let delivery = delivery(of: database, to: server)
        await runPass(of: delivery, on: database, due: order)
        await runPass(of: delivery, on: database)
        #expect(database.delays == [100, 200])

        switch end {
        case .nothingIsStored:
            server.answers[cart.transactionId] = .failure(.serverError(Self.protocolError(503)))
            try database.delete(event: order)
            try await runPass(of: delivery, on: database, madeNow: cart)
        case .databaseDroppedTheOldest:
            database.mostEvents = 1
            try await runPass(of: delivery, on: database, madeNow: cart)
            #expect(try database.storedTransactionIds(among: [order.transactionId, cart.transactionId]) == [cart.transactionId])
        case .newInstallation:
            delivery.resetDeliveryPausesAndRetryDelay()
        }
        await runPass(of: delivery, on: database)

        #expect(database.delays.last == 100)
    }

    // MARK: - An operation made while a pass ends

    enum EndOfPass: CaseIterable {
        case nothingToSend
        case databaseFailed
        case cancelled
    }

    @Test("An operation made while a pass ends is sent without waiting for the delay", arguments: EndOfPass.allCases)
    func operationMadeAtTheEndOfAPassIsSent(end: EndOfPass) async throws {
        let database = try ScriptedDatabase()
        let first = Self.operation("First")
        let late = Self.operation("Late")
        try database.create(event: first)
        let delivery = delivery(of: database, to: server)
        let makeLate = { database.createDue(late) }

        switch end {
        case .nothingToSend:
            database.onEmptyQuery = makeLate
        case .databaseFailed:
            database.onFailedQuery = makeLate
        case .cancelled:
            cancel(delivery, whileSending: first, to: server, restarts: true, then: makeLate)
            database.makeDue(first)
        }
        delivery.canScheduleOperations = true
        let sent = await pollUntil { server.sent } condition: { $0.contains(late.transactionId) }

        #expect(sent == (end == .cancelled ? [first, late] : [late]).map(\.transactionId))
    }

    @Test("When the background time is over, an operation made at that moment waits for the delay")
    func nothingIsSentAfterTheBackgroundTime() async throws {
        let database = try ScriptedDatabase()
        let late = Self.operation("Late")
        try database.create(event: Self.operation("First"))
        let delivery = delivery(of: database, to: server)
        database.onEmptyQuery = {
            delivery.cancelAllOperations(restartsRequestedPass: false)
            database.createDue(late)
        }

        await runPass(of: delivery, on: database)

        #expect(server.sent == [])
        #expect(database.delays == [100])
    }

    enum CutShort: CaseIterable {
        case backgroundTimeIsOver
        case nothingNewIsMade
    }

    // FIXME: The second delivery shows only that there was time enough to send. Let GuaranteedDeliveryManager take its queue
    // through init, then wait here for an operation added to that queue after the cancelled pass.
    @Test("A cancelled pass does not start again by itself", arguments: CutShort.allCases)
    func cancelledPassDoesNotStartAgain(reason: CutShort) async throws {
        let database = try ScriptedDatabase()
        let first = Self.operation("First")
        let second = Self.operation("Second")
        let late = Self.operation("Late")
        try database.create(event: first)
        try database.create(event: second)
        let delivery = delivery(of: database, to: server)
        database.makeDue(first, second)
        switch reason {
        case .backgroundTimeIsOver:
            cancel(delivery, whileSending: second, to: server, restarts: false) { database.createDue(late) }
        case .nothingNewIsMade:
            cancel(delivery, whileSending: second, to: server, restarts: true) {}
        }

        delivery.canScheduleOperations = true
        _ = await pollUntil { server.sent.count == 2 && delivery.state.isIdle } condition: { $0 }
        try await restartAnotherCancelledPass()

        #expect(delivery.state.isIdle)
        #expect(server.sent == [first, second].map(\.transactionId))
        #expect(database.delays == [])
    }

    // MARK: - Setup

    private func delivery(of database: ScriptedDatabase, to server: ScriptedServer, firstDelay: TimeInterval = 100, spread: Double = 1) -> GuaranteedDeliveryManager {
        let delivery = GuaranteedDeliveryManager(
            persistenceStorage: persistenceStorage,
            databaseRepository: database,
            eventRepository: server,
            retryDeadline: firstDelay,
            maxRetryDeadline: 3200,
            random: { _ in spread }
        )
        deliveries.append(delivery)
        return delivery
    }

    private func runPass(of delivery: GuaranteedDeliveryManager, on database: ScriptedDatabase, due event: Event? = nil) async {
        if let event {
            database.makeDue(event)
        }
        await waitForPass(of: delivery, on: database) { delivery.canScheduleOperations = true }
    }

    private func runPass(of delivery: GuaranteedDeliveryManager, on database: ScriptedDatabase, madeNow event: Event) async throws {
        await waitForPass(of: delivery, on: database) { database.createDue(event) }
        try #require(server.sent.contains(event.transactionId))
    }

    private func waitForPass(of delivery: GuaranteedDeliveryManager, on database: ScriptedDatabase, _ start: () -> Void) async {
        let passes = database.delays.count
        start()
        let isOver = await pollUntil { delivery.state.isWaitingForRetry && database.delays.count > passes } condition: { $0 }
        #expect(isOver, "the pass has not ended")
    }

    private func cancel(
        _ delivery: GuaranteedDeliveryManager,
        whileSending event: Event,
        to server: ScriptedServer,
        restarts: Bool,
        then action: @escaping () -> Void
    ) {
        server.onSend = { [weak delivery] sent in
            guard sent.transactionId == event.transactionId else { return }
            delivery?.cancelAllOperations(restartsRequestedPass: restarts)
            action()
        }
    }

    private func restartAnotherCancelledPass() async throws {
        let server = ScriptedServer()
        let database = try ScriptedDatabase()
        let first = Self.operation("First")
        let late = Self.operation("Late")
        try database.create(event: first)
        let delivery = delivery(of: database, to: server)
        cancel(delivery, whileSending: first, to: server, restarts: true) { database.createDue(late) }
        database.makeDue(first)

        delivery.canScheduleOperations = true

        let sent = await pollUntil { server.sent } condition: { $0.contains(late.transactionId) }
        try #require(sent.contains(late.transactionId))
    }

    fileprivate static func operation(_ name: String) -> Event {
        Event(type: .customEvent, body: BodyEncoder(encodable: CustomEvent(name: name, payload: "{}")).body)
    }

    private static func protocolError(_ code: Int) -> ProtocolError {
        ProtocolError(status: code >= 500 ? .internalServerError : .protocolError, errorMessage: "", httpStatusCode: code)
    }
}

private final class SingleOperation {
    var now: TimeInterval = 0
    let delays = DeliveryRetryDelayManager(random: { _ in 1 })
    private lazy var pauses = DeliveryPauseManager(now: { [unowned self] in now }, random: \.lowerBound)
    private let database: MockDatabaseRepository
    private let event = DeliveryPassTests.operation("Order")
    private let server: ScriptedServer

    init(_ server: ScriptedServer) throws {
        self.server = server
        database = try MockDatabaseRepository(inMemory: true)
        try database.create(event: event)
    }

    func isStored() throws -> Bool { try database.countEvents() == 1 }

    @discardableResult
    func pause() -> TimeInterval? { pauses.register(.throttled, for: event.deliveryOperationKey) }

    func send(answer: MindboxError? = nil) throws {
        server.answers[event.transactionId] = answer.map(Result.failure) ?? .success(())
        let stored = try #require(try database.query(fetchLimit: 1, retryDeadline: -60).first)
        OperationQueue().addOperations([DeliveryOperation(
            databaseRepository: database, eventRepository: server, event: stored, pauseManager: pauses, retryDelayManager: delays
        )], waitUntilFinished: true)
        #expect(try database.query(fetchLimit: 1, retryDeadline: 60).isEmpty)
    }
}

private final class ScriptedServer: EventRepository {
    @Locked var answers: [String: Result<Void, MindboxError>] = [:]
    @Locked var onSend: ((Event) -> Void)?
    @Locked private(set) var sent: [String] = []

    func send(event: Event, completion: @escaping (Result<Void, MindboxError>) -> Void) {
        sent.append(event.transactionId)
        onSend?(event)
        completion(answers[event.transactionId] ?? .success(()))
    }

    func send<T>(type: T.Type, event: Event, completion: @escaping (Result<T, MindboxError>) -> Void) where T: Decodable {}

    func sendRaw(event: Event, completion: @escaping (Result<Data, MindboxError>) -> Void) {}

    func cancelAllRequests() {}
}

private final class ScriptedDatabase: MBDatabaseRepository {
    @Locked var mostEvents = 10_000
    @Locked var onEmptyQuery: (() -> Void)?
    @Locked var onFailedQuery: (() -> Void)?
    @Locked private(set) var delays: [TimeInterval] = []
    @Locked private var due: Set<String> = []

    convenience init() throws {
        try self.init(persistentContainer: DI.injectOrFail(DatabaseLoaderProtocol.self).makeInMemoryContainer())
    }

    override var limit: Int { mostEvents }

    func makeDue(_ events: Event...) {
        due.formUnion(events.map(\.transactionId))
    }

    func createDue(_ event: Event) {
        makeDue(event)
        #expect(throws: Never.self) { try create(event: event) }
    }

    override func query(fetchLimit: Int, retryDeadline: TimeInterval) throws -> [Event] {
        if let makeEvent = onFailedQuery {
            onFailedQuery = nil
            makeEvent()
            throw NSError(domain: "ScriptedDatabase", code: 1)
        }
        let events = try super.query(fetchLimit: 100, retryDeadline: -60).filter { due.contains($0.transactionId) }.prefix(fetchLimit)
        due.subtract(events.map(\.transactionId))
        guard events.isEmpty else { return Array(events) }
        delays.append(retryDeadline)
        if let makeEvent = onEmptyQuery {
            onEmptyQuery = nil
            makeEvent()
        }
        return []
    }
}
