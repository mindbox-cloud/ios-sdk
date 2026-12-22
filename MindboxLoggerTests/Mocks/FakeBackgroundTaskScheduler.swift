//
//  FakeBackgroundTaskScheduler.swift
//  MindboxLoggerTests
//
//  Created by Victor Kudelin on 03.12.2026.
//  Copyright © 2026 Mindbox. All rights reserved.
//

import UIKit
@testable import MindboxLogger

final class FakeBackgroundTaskScheduler: LoggerBackgroundTaskScheduling, @unchecked Sendable {

    private struct State {
        let nextRawValue: Int
        let requests: Int
        let began: [UIBackgroundTaskIdentifier]
        let ended: [UIBackgroundTaskIdentifier]
        let expirationHandlers: [UIBackgroundTaskIdentifier: () -> Void]

        init(
            nextRawValue: Int = 1_000,
            requests: Int = 0,
            began: [UIBackgroundTaskIdentifier] = [],
            ended: [UIBackgroundTaskIdentifier] = [],
            expirationHandlers: [UIBackgroundTaskIdentifier: () -> Void] = [:]
        ) {
            self.nextRawValue = nextRawValue
            self.requests = requests
            self.began = began
            self.ended = ended
            self.expirationHandlers = expirationHandlers
        }
    }

    private let state = Locked(wrappedValue: State())

    let grantsTasks: Locked<Bool>
    let launchesInBackground: Locked<Bool>
    /// Calls the expiration handler before `beginTask` returns.
    let expiresImmediately: Locked<Bool>

    init(
        launchesInBackground: Bool = false,
        grantsTasks: Bool = true,
        expiresImmediately: Bool = false
    ) {
        self.launchesInBackground = Locked(wrappedValue: launchesInBackground)
        self.grantsTasks = Locked(wrappedValue: grantsTasks)
        self.expiresImmediately = Locked(wrappedValue: expiresImmediately)
    }

    var isApplicationInBackground: Bool { launchesInBackground.wrappedValue }

    func beginTask(expirationHandler: @escaping () -> Void) -> UIBackgroundTaskIdentifier {
        let identifier: UIBackgroundTaskIdentifier = state.mutate { state in
            let identifier = grantsTasks.wrappedValue
                ? UIBackgroundTaskIdentifier(rawValue: state.nextRawValue + 1)
                : .invalid
            var handlers = state.expirationHandlers
            if identifier != .invalid {
                handlers[identifier] = expirationHandler
            }
            state = State(
                nextRawValue: identifier == .invalid ? state.nextRawValue : identifier.rawValue,
                requests: state.requests + 1,
                began: identifier == .invalid ? state.began : state.began + [identifier],
                ended: state.ended,
                expirationHandlers: handlers
            )
            return identifier
        }
        if identifier != .invalid, expiresImmediately.wrappedValue {
            expirationHandler()
        }
        return identifier
    }

    func endTask(_ identifier: UIBackgroundTaskIdentifier) {
        state.mutate { state in
            state = State(
                nextRawValue: state.nextRawValue,
                requests: state.requests,
                began: state.began,
                ended: state.ended + [identifier],
                expirationHandlers: state.expirationHandlers.filter { $0.key != identifier }
            )
        }
    }

    func expireActiveTasks() {
        let handlers = state.wrappedValue.expirationHandlers.values
        handlers.forEach { $0() }
    }

    var requests: Int { state.wrappedValue.requests }
    var began: [UIBackgroundTaskIdentifier] { state.wrappedValue.began }
    var ended: [UIBackgroundTaskIdentifier] { state.wrappedValue.ended }
    var activeCount: Int { state.wrappedValue.expirationHandlers.count }

    /// Every granted task was ended exactly once.
    var isBalanced: Bool {
        let snapshot = state.wrappedValue
        return snapshot.ended.count == Set(snapshot.ended).count && Set(snapshot.ended) == Set(snapshot.began)
    }
}
