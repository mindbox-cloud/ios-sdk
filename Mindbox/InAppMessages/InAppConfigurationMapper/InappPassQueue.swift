//
//  InappPassQueue.swift
//  Mindbox
//
//  Created by Akylbek Utekeshev on 23.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import QuartzCore
import MindboxLogger

final class InappPassQueue {

    private let dataFacade: InAppConfigurationDataFacadeProtocol
    private let queue = DispatchQueue(label: "com.Mindbox.inAppMapper.passQueue")
    private let turnQueue = DispatchQueue(label: "com.Mindbox.inAppMapper.triggerQueue")
    private let now: () -> TimeInterval

    init(dataFacade: InAppConfigurationDataFacadeProtocol, now: @escaping () -> TimeInterval = { CACurrentMediaTime() }) {
        self.dataFacade = dataFacade
        self.now = now
    }

    func runInTurn(_ label: String,
                   event: ApplicationEvent?,
                   ifSessionEnded completion: @escaping (InAppFormData?) -> Void,
                   _ body: @escaping (InappPass) -> Void) {
        let sessionEpoch = SessionTemporaryStorage.shared.ledger.sessionEpoch
        let askedAt = now()
        turnQueue.async {
            guard !SessionTemporaryStorage.shared.ledger.hasEnded(sessionEpoch) else {
                Logger.common(message: "[InappMapper] Pass for \(label) by event: \(event?.name ?? "start") skipped: the session has ended",
                              level: .debug, category: .inAppMessages)
                completion(nil)
                return
            }

            Self.hold("The turn of \(label)") { release in
                let pass = InappPass(label: label,
                                     sessionEpoch: sessionEpoch,
                                     turnWait: self.now() - askedAt,
                                     queue: self.queue,
                                     dataFacade: self.dataFacade,
                                     onFinish: release)
                self.start(pass, label: label, event: event, body)
            }
        }
    }

    func run(_ label: String, event: ApplicationEvent?, _ body: @escaping (InappPass) -> Void) {
        let pass = InappPass(label: label,
                             sessionEpoch: SessionTemporaryStorage.shared.ledger.sessionEpoch,
                             turnWait: 0,
                             queue: queue,
                             dataFacade: dataFacade,
                             onFinish: {})
        start(pass, label: label, event: event, body)
    }

    private func start(_ pass: InappPass, label: String, event: ApplicationEvent?, _ body: @escaping (InappPass) -> Void) {
        queue.async {
            Logger.common(message: "[InappMapper] Pass for \(label) by event: \(event?.name ?? "start")",
                          level: .debug, category: .inAppMessages)
            pass.holdQueue { body(pass) }
        }
    }

    static func hold(_ label: String, _ work: (_ release: @escaping () -> Void) -> Void) {
        let group = DispatchGroup()
        group.enter()
        let released = Locked(wrappedValue: false)

        work {
            guard !released.exchange(true) else {
                assertionFailure("[InappMapper] \(label) was released twice")
                return
            }
            group.leave()
        }

        group.wait()
    }
}

final class InappPass {

    private let label: String
    private let sessionEpoch: Int
    private let turnWait: TimeInterval
    private let queue: DispatchQueue
    private let dataFacade: InAppConfigurationDataFacadeProtocol
    private let onFinish: () -> Void

    @Locked private var releaseQueue: (() -> Void)?
    @Locked private var isFinished = false
    @Locked private(set) var isCancelled = false
    @Locked private var appReturnWait: TimeInterval = 0

    var uncountedWait: TimeInterval { turnWait + appReturnWait }

    fileprivate init(label: String,
                     sessionEpoch: Int,
                     turnWait: TimeInterval,
                     queue: DispatchQueue,
                     dataFacade: InAppConfigurationDataFacadeProtocol,
                     onFinish: @escaping () -> Void) {
        self.label = label
        self.sessionEpoch = sessionEpoch
        self.turnWait = turnWait
        self.queue = queue
        self.dataFacade = dataFacade
        self.onFinish = onFinish
    }

    func load(_ strategy: DynamicParamsLoadingStrategy, with preloader: DynamicParamsPreloader) -> DynamicParamsPreload {
        let failures = dataFacade.takeCollectedFailures()
        leaveQueue()
        let preload = preloader.load(strategy, inSession: sessionEpoch) { waited in
            $appReturnWait.mutate { $0 += waited }
        }
        returnToQueue()

        if preload == .sessionEnded {
            Logger.common(message: "[InappMapper] Pass for \(label) stopped: the session has ended", level: .debug, category: .inAppMessages)
            isCancelled = true
        } else {
            dataFacade.restoreCollectedFailures(failures)
        }
        return preload
    }

    func finish(selected: Bool) {
        guard !$isFinished.exchange(true) else {
            assertionFailure("[InappMapper] The pass for \(label) tried to finish twice")
            return
        }

        if !isCancelled {
            if selected {
                dataFacade.discardCollectedFailures()
            } else {
                dataFacade.sendCollectedFailures()
            }
        }
        leaveQueue()
        onFinish()
    }

    fileprivate func holdQueue(_ work: () -> Void) {
        InappPassQueue.hold("The pass for \(label)") { release in
            releaseQueue = release
            work()
        }
    }

    private func leaveQueue() {
        $releaseQueue.exchange(nil)?()
    }

    private func returnToQueue() {
        let returned = DispatchSemaphore(value: 0)
        queue.async {
            self.holdQueue { returned.signal() }
        }
        returned.wait()
    }
}
