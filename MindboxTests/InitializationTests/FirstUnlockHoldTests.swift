//
//  FirstUnlockHoldTests.swift
//  MindboxTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
import UIKit
import CoreData
@testable import Mindbox

@Suite("Launch before the first unlock after a reboot", .serialized)
final class FirstUnlockHoldTests {

    private let storage = MockPersistenceStorage()
    private let phone = Phone()
    private let databaseRepository: MockDatabaseRepository
    private let manager: GuaranteedDeliveryManager
    private let configuration: MBConfiguration
    private let storeDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let targetQueue = DispatchQueue(label: "test-first-unlock-target")
    private let controllerQueue: DispatchQueue
    private let savedIsInitializationCalled: Bool
    private let savedIsInstalledBeforeInit: Bool
    private var coreController: CoreController?

    init() throws {
        TestConfiguration.configure()
        databaseRepository = try MockDatabaseRepository(inMemory: true)
        manager = GuaranteedDeliveryManager(
            persistenceStorage: storage,
            databaseRepository: try MockDatabaseRepository(inMemory: true),
            eventRepository: DI.injectOrFail(EventRepository.self)
        )
        configuration = try MBConfiguration(plistName: "TestConfig1")
        controllerQueue = DispatchQueue(label: "test-first-unlock-controller", target: targetQueue)
        savedIsInitializationCalled = SessionTemporaryStorage.shared.isInitializationCalled
        savedIsInstalledBeforeInit = SessionTemporaryStorage.shared.isInstalledFromPersistenceStorageBeforeInitSDK
        SessionTemporaryStorage.shared.isInitializationCalled = false
    }

    deinit {
        phone.isUnlocked = true
        becomeActive()
        manager.canScheduleOperations = false
        try? FileManager.default.removeItem(at: storeDirectory)
        SessionTemporaryStorage.shared.isInitializationCalled = savedIsInitializationCalled
        SessionTemporaryStorage.shared.isInstalledFromPersistenceStorageBeforeInitSDK = savedIsInstalledBeforeInit
    }

    @Test("The start waits for the unlock and continues the old installation: same ids, no second installation, no lost event")
    func heldStartContinuesTheOldInstallation() async throws {
        let click = Event(type: .trackClick, body: "{}")
        try databaseRepository.create(event: click)
        let controller = makeController()

        controller.initialization(configuration: configuration)
        controller.apnsTokenDidUpdate(token: "token")
        await settle()
        #expect(storage.deviceUUID == nil)
        #expect(storage.apnsToken == nil)
        #expect(!SessionTemporaryStorage.shared.isInitializationCalled)

        makeOldInstallationReadable()
        Self.protectedDataBecomesAvailable()
        becomeActive()
        await settle()

        #expect(SessionTemporaryStorage.shared.isInitializationCalled)
        #expect(storage.deviceUUID == "old-device")
        let events = try databaseRepository.query(fetchLimit: 100)
        #expect(events.filter { $0.type != .infoUpdated }.map(\.transactionId) == [click.transactionId])
        let tokenEvent = try #require(events.first { $0.type == .infoUpdated })
        let body = try JSONDecoder().decode(MobileApplicationInfoUpdated.self, from: Data(tokenEvent.body.utf8))
        #expect(body.instanceId == "old-instance")
        #expect(body.version == 5)
    }

    @Test("An app that becomes active before the unlock, as on an answered call, keeps waiting and continues the old installation after it")
    func activeAppBeforeTheUnlockKeepsWaiting() async throws {
        let controller = makeController()
        controller.initialization(configuration: configuration)

        becomeActive()
        await settle()
        #expect(!SessionTemporaryStorage.shared.isInitializationCalled)
        #expect(!storage.isInstalled)

        phone.isUnlocked = true
        makeOldInstallationReadable()
        Self.protectedDataBecomesAvailable()
        await settle()

        #expect(SessionTemporaryStorage.shared.isInitializationCalled)
        #expect(storage.deviceUUID == "old-device")
        #expect(try installationEventCount() == 0)
    }

    @Test("A first installation launched before the unlock waits for the active app, registers once even when the token came first, and sends the operation made meanwhile after it")
    func firstInstallationWaitsForTheActiveApp() async throws {
        let controller = makeController()
        controller.apnsTokenDidUpdate(token: "token")
        controller.initialization(configuration: configuration)
        let operation = makeOperationRightAfterTheCall()
        try databaseRepository.create(event: operation)

        phone.isUnlocked = true
        Self.protectedDataBecomesAvailable()
        await settle()
        #expect(storage.deviceUUID == nil)

        becomeActive()
        becomeActive()
        await settle()

        #expect(storage.isInstalled)
        let events = try databaseRepository.query(fetchLimit: 100)
        #expect(events.map(\.type) == [.installed, .customEvent])
        #expect(events.last?.transactionId == operation.transactionId)
    }

