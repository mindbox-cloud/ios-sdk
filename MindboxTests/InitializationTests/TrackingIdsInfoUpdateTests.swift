//
//  TrackingIdsInfoUpdateTests.swift
//  MindboxTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation
import Testing
@testable import Mindbox

@Suite("Tracking ids InfoUpdated", .serialized, .tags(.trackingIds))
@MainActor
struct TrackingIdsInfoUpdateTests {

    private let storage: PersistenceStorage
    private let coreController: CoreController
    private let controllerQueue: DispatchQueue
    private let databaseRepository: DatabaseRepositoryProtocol
    private let zeros = UUID(uuid: UUID_NULL)

    init() throws {
        TestConfiguration.configure()
        Self.registerTrackingHostResolver {
            TrackingHostResolver(persistenceStorage: DI.injectOrFail(PersistenceStorage.self),
                                 declaredTrackingDomains: ["api-tracking.mindbox.ru"])
        }

        storage = DI.injectOrFail(PersistenceStorage.self)
        storage.reset()
        coreController = DI.injectOrFail(CoreController.self)
        controllerQueue = coreController.controllerQueue
        databaseRepository = DI.injectOrFail(DatabaseRepositoryProtocol.self)
        try databaseRepository.erase()
        EmbeddedBlockAppPresence.shared.reset()
    }

    @Test("An advertising id given before the start of an installed app waits for that start")
    func identifierGivenBeforeTheStartWaitsForIt() async throws {
        try await initialize()
        SessionTemporaryStorage.shared.isInitializationCalled = false

        await update(UUID())
        #expect(try trackingIdsEventCount() == 0)

        try await initialize()
        #expect(try trackingIdsEventCount() == 1)
        cleanup()
    }

    @Test("A consent taken back and given again at once makes an update for each of the two calls")
    func eachOfTwoCallsInARowMakesAnUpdate() async throws {
        try await initialize()
        let id = UUID()
        await update(id)
        #expect(try trackingIdsEventCount() == 1)

        controllerQueue.suspend()
        coreController.advertisingIdentifierDidUpdate(nil)
        coreController.advertisingIdentifierDidUpdate(id)
        controllerQueue.resume()
        await drainControllerQueue()

        #expect(try trackingIdsEventCount() == 3)
        cleanup()
    }

    @Test("A Keepalive that finds a tracking host the setter call lacked claims the id first, so a revoke in the next launch clears it")
    func keepaliveWithANewTrackingHostClaimsTheIdFirst() async throws {
        try await initialize()
        storage.operationsDomainFromConfig = "proxy.client.ru"
        await update(UUID())
        #expect(try trackingIdsEventCount() == 0)

        storage.operationsDomainFromConfig = nil
        storage.lastInfoUpdateDate = nil
        NotificationCenter.default.post(
            name: .receivedPushTokenKeepaliveFromTheMobileConfig,
            object: nil,
            userInfo: [Constants.Notification.pushTokenKeepalive: "0.00:00:01"]
        )
        await drainControllerQueue()

        #expect(try trackingIdsEventCount() == 1)
        #expect(nextLaunchClaims(zeros))
        cleanup()
    }

    @Test("The setter's InfoUpdated leaves the Keepalive clock alone")
    func setterEventLeavesTheKeepaliveClockAlone() async throws {
        try await initialize()
        let lastInfoUpdate = Date(timeIntervalSince1970: 1_700_000_000)
        storage.lastInfoUpdateDate = lastInfoUpdate

        await update(UUID())

        #expect(try trackingIdsEventCount() == 1)
        #expect(storage.lastInfoUpdateDate == lastInfoUpdate)
        cleanup()
    }

    private static func registerTrackingHostResolver(_ make: @escaping () -> TrackingHostResolver) {
        let baseBuilder = MBInject.buildTestContainer
        MBInject.buildTestContainer = {
            let container = baseBuilder()
            container.register(TrackingHostResolver.self) { make() }
            return container
        }
        MBInject.mode = .test
        MBInject.buildTestContainer = baseBuilder
    }

    private func initialize() async throws {
        coreController.initialization(configuration: try MBConfiguration(plistName: "TestConfig1"))
        await drainControllerQueue()
    }

    private func update(_ identifier: UUID?) async {
        coreController.advertisingIdentifierDidUpdate(identifier)
        await drainControllerQueue()
    }

    private func nextLaunchClaims(_ identifier: UUID?) -> Bool {
        let trackingIdsResolver = TrackingIdsResolver()
        trackingIdsResolver.update(identifier: identifier)
        return TrackingIdsChangeDetector(trackingIdsResolver: trackingIdsResolver,
                                         trackingHostResolver: DI.injectOrFail(TrackingHostResolver.self),
                                         persistenceStorage: storage).claimPendingChange()
    }

    private func drainControllerQueue() async {
        await withCheckedContinuation { continuation in
            controllerQueue.async {
                continuation.resume()
            }
        }
    }

    private func trackingIdsEventCount() throws -> Int {
        try databaseRepository.query(fetchLimit: 100).filter { $0.type == .trackingIdsUpdated }.count
    }

    private func cleanup() {
        storage.reset()
        storage.userVisitCount = 0
        SessionTemporaryStorage.shared.erase()
        SessionTemporaryStorage.shared.isInstalledFromPersistenceStorageBeforeInitSDK = false
    }
}
