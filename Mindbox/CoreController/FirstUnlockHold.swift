//
//  FirstUnlockHold.swift
//  Mindbox
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import UIKit
import MindboxLogger

final class FirstUnlockHold {
    private let queue: DispatchQueue
    private let persistenceStorage: PersistenceStorage
    private let hasBeenUnlockedSinceBoot: () -> Bool

    private let lock = NSLock()
    private var isHolding = false

    init(
        queue: DispatchQueue,
        persistenceStorage: PersistenceStorage,
        hasBeenUnlockedSinceBoot: @escaping () -> Bool
    ) {
        self.queue = queue
        self.persistenceStorage = persistenceStorage
        self.hasBeenUnlockedSinceBoot = hasBeenUnlockedSinceBoot
    }

    func holdIfNeeded() {
        registerObservers()

        lock.lock()
        defer { lock.unlock() }
        guard !persistenceStorage.isInstalled, !hasBeenUnlockedSinceBoot() else { return }
        queue.suspend()
        isHolding = true
        Logger.common(message: "[Core] The phone has not been unlocked since the reboot and the storage is unreadable. The SDK start waits for the unlock", level: .info, category: .general)
    }

    private func releaseIfPossible(appBecameActive: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard isHolding else { return }
        let isInstalled = persistenceStorage.isInstalled
        guard isInstalled || (appBecameActive && hasBeenUnlockedSinceBoot()) else {
            Logger.common(message: "[Core] The storage has no installation, the app became active: \(appBecameActive). The SDK start waits for an active app on an unlocked phone", level: .info, category: .general)
            return
        }
        Logger.common(message: "[Core] The SDK start continues after the unlock, installed: \(isInstalled)", level: .info, category: .general)
        isHolding = false
        queue.resume()
    }
}

// MARK: - Observers

private extension FirstUnlockHold {

    func registerObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleProtectedDataDidBecomeAvailable),
            name: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    @objc
    func handleProtectedDataDidBecomeAvailable(_ notification: Notification) {
        releaseIfPossible(appBecameActive: false)
    }

    @objc
    func handleDidBecomeActive(_ notification: Notification) {
        releaseIfPossible(appBecameActive: true)
    }
}
