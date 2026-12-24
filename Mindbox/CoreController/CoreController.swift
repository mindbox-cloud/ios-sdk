//
//  CoreController.swift
//  Mindbox
//
//  Created by Mikhail Barilov on 13.01.2021.
//  Copyright © 2021 Mindbox. All rights reserved.
//

import Foundation
import UIKit
import MindboxLogger

final class CoreController {
    private let persistenceStorage: PersistenceStorage
    private let utilitiesFetcher: UtilitiesFetcher
    private let databaseRepository: DatabaseRepositoryProtocol
    private let guaranteedDeliveryManager: GuaranteedDeliveryManager
    private let uuidDebugService: UUIDDebugService
    private let trackingIdsResolver: TrackingIdsResolver
    private let trackingIdsChangeDetector: TrackingIdsChangeDetector
    private let trackingHostResolver: TrackingHostResolver
    private var configValidation = ConfigValidation()
    private let userVisitManager: UserVisitManagerProtocol
    private let sessionManager: SessionManager
    private let inAppMessagesManager: InAppCoreManagerProtocol
    private let pushDeliveryConfirmationQueue: PushDeliveryConfirmationQueue

    var controllerQueue: DispatchQueue

    private let hasBeenUnlockedSinceBoot: () -> Bool
    private let heldQueueLock = NSLock()
    private var heldQueue: DispatchQueue?

    func initialization(configuration: MBConfiguration) {
        let call = InitializationCall()
        controllerQueue.async {
            var configuration = configuration
            configuration.integrationFramework = configuration.integrationFramework.map { IntegrationFrameworkHeader.normalize($0) }
            SessionTemporaryStorage.shared.isInitializationCalled = true

            DI.injectOrFail(MigrationManagerProtocol.self).migrate()

            SessionTemporaryStorage.shared.isInstalledFromPersistenceStorageBeforeInitSDK = self.persistenceStorage.isInstalled

            self.configValidation.compare(configuration, self.persistenceStorage.configuration)
            self.persistenceStorage.configuration = configuration
            self.trackingHostResolver.reportIfMainHostIsDeclaredAsTracking()
            if !self.persistenceStorage.isInstalled {
                self.primaryInitialization(with: configuration, call: call)
            } else {
                self.repeatInitialization(with: configuration, call: call)
            }
            self.sendTrackingIdsIfChanged()

            AppGroupStorageTransitionReporter().reportIfNeeded()

            self.guaranteedDeliveryManager.canScheduleOperations = true
            self.pushDeliveryConfirmationQueue.enable()

            let appStateMessage = "[App State]: \(UIApplication.shared.appStateDescription)"
            Logger.common(message: appStateMessage, level: .info, category: .general)
            Logger.common(message: "[Configuration]: \(configuration)", level: .info, category: .general)
            Logger.common(message: "[SDK Version]: \(self.utilitiesFetcher.sdkVersion ?? "null")", level: .info, category: .general)
            Logger.common(message: "[APNS Token]: \(self.persistenceStorage.apnsToken ?? "null")", level: .info, category: .general)
            Logger.common(message: "[DeviceUUID]: \(self.persistenceStorage.deviceUUID ?? "null")", level: .info, category: .general)
        }
    }

    func apnsTokenDidUpdate(token: String) {
        controllerQueue.async {
            let isNotificationsEnabled = self.notificationStatus()

            if self.persistenceStorage.needUpdateInfoOnce ?? true {
                self.updateInfo(apnsToken: token, isNotificationsEnabled: isNotificationsEnabled)
                self.persistenceStorage.isNotificationsEnabled = isNotificationsEnabled
                self.persistenceStorage.apnsToken = token
                self.persistenceStorage.needUpdateInfoOnce = false
                return
            }

            if self.persistenceStorage.isInstalled {
                self.updateInfo(
                    apnsToken: token,
                    isNotificationsEnabled: isNotificationsEnabled
                )
                self.persistenceStorage.isNotificationsEnabled = isNotificationsEnabled
            }
            self.persistenceStorage.apnsToken = token
        }
    }

    func checkNotificationStatus(completion: (() -> Void)? = nil) {
        controllerQueue.async {
            defer { DispatchQueue.main.async { completion?() } }
            
            let isNotificationsEnabled = self.notificationStatus()
            guard self.persistenceStorage.isNotificationsEnabled != isNotificationsEnabled else {
                return
            }
            guard self.persistenceStorage.isInstalled else {
                return
            }
            self.updateInfo(
                apnsToken: self.persistenceStorage.apnsToken,
                isNotificationsEnabled: isNotificationsEnabled
            )
            self.persistenceStorage.isNotificationsEnabled = isNotificationsEnabled
        }
    }