    @Test(
        "A new endpoint after a held start erases the events of the old one and sends the operation made after the initialization call",
        arguments: [NSSQLiteStoreType, NSInMemoryStoreType]
    )
    func newEndpointKeepsOnlyTheOperationMadeAfterTheCall(storeType: String) async throws {
        let databaseRepository = try makeDatabaseRepository(storeType: storeType)
        try databaseRepository.create(event: Event(type: .customEvent, body: "{}"))
        let controller = makeController(databaseRepository: databaseRepository)
        controller.apnsTokenDidUpdate(token: "new-token")
        controller.initialization(configuration: configuration)
        let operation = makeOperationRightAfterTheCall()
        try databaseRepository.create(event: operation)

        makeOldInstallationReadable()
        storage.configuration = try MBConfiguration(endpoint: "old-endpoint", domain: configuration.domain)
        Self.protectedDataBecomesAvailable()
        await settle()

        #expect(storage.deviceUUID == "old-device")
        let events = try databaseRepository.query(fetchLimit: 100)
        #expect(events.map(\.type) == [.installed, .customEvent])
        #expect(events.last?.transactionId == operation.transactionId)
    }

    @Test("A clock moved back before or during the held start does not decide which events a new endpoint erases")
    func newEndpointKeepsOnlyTheOperationMadeAfterTheCallWhateverTheClock() async throws {
        let databaseRepository = try makeDatabaseRepository(storeType: NSSQLiteStoreType)
        let hour: TimeInterval = 3600
        try databaseRepository.create(event: Event(type: .customEvent, body: "{}", enqueueDate: Date(timeIntervalSinceNow: hour)))
        let controller = makeController(databaseRepository: databaseRepository)
        controller.initialization(configuration: configuration)
        let operation = Event(type: .customEvent, body: "{}", enqueueDate: Date(timeIntervalSinceNow: -hour))
        try databaseRepository.create(event: operation)

        makeOldInstallationReadable()
        storage.configuration = try MBConfiguration(endpoint: "old-endpoint", domain: configuration.domain)
        Self.protectedDataBecomesAvailable()
        await settle()

        let events = try databaseRepository.query(fetchLimit: 100)
        #expect(events.filter { $0.type == .customEvent }.map(\.transactionId) == [operation.transactionId])
        #expect(events.contains { $0.type == .installed })
    }

    @Test("Two endpoints given during the held start leave only the installation of the last one")
    func lastEndpointOfTheHeldStartInstallsOnce() async throws {
        let controller = makeController()
        controller.initialization(configuration: try MBConfiguration(endpoint: "first-endpoint", domain: configuration.domain))
        controller.initialization(configuration: configuration)

        phone.isUnlocked = true
        becomeActive()
        await settle()

        #expect(try installationEventCount() == 1)
    }

    @Test("A queue filled during the held start drops its oldest operation, not the installation")
    func fullQueueKeepsTheInstallation() async throws {
        databaseRepository.tempLimit = 2
        let controller = makeController()
        controller.initialization(configuration: configuration)
        try databaseRepository.create(event: makeOperationRightAfterTheCall())
        let newest = makeOperationRightAfterTheCall()
        try databaseRepository.create(event: newest)

        phone.isUnlocked = true
        becomeActive()
        await settle()
        try databaseRepository.countEvents()

        let events = try databaseRepository.query(fetchLimit: 100)
        #expect(events.map(\.type) == [.installed, .customEvent])
        #expect(events.last?.transactionId == newest.transactionId)
    }

    @Test("A readable installation starts at once, without a check for the unlock: an ordinary locked screen")
    func readableInstallationStartsAtOnce() async {
        makeOldInstallationReadable()
        var checks = 0
        let controller = makeController(hasBeenUnlockedSinceBoot: {
            checks += 1
            return false
        })

        controller.initialization(configuration: configuration)
        await settle()

        #expect(SessionTemporaryStorage.shared.isInitializationCalled)
        #expect(checks == 0)
    }

    @Test("An empty storage on a phone unlocked since boot is a first installation and registers at once")
    func emptyStorageAfterTheUnlockRegistersAtOnce() async throws {
        phone.isUnlocked = true
        let controller = makeController()

        controller.initialization(configuration: configuration)
        await settle()

        #expect(try installationEventCount() == 1)
    }

