//
//  App.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Combine
import Synchronization
import Testing
import UIKit
@preconcurrency @testable import Mindbox

@MainActor
final class App {
    private static var running: App?
    private static var installedCount = 0
    private static let sessionBeforeAnySDK = sessionValues()

    let endpoint: String
    let server = Server()
    private let permission = NotificationPermission()
    private let appGroup: String
    private let pauseBeforeResending: TimeInterval?
    private let manifest: PrivacyManifest
    private var hasAskedForConfig = false
    private var readConfigs = CurrentValueSubject<Int, Never>(0)
    private var countOfReadConfigs: AnyCancellable?

    enum Folder {
        case ofItsOwn
        case sharedWithPushExtension
    }

    init(folder: Folder = .ofItsOwn, pauseBeforeResending: TimeInterval? = nil, trackingDomains: Set<String> = []) async throws {
        LogFolder.letItBeRead()
        _ = Self.sessionBeforeAnySDK
        let previous = Self.running
        Self.running = nil
        try await previous?.stop()

        self.pauseBeforeResending = pauseBeforeResending
        manifest = PrivacyManifest(trackingDomains: trackingDomains)
        Self.installedCount += 1
        endpoint = "integration-\(Self.installedCount)"
        appGroup = switch folder {
        case .ofItsOwn: "group.cloud.Mindbox.integration.\(Self.installedCount)"
        case .sharedWithPushExtension: MBUtilitiesFetcher().applicationGroupIdentifier
        }
        if previous?.appGroup == appGroup {
            try previous?.closeDatabase()
        }
        try eraseDisk()
        Network.connect(server, endpoint: endpoint)
        assemble()
        Self.running = self
    }

    var allowsNotifications: Bool {
        get { permission.isGranted }
        set { permission.isGranted = newValue }
    }

    var trackingDomains: Set<String> {
        get { manifest.trackingDomains }
        set { manifest.trackingDomains = newValue }
    }

    var complaintsAboutManifest: [String] { manifest.complaints }

    func launch(endpoint: String? = nil, operationsDomain: String? = nil) throws {
        launch(try MBConfiguration(endpoint: endpoint ?? self.endpoint, domain: "api.example.com", operationsDomain: operationsDomain))
    }

    func launch(_ configuration: MBConfiguration) {
        Network.connect(server, endpoint: configuration.endpoint)
        Mindbox.shared.initialization(configuration: configuration)
    }

    func relaunch() async throws {
        try await quit()
        try launch()
        try await finishStart()
    }

    func quit() async throws {
        try await finishStart()
        try await deliverEverything()
        try await die()
    }

    func die() async throws {
        try await finishCalls()
        let defaults = try #require(UserDefaults(suiteName: appGroup))
        let storedAtDeath = defaults.persistentDomain(forName: appGroup) ?? [:]
        cancelDelivery()
        try await waitForDelivery("the end of the cancelled delivery") { !$0.isDelivering }
        try closeDatabase()
        defaults.setPersistentDomain(storedAtDeath, forName: appGroup)
        assemble()
    }

    func forgetRegistration() {
        DI.injectOrFail(PersistenceStorage.self).installationDate = nil
    }

    func storeCalledOperations() async throws {
        let _: Void = try await callback("the end of the operations already called") { done in
            Mindbox.shared.executeSyncOperation(operationSystemName: "Integration.Stop", json: "") { @Sendable _ in done(()) }
        }
    }