    func advertisingIdentifierDidUpdate(_ identifier: UUID?) {
        controllerQueue.async {
            self.trackingIdsResolver.update(identifier: identifier)
            self.sendTrackingIdsIfChanged()
        }
    }

    // MARK: - Private
    private func sendTrackingIdsIfChanged() {
        dispatchPrecondition(condition: .onQueue(controllerQueue))
        guard SessionTemporaryStorage.shared.isInitializationCalled, trackingIdsChangeDetector.claimPendingChange() else { return }
        updateInfo(
            apnsToken: persistenceStorage.apnsToken,
            isNotificationsEnabled: notificationStatus(),
            eventType: .trackingIdsUpdated
        )
    }

    private func notificationStatus() -> Bool {
        let notificationStatusProvider = DI.injectOrFail(UNAuthorizationStatusProviding.self)
        let lock = DispatchSemaphore(value: 0)
        var isNotificationsEnabled = false
        notificationStatusProvider.getStatus {
            isNotificationsEnabled = $0
            lock.signal()
        }
        lock.wait()
        return isNotificationsEnabled
    }

    private func primaryInitialization(with configuration: MBConfiguration, call: InitializationCall) {
        if persistenceStorage.firstInitializationDateTime == nil {
            let now = Date()
            persistenceStorage.firstInitializationDateTime = now
            Logger.common(message: "[Core] Set firstInitializationDateTime from currentDate: \(now)")
        }

        let deviceUUID = persistenceStorage.deviceUUID ?? utilitiesFetcher.generateDeviceUUID()
        startUUIDDebugServiceIfNeeded(deviceUUID: deviceUUID, configuration: configuration)
        install(
            deviceUUID: deviceUUID,
            configuration: configuration,
            call: call
        )
    }

    private func repeatInitialization(with configuration: MBConfiguration, call: InitializationCall) {
        guard let deviceUUID = persistenceStorage.deviceUUID else {
            Logger.common(message: "[Core] Unable to find deviceUUID in persistenceStorage", level: .error, category: .general)
            return
        }

        if configValidation.changedState != .none {
            Logger.common(message: "[Core] Mindbox Configuration changed", level: .info, category: .general)
            install(
                deviceUUID: deviceUUID,
                configuration: configuration,
                call: call
            )
        } else {
            Logger.common(message: "[Core] Mindbox Configuration has no changes", level: .info, category: .general)
            checkNotificationStatus()
            persistenceStorage.configuration?.previousDeviceUUID = deviceUUID
        }
        startUUIDDebugServiceIfNeeded(deviceUUID: deviceUUID, configuration: configuration)
    }

    private func startUUIDDebugServiceIfNeeded(deviceUUID: String, configuration: MBConfiguration) {
        guard configuration.uuidDebugEnabled else { return }
        uuidDebugService.start(with: deviceUUID)
    }

    private func install(deviceUUID: String, configuration: MBConfiguration, call: InitializationCall) {
        dispatchPrecondition(condition: .onQueue(controllerQueue))
        persistenceStorage.eraseMetadata()
        trackingIdsChangeDetector.reset()
        let previousInstallation = Event.Operation.installations + Constants.InfoUpdateVersions.allCases.map(\.operation)
        try? databaseRepository.erase(createdBefore: call.time, orOfTypes: previousInstallation)
        
        guaranteedDeliveryManager.cancelAllOperations(restartsRequestedPass: true)
        guaranteedDeliveryManager.resetDeliveryPausesAndRetryDelay()
        let newVersion = 0
        persistenceStorage.deviceUUID = deviceUUID
        persistenceStorage.installationId = configuration.previousInstallationId
        persistenceStorage.imageLoadingMaxTimeInSeconds = configuration.imageLoadingMaxTimeInSeconds
        let apnsToken = persistenceStorage.apnsToken
        let isNotificationsEnabled = notificationStatus()
        let instanceId = UUID().uuidString
        self.persistenceStorage.applicationInstanceId = instanceId
        let encodable = MobileApplicationInstalled(
            token: apnsToken,
            isNotificationsEnabled: isNotificationsEnabled,
            installationId: configuration.previousInstallationId,
            subscribe: configuration.subscribeCustomerIfCreated,
            externalDeviceUUID: configuration.previousDeviceUUID,
            version: newVersion,
            instanceId: instanceId,
            ianaTimeZone: self.customerTimeZone(for: configuration)
        )
        do {
            try installEvent(encodable, config: configuration, call: call)
            persistenceStorage.isNotificationsEnabled = isNotificationsEnabled
            persistenceStorage.installationDate = Date()
            Logger.common(message: "[Core] Mobile application has been installed", level: .default, category: .general)
            updateLastInfoUpdateDate()
        } catch {
            Logger.common(message: "[Core] Installing mobile application failed with an error: \(error.localizedDescription)", level: .error, category: .general)
        }
    }

