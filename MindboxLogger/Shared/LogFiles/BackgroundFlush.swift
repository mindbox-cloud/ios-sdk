import Foundation
import os
import UIKit.UIApplication

protocol BackgroundTaskScheduling {
    func begin(name: String, expiration: @escaping () -> Void) -> UIBackgroundTaskIdentifier
    func end(_ id: UIBackgroundTaskIdentifier)
}

struct UIApplicationBackgroundTasks: BackgroundTaskScheduling {
    func begin(name: String, expiration: @escaping () -> Void) -> UIBackgroundTaskIdentifier {
        UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: expiration)
    }

    func end(_ id: UIBackgroundTaskIdentifier) {
        UIApplication.shared.endBackgroundTask(id)
    }
}

final class BackgroundFlush {

    private final class Transition {

        private struct Live {
            let identifier: UIBackgroundTaskIdentifier
            let interval: OSSignpostIntervalState
        }

        private let scheduler: BackgroundTaskScheduling
        private let signposter = OSSignposter.logStore

        @Locked private var live: Live?

        init(scheduler: BackgroundTaskScheduling) {
            self.scheduler = scheduler
        }

        func start(name: String) {
            let interval = signposter.beginInterval("log.flush")
            let identifier = scheduler.begin(name: name) { [self] in finish() }
            live = Live(identifier: identifier, interval: interval)
        }

        func finish() {
            guard let live = $live.exchange(nil) else {
                return
            }
            if live.identifier != .invalid {
                scheduler.end(live.identifier)
            }
            signposter.endInterval("log.flush", live.interval)
        }
    }

    private static let taskName = "MB-BackgroundTask-flushLogs-whenApplicationDidEnterBackground"

    private let scheduler: BackgroundTaskScheduling
    private let enqueue: (@escaping () -> Void) -> Void

    init(scheduler: BackgroundTaskScheduling, enqueue: @escaping (@escaping () -> Void) -> Void) {
        self.scheduler = scheduler
        self.enqueue = enqueue
    }

    func didEnterBackground() {
        let transition = Transition(scheduler: scheduler)
        transition.start(name: Self.taskName)
        enqueue { transition.finish() }
    }

    func willTerminate(timeout: TimeInterval = 1) {
        let flushed = DispatchSemaphore(value: 0)
        enqueue { flushed.signal() }
        _ = flushed.wait(timeout: .now() + timeout)
    }
}
