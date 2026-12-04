//
//  LoggerBackgroundTaskLease.swift
//  MindboxLogger
//
//  Created by Victor Kudelin on 03.12.2026.
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation
import UIKit.UIApplication

protocol LoggerBackgroundTaskScheduling {
    /// Main thread only, and only once `UIApplicationMain` is running.
    var isApplicationInBackground: Bool { get }
    /// Safe to call from any thread.
    func beginTask(expirationHandler: @escaping () -> Void) -> UIBackgroundTaskIdentifier
    /// Safe to call from any thread.
    func endTask(_ identifier: UIBackgroundTaskIdentifier)
}

struct UIApplicationBackgroundTaskScheduler: LoggerBackgroundTaskScheduling {

    private let name: String

    init(name: String) {
        self.name = name
    }

    var isApplicationInBackground: Bool {
        UIApplication.shared.applicationState == .background
    }

    func beginTask(expirationHandler: @escaping () -> Void) -> UIBackgroundTaskIdentifier {
        UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: expirationHandler)
    }

    func endTask(_ identifier: UIBackgroundTaskIdentifier) {
        UIApplication.shared.endBackgroundTask(identifier)
    }
}

/// Expiration cancels pending work, but cannot interrupt an SQLite commit.
/// Releasing the background assertion mid-commit risks suspension while holding a lock
/// and termination with `0xdead10cc`, so running work keeps it until completion.
/// Each assertion is released exactly once.
final class LoggerBackgroundTaskLease {

    private enum Phase {
        case protectingForegroundWrite
        case pending
        case running
        case finished
    }

    private struct State {
        let identifier: UIBackgroundTaskIdentifier
        let phase: Phase
        let isExpired: Bool
        let isReleased: Bool

        init(
            identifier: UIBackgroundTaskIdentifier = .invalid,
            phase: Phase = .pending,
            isExpired: Bool = false,
            isReleased: Bool = false
        ) {
            self.identifier = identifier
            self.phase = phase
            self.isExpired = isExpired
            self.isReleased = isReleased
        }

        func replacing(
            identifier: UIBackgroundTaskIdentifier? = nil,
            phase: Phase? = nil,
            isExpired: Bool? = nil,
            isReleased: Bool? = nil
        ) -> State {
            State(
                identifier: identifier ?? self.identifier,
                phase: phase ?? self.phase,
                isExpired: isExpired ?? self.isExpired,
                isReleased: isReleased ?? self.isReleased
            )
        }

        var canRelease: Bool {
            !isReleased && identifier != .invalid && (phase == .finished || isExpired && phase == .pending)
        }
    }

    private let scheduler: LoggerBackgroundTaskScheduling
    private let state: Locked<State>

    private init(scheduler: LoggerBackgroundTaskScheduling, protectingForegroundWrite: Bool) {
        self.state = Locked(wrappedValue: State(phase: protectingForegroundWrite ? .protectingForegroundWrite : .pending))
        self.scheduler = scheduler
    }

    deinit {
        let state = state.wrappedValue
        if !state.isReleased, state.identifier != .invalid {
            scheduler.endTask(state.identifier)
        }
    }

    static func begin(using scheduler: LoggerBackgroundTaskScheduling, protectingForegroundWrite: Bool = false) -> LoggerBackgroundTaskLease? {
        let lease = LoggerBackgroundTaskLease(scheduler: scheduler, protectingForegroundWrite: protectingForegroundWrite)
        // UIKit retains the handler; a strong capture would prevent cleanup in `deinit`.
        let identifier = scheduler.beginTask { [weak lease] in lease?.update { $0.replacing(isExpired: true) } }
        guard identifier != .invalid else { return nil }
        lease.update { $0.replacing(identifier: identifier) }
        return lease
    }

    func foregroundWriteFinished() {
        update { state in
            guard state.phase == .protectingForegroundWrite else { return state }
            return state.replacing(phase: .pending)
        }
    }

    /// - Returns: whether `work` ran.
    @discardableResult
    func run(_ work: () -> Void) -> Bool {
        var shouldRun = false
        update { state in
            guard state.phase == .pending else { return state }
            shouldRun = !state.isExpired
            return state.replacing(phase: shouldRun ? .running : .finished)
        }
        guard shouldRun else { return false }
        work()
        update { $0.replacing(phase: .finished) }
        return true
    }

    func finish() {
        update { state in
            guard state.phase == .pending else { return state }
            return state.replacing(phase: .finished)
        }
    }

    /// Applies `change` and, in the same critical section, claims the release if it is now due.
    /// `endTask` is called outside the lock.
    private func update(_ change: (State) -> State) {
        let identifier: UIBackgroundTaskIdentifier? = state.mutate { state in
            state = change(state)
            guard state.canRelease else { return nil }
            state = state.replacing(isReleased: true)
            return state.identifier
        }
        if let identifier {
            scheduler.endTask(identifier)
        }
    }
}