    private func customerTimeZone(for config: MBConfiguration) -> String? {
        return config.shouldCreateCustomer ? TimeZone.current.identifier : nil
    }

    private func installEvent<T: Encodable>(_ body: T, config: MBConfiguration, call: InitializationCall) throws {
        guard let event: Event = {
            let body = BodyEncoder(encodable: body).body
            if config.shouldCreateCustomer {
                return Event(
                    type: .installed,
                    body: body,
                    enqueueDate: call.date
                )
            } else if !persistenceStorage.isInstalled || configValidation.changedState == .rest {
                return Event(
                    type: .installedWithoutCustomer,
                    body: body,
                    enqueueDate: call.date
                )
            } else {
                return nil
            }
        }() else { return }

        try databaseRepository.create(event: event)
    }

    private func updateInfo(apnsToken: String?, isNotificationsEnabled: Bool, eventType: Constants.InfoUpdateVersions = .infoUpdated) {
        let previousVersion = persistenceStorage.applicationInfoUpdateVersion ?? 0
        let newVersion = previousVersion + 1
        let infoUpdated = MobileApplicationInfoUpdated(
            token: apnsToken,
            isNotificationsEnabled: isNotificationsEnabled,
            version: newVersion,
            instanceId: persistenceStorage.applicationInstanceId ?? ""
        )
        let event = Event(
            type: eventType.operation,
            body: BodyEncoder(encodable: infoUpdated).body
        )
        do {
            trackingIdsResolver.expectFirstSend(of: event)
            try databaseRepository.create(event: event)
            persistenceStorage.applicationInfoUpdateVersion = newVersion
            Logger.common(message: "[Core] Mobile application info has been updated", level: .default, category: .general)
            if eventType != .trackingIdsUpdated {
                updateLastInfoUpdateDate()
            }
        } catch {
            Logger.common(message: "[Core] Updating mobile application info failed with an error: \(error.localizedDescription)", level: .error, category: .general)
        }
    }

    init(
        persistenceStorage: PersistenceStorage,
        utilitiesFetcher: UtilitiesFetcher,
        databaseRepository: DatabaseRepositoryProtocol,
        guaranteedDeliveryManager: GuaranteedDeliveryManager,
        sessionManager: SessionManager,
        inAppMessagesManager: InAppCoreManagerProtocol,
        uuidDebugService: UUIDDebugService,
        trackingIdsResolver: TrackingIdsResolver,
        trackingHostResolver: TrackingHostResolver,
        pushDeliveryConfirmationQueue: PushDeliveryConfirmationQueue,
        controllerQueue: DispatchQueue = DispatchQueue(label: "com.Mindbox.controllerQueue"),
        userVisitManager: UserVisitManagerProtocol,
        hasBeenUnlockedSinceBoot: @escaping () -> Bool = { FirstUnlockProbe.hasBeenUnlockedSinceBoot() }
    ) {
        Logger.common(message: "════════════════ [Cold start] SDK initialization ════════════════", level: .info, category: .general)
        self.persistenceStorage = persistenceStorage
        self.utilitiesFetcher = utilitiesFetcher
        self.databaseRepository = databaseRepository
        self.guaranteedDeliveryManager = guaranteedDeliveryManager
        self.uuidDebugService = uuidDebugService
        self.trackingIdsResolver = trackingIdsResolver
        self.trackingIdsChangeDetector = TrackingIdsChangeDetector(trackingIdsResolver: trackingIdsResolver,
                                                                   trackingHostResolver: trackingHostResolver,
                                                                   persistenceStorage: persistenceStorage)
        self.trackingHostResolver = trackingHostResolver
        self.controllerQueue = controllerQueue
        self.inAppMessagesManager = inAppMessagesManager
        self.sessionManager = sessionManager
        self.userVisitManager = userVisitManager
        self.pushDeliveryConfirmationQueue = pushDeliveryConfirmationQueue
        self.hasBeenUnlockedSinceBoot = hasBeenUnlockedSinceBoot
        
        registerPushTokenKeepaliveObserver()
        registerDidBecomeActiveObserver()
        registerProtectedDataObserver()
        holdQueueUntilFirstUnlock()

        sessionManager.sessionHandler = { [weak self] isActive in
            if isActive && SessionTemporaryStorage.shared.isInitializationCalled {
                self?.checkNotificationStatus()
                self?.controllerQueue.async {
                    self?.sessionManager.trackDirect()
                    self?.userVisitManager.saveUserVisit()
                    self?.inAppMessagesManager.start()
                }
            }
        }

        let timer = DI.injectOrFail(TimerManager.self)
        timer.configurate(trackEvery: 20 * 60) {
            Logger.common(message: "[Core] Scheduled Time tracker started")
            sessionManager.trackForeground()
        }

        timer.setupTimer()
    }
}