    @Test("An unlock between the check and the hold still continues the start")
    func unlockDuringTheCheckContinuesTheStart() async {
        let posted = DispatchSemaphore(value: 0)
        let controller = makeController(hasBeenUnlockedSinceBoot: { [weak self] in
            self?.makeOldInstallationReadable()
            DispatchQueue.global().async {
                Self.protectedDataBecomesAvailable()
                posted.signal()
            }
            if posted.wait(timeout: .now() + 0.3) == .success { posted.signal() }
            return false
        })

        controller.initialization(configuration: configuration)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                _ = posted.wait(timeout: .now() + 10)
                continuation.resume()
            }
        }
        await settle()

        #expect(SessionTemporaryStorage.shared.isInitializationCalled)
    }

    // MARK: - Helpers

    private func makeDatabaseRepository(storeType: String) throws -> MockDatabaseRepository {
        let model = try DI.injectOrFail(DatabaseLoaderProtocol.self).makeInMemoryContainer().managedObjectModel
        let container = NSPersistentContainer(name: "FirstUnlockHoldTests", managedObjectModel: model)
        let store = NSPersistentStoreDescription(url: storeDirectory.appendingPathComponent("events.sqlite"))
        store.type = storeType
        container.persistentStoreDescriptions = [store]
        try FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
        var loadError: Error?
        container.loadPersistentStores { loadError = $1 }
        if let loadError { throw loadError }
        return try MockDatabaseRepository(persistentContainer: container)
    }

    private func makeController(
        databaseRepository: MockDatabaseRepository? = nil,
        hasBeenUnlockedSinceBoot: (() -> Bool)? = nil
    ) -> CoreController {
        let controller = CoreController(
            persistenceStorage: storage,
            utilitiesFetcher: DI.injectOrFail(UtilitiesFetcher.self),
            databaseRepository: databaseRepository ?? self.databaseRepository,
            guaranteedDeliveryManager: manager,
            sessionManager: MockSessionManager(),
            inAppMessagesManager: DI.injectOrFail(InAppCoreManagerProtocol.self),
            uuidDebugService: DI.injectOrFail(UUIDDebugService.self),
            trackingIdsResolver: DI.injectOrFail(TrackingIdsResolver.self),
            trackingHostResolver: DI.injectOrFail(TrackingHostResolver.self),
            pushDeliveryConfirmationQueue: DI.injectOrFail(PushDeliveryConfirmationQueue.self),
            controllerQueue: controllerQueue,
            userVisitManager: DI.injectOrFail(UserVisitManagerProtocol.self),
            hasBeenUnlockedSinceBoot: hasBeenUnlockedSinceBoot ?? { [phone] in phone.isUnlocked }
        )
        coreController = controller
        return controller
    }

    private func makeOperationRightAfterTheCall() -> Event {
        Event(type: .customEvent, body: "{}", enqueueDate: Date(timeIntervalSinceNow: 0.00001))
    }

    private func makeOldInstallationReadable() {
        storage.configuration = configuration
        storage.deviceUUID = "old-device"
        storage.applicationInstanceId = "old-instance"
        storage.applicationInfoUpdateVersion = 4
        storage.apnsToken = "token"
        storage.needUpdateInfoOnce = false
        storage.isNotificationsEnabled = true
        storage.installationDate = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private static func protectedDataBecomesAvailable() {
        NotificationCenter.default.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
    }

    private func becomeActive() {
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    private func installationEventCount() throws -> Int {
        try databaseRepository.query(fetchLimit: 100)
            .filter { $0.type == .installed || $0.type == .installedWithoutCustomer }
            .count
    }

    private func settle() async {
        for _ in 0..<2 {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                targetQueue.async { continuation.resume() }
            }
        }
    }
}

private final class Phone {
    var isUnlocked = false
}

@Suite("FirstUnlockProbe")
final class FirstUnlockProbeTests {

    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    @Test("Only a refused write means that the phone has not been unlocked", arguments: [(0o700, true), (0o500, false)])
    func refusedWriteMeansLocked(permissions: Int, unlocked: Bool) throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: permissions]
        )

        #expect(FirstUnlockProbe.hasBeenUnlockedSinceBoot(writingTo: directory) == unlocked)
    }

    @Test("A write that fails for another reason does not hold the SDK")
    func anotherFailureDoesNotHoldTheStart() {
        #expect(FirstUnlockProbe.hasBeenUnlockedSinceBoot(writingTo: directory))
    }
}