    func becomeActive() {
        hasAskedForConfig = true
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    func enterBackground() async throws {
        try await finishStart()
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    func leaveDelivery(_ record: String) throws {
        let files = FileManager.default
        let group = try #require(files.containerURL(forSecurityApplicationGroupIdentifier: appGroup))
        let folder = group.appendingPathComponent("MindboxPushDeliveryConfirmations", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(record.utf8).write(to: folder.appendingPathComponent("\(UUID().uuidString).json"), options: .atomic)
    }

    private func assemble() {
        MBInject.mode = .standard
        MBInject.container.register(UtilitiesFetcher.self) { @Sendable [appGroup] in UtilitiesWithAppGroup(appGroup) }
        MBInject.container.register(UNAuthorizationStatusProviding.self, scope: .transient) { @Sendable [permission] in permission }
        MBInject.container.register(TrackingHostResolver.self) { @Sendable [manifest] in
            TrackingHostResolver(
                persistenceStorage: DI.injectOrFail(PersistenceStorage.self),
                declaredTrackingDomains: manifest.trackingDomains,
                misconfigurationHandler: manifest.complain
            )
        }
        if let pauseBeforeResending {
            MBInject.container.register(GuaranteedDeliveryManager.self) { @Sendable in
                GuaranteedDeliveryManager(
                    persistenceStorage: DI.injectOrFail(PersistenceStorage.self),
                    databaseRepository: DI.injectOrFail(DatabaseRepositoryProtocol.self),
                    eventRepository: DI.injectOrFail(EventRepository.self),
                    retryDeadline: pauseBeforeResending
                )
            }
        }
        forgetSession()
        hasAskedForConfig = false
        countConfigs()
        Mindbox.shared.assembly()
    }

    private func stop() async throws {
        try await finishCalls()
        cancelDelivery()
    }

    private func finishCalls() async throws {
        try await finishStart()
        try await finishReadingConfig()
        try await storeCalledOperations()
    }

    private func finishReadingConfig() async throws {
        guard hasAskedForConfig else { return }
        try await waitForConfig(1)
    }

    private func countConfigs() {
        readConfigs = CurrentValueSubject(0)
        countOfReadConfigs = NotificationCenter.default.publisher(for: .mobileConfigDownloadConcluded)
            .scan(0) { @Sendable count, _ in count + 1 }
            .subscribe(readConfigs)
    }

    private func waitForConfig(_ number: Int) async throws {
        var reading: AnyCancellable?
        let _: Void = try await callback("the end of the reading of config \(number)") { done in
            reading = readConfigs.first { @Sendable in $0 >= number }.sink { @Sendable _ in done(()) }
        }
        reading?.cancel()
    }

    private func cancelDelivery() {
        let delivery = DI.injectOrFail(GuaranteedDeliveryManager.self)
        delivery.canScheduleOperations = false
        delivery.cancelAllOperations(restartsRequestedPass: false)
    }

    func finishStart() async throws {
        try await finishOnControllerQueue("the start of the SDK")
        try await finishOnControllerQueue("what the start has put on the queue")
    }

    private func finishOnControllerQueue(_ work: String) async throws {
        let _: Void = try await callback("the end of \(work)") { done in
            DI.injectOrFail(CoreController.self).controllerQueue.async { done(()) }
        }
    }

    private func deliverEverything() async throws {
        let database = DI.injectOrFail(DatabaseRepositoryProtocol.self)
        try await waitForDelivery("the delivery of all events") { !$0.isDelivering && (try? database.countEvents()) == 0 }
    }

    private func waitForDelivery(_ what: String, until isDone: @escaping @Sendable (GuaranteedDeliveryManager.State) -> Bool) async throws {
        let delivery = DI.injectOrFail(GuaranteedDeliveryManager.self)
        var observation: NSKeyValueObservation?
        let _: Void = try await callback(what) { done in
            let check = { @Sendable in
                DispatchQueue.global().async {
                    if isDone(delivery.state) {
                        done(())
                    }
                }
            }
            observation = delivery.observe(\.stateObserver) { @Sendable _, _ in check() }
            check()
        }
        observation?.invalidate()
    }

    private func closeDatabase() throws {
        let database = try #require(DI.injectOrFail(DatabaseRepositoryProtocol.self) as? MBDatabaseRepository)
        let coordinator = database.persistentContainer.persistentStoreCoordinator
        try coordinator.performAndWait {
            try coordinator.persistentStores.forEach(coordinator.remove)
        }
    }

    private func eraseDisk() throws {
        UserDefaults(suiteName: appGroup)?.removePersistentDomain(forName: appGroup)
        let files = FileManager.default
        let folder = try #require(files.containerURL(forSecurityApplicationGroupIdentifier: appGroup))
        for file in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        where file.lastPathComponent != "Library" {
            try files.removeItem(at: file)
        }
        InAppConfigurationRepository().clean()
    }

    private func forgetSession() {
        let session = SessionTemporaryStorage.shared
        session.erase()
        session.isInitializationCalled = false
        session.isInstalledFromPersistenceStorageBeforeInitSDK = false
        session.pushPermissionStatus = .denied
        session.lastTrackVisit = nil
        session.expiredConfigSession = nil
        session.ledger = InappSessionLedger()
        let leftovers = Self.sessionValues().filter { $0.value != Self.sessionBeforeAnySDK[$0.key] }
        #expect(leftovers.isEmpty, "SessionTemporaryStorage keeps values of the previous SDK")
        EmbeddedBlockAppPresence.shared.reset()
    }

    private static func sessionValues() -> [String: String] {
        let fields = Mirror(reflecting: SessionTemporaryStorage.shared).children.map { field in
            var text = ""
            dump(field.value, to: &text)
            return (field.label ?? "", text)
        }
        return Dictionary(uniqueKeysWithValues: fields)
    }
}

private final class UtilitiesWithAppGroup: MBUtilitiesFetcher {
    private let appGroup: String

    override var applicationGroupIdentifier: String { appGroup }

    init(_ appGroup: String) {
        self.appGroup = appGroup
        super.init()
    }
}

private final class NotificationPermission: UNAuthorizationStatusProviding, Sendable {
    private let granted = Mutex(true)

    var isGranted: Bool {
        get { granted.withLock { $0 } }
        set { granted.withLock { $0 = newValue } }
    }

    func getStatus(result: @escaping (Bool) -> Void) { result(isGranted) }
}

private final class PrivacyManifest: Sendable {
    private let domains: Mutex<Set<String>>
    private let received = Mutex<[String]>([])

    init(trackingDomains: Set<String>) {
        domains = Mutex(trackingDomains)
    }

    var trackingDomains: Set<String> {
        get { domains.withLock { $0 } }
        set { domains.withLock { $0 = newValue } }
    }

    var complaints: [String] { received.withLock { $0 } }

    @Sendable func complain(_ complaint: String) { received.withLock { $0.append(complaint) } }
}