private struct InitializationCall {
    let date = Date()
    let time = DispatchTime.now()
}

// MARK: - App activation

private extension CoreController {

    func registerDidBecomeActiveObserver() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    @objc
    func handleDidBecomeActive(_ notification: Notification) {
        resumeHeldQueue(appBecameActive: true)
        pushDeliveryConfirmationQueue.wake()
    }
}

// MARK: - Launch before the first unlock

private extension CoreController {

    func registerProtectedDataObserver() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleProtectedDataDidBecomeAvailable),
            name: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil
        )
    }

    @objc
    func handleProtectedDataDidBecomeAvailable(_ notification: Notification) {
        resumeHeldQueue(appBecameActive: false)
    }

    func holdQueueUntilFirstUnlock() {
        heldQueueLock.lock()
        defer { heldQueueLock.unlock() }
        guard !persistenceStorage.isInstalled, !hasBeenUnlockedSinceBoot() else { return }
        controllerQueue.suspend()
        heldQueue = controllerQueue
        Logger.common(message: "[Core] The phone has not been unlocked since the reboot and the storage is unreadable. The SDK start waits for the unlock", level: .info, category: .general)
    }

    func resumeHeldQueue(appBecameActive: Bool) {
        heldQueueLock.lock()
        defer { heldQueueLock.unlock() }
        guard let queue = heldQueue else { return }
        let isInstalled = persistenceStorage.isInstalled
        guard isInstalled || (appBecameActive && hasBeenUnlockedSinceBoot()) else {
            Logger.common(message: "[Core] The storage has no installation, the app became active: \(appBecameActive). The SDK start waits for an active app on an unlocked phone", level: .info, category: .general)
            return
        }
        Logger.common(message: "[Core] The SDK start continues after the unlock, installed: \(isInstalled)", level: .info, category: .general)
        heldQueue = nil
        queue.resume()
    }
}

// MARK: - For sending "ApplicationKeepalive" via Config

private extension CoreController {
    
    func registerPushTokenKeepaliveObserver() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handlePushTokenKeepalive),
            name: .receivedPushTokenKeepaliveFromTheMobileConfig,
            object: nil
        )
    }
    
    @objc
    func handlePushTokenKeepalive(_ notification: Notification) {
        controllerQueue.async { [weak self] in
            guard let self, let timeSpanString = notification.userInfo?[Constants.Notification.pushTokenKeepalive] as? String else {
                Logger.common(
                    message: "[Keepalive] missing or wrong key in userInfo: \(String(describing: notification.userInfo))", level: .debug, category: .pushTokenKeepalive
                )
                return
            }
            guard let seconds = try? timeSpanString.parseTimeSpanToSeconds(), seconds > 0 else {
                Logger.common(
                    message: "[Keepalive] invalid time span - \(timeSpanString)", level: .debug, category: .pushTokenKeepalive
                )
                return
            }
            
            let interval = TimeInterval(seconds)
            if shouldSendKeepalive(after: interval) {
                Logger.common(
                    message: "[Keepalive] Sending keep-alive (interval \(timeSpanString))", level: .debug, category: .pushTokenKeepalive
                )

                sendTrackingIdsIfChanged()
                updateInfo(
                    apnsToken: persistenceStorage.apnsToken,
                    isNotificationsEnabled: notificationStatus(),
                    eventType: .keepAlive
                )
            } else {
                Logger.common(
                    message: "[Keepalive] Skip sending (not expired yet)", level: .debug, category: .pushTokenKeepalive
                )
            }
        }
    }
    
    func shouldSendKeepalive(after interval: TimeInterval) -> Bool {
        guard let lastDate = persistenceStorage.lastInfoUpdateDate else {
            Logger.common(
                message: "[Keepalive] First run — no lastInfoUpdateDate, will send now",
                level: .debug, category: .pushTokenKeepalive
            )
            return true
        }
        
        let now = Date()
        let elapsed = now.timeIntervalSince(lastDate)
        let thresholdDate = lastDate.addingTimeInterval(interval)
        let isAllowed = elapsed > interval
        
        Logger.common(
            message: """
              [Keepalive] Last lastInfoUpdateDate: \(lastDate.toFullString()), \
              earliest next send allowed from: \(thresholdDate.toFullString()), \
              elapsed: \(Int(elapsed))s, \
              required: \(Int(interval))s, \
              allowed to send: \(isAllowed)
              """,
            level: .debug, category: .pushTokenKeepalive
          )
        
        return isAllowed
    }
    
    func updateLastInfoUpdateDate() {
        guard persistenceStorage.isInstalled else { return }
        let now = Date()
        persistenceStorage.lastInfoUpdateDate = now
        Logger.common(message: "[Keepalive] Updated lastInfoUpdateDate to \(now.toFullString())",
                      level: .debug, category: .pushTokenKeepalive)
    }
}
