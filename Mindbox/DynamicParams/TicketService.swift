//
//  TicketService.swift
//  Mindbox
//
//  Created by Akylbek Utekeshev on 09.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import QuartzCore
import UIKit
import MindboxLogger

enum TicketOutcome: Equatable {
    case ticket(String)
    case noProvider
    case noTicket
    case timedOut
    case providerFailed(errorCode: String)
}

final class TicketRequestCancellation {
    private var onCancel: (() -> Void)?

    init(onCancel: @escaping () -> Void = {}) {
        self.onCancel = onCancel
    }

    func cancel() {
        let action = onCancel
        onCancel = nil
        action?()
    }
}

protocol TicketServiceProtocol: AnyObject {
    func setProvider(_ provider: @escaping TicketProvider)
    @discardableResult
    func requestTicket(timeout: TimeInterval,
                       completion: @escaping (TicketOutcome, _ appReturnWait: TimeInterval) -> Void) -> TicketRequestCancellation
}

final class TicketService: TicketServiceProtocol {

    private enum Stage {
        case notStarted
        case waitingForApp(inBackgroundSince: TimeInterval?)
        case asking(attempt: Int)
        case timedOut
        case answered
        case cancelled
    }

    private enum ProviderAnswer {
        case resolved(String?)
        case rejected(errorCode: String, description: String)
    }

    private final class Context {
        var stage = Stage.notStarted
        var attempts = 0
        var appReturnWait: TimeInterval = 0
        var completion: ((TicketOutcome, TimeInterval) -> Void)?
        var observers: [NSObjectProtocol] = []
        private let lock = NSLock()
        private var cancelled = false

        init(completion: @escaping (TicketOutcome, TimeInterval) -> Void) {
            self.completion = completion
        }

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }
    }

    private let applicationState: () -> UIApplication.State
    private let notificationCenter: NotificationCenter
    private let providerQueue: DispatchQueue
    private let now: () -> TimeInterval
    private let queue = DispatchQueue(label: "com.Mindbox.ticketService")
    private let lock = NSLock()
    private var provider: TicketProvider?
    private var hadRequestWithoutProvider = false

    init(applicationState: @escaping () -> UIApplication.State = { UIApplication.shared.applicationState },
         notificationCenter: NotificationCenter = .default,
         providerQueue: DispatchQueue = .global(qos: .userInitiated),
         now: @escaping () -> TimeInterval = { CACurrentMediaTime() }) {
        self.applicationState = applicationState
        self.notificationCenter = notificationCenter
        self.providerQueue = providerQueue
        self.now = now
    }

    func setProvider(_ provider: @escaping TicketProvider) {
        lock.lock()
        self.provider = provider
        let askedWithoutProvider = hadRequestWithoutProvider
        lock.unlock()

        Logger.common(message: "[TicketService] Ticket provider set", level: .info, category: .inAppMessages)
        if askedWithoutProvider {
            Logger.common(message: "[TicketService] Ticket provider set after the SDK had already asked for a ticket without it",
                          level: .error,
                          category: .inAppMessages)
        }
    }

    @discardableResult
    func requestTicket(timeout: TimeInterval,
                       completion: @escaping (TicketOutcome, _ appReturnWait: TimeInterval) -> Void) -> TicketRequestCancellation {
        let context = Context(completion: completion)
        DispatchQueue.main.async { [self] in
            guard !context.isCancelled else { return }

            let state = applicationState()
            context.observers = [
                notificationCenter.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    self?.queue.async { self?.appReturned(timeout: timeout, context: context) }
                },
                notificationCenter.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                    self?.queue.async { self?.appLeft(context) }
                }
            ]
            queue.async { [self] in
                guard !context.isCancelled else { return }

                if state == .active || !hasProvider {
                    ask(timeout: timeout, context: context)
                } else {
                    context.stage = .waitingForApp(inBackgroundSince: state == .background ? now() : nil)
                    Logger.common(message: "[TicketService] Ticket requested: waiting for the app to resume",
                                  level: .info,
                                  category: .inAppMessages)
                }
            }
        }
        return TicketRequestCancellation { [weak self] in
            context.cancel()
            self?.queue.async {
                context.stage = .cancelled
                context.completion = nil
            }
            DispatchQueue.main.async { self?.removeObservers(of: context) }
        }
    }

    private var hasProvider: Bool {
        lock.lock()
        defer { lock.unlock() }
        return provider != nil
    }

    private func removeObservers(of context: Context) {
        context.observers.forEach(notificationCenter.removeObserver)
        context.observers = []
    }

    private func appReturned(timeout: TimeInterval, context: Context) {
        guard !context.isCancelled, case .waitingForApp(let inBackgroundSince) = context.stage else { return }

        if let inBackgroundSince {
            context.appReturnWait += now() - inBackgroundSince
        }
        ask(timeout: timeout, context: context)
    }

    private func appLeft(_ context: Context) {
        guard !context.isCancelled else { return }

        switch context.stage {
        case .asking:
            context.stage = .waitingForApp(inBackgroundSince: now())
            Logger.common(message: "[TicketService] Ticket request interrupted by the background: waiting for the app to resume",
                          level: .info,
                          category: .inAppMessages)
        case .waitingForApp(nil):
            context.stage = .waitingForApp(inBackgroundSince: now())
        default:
            break
        }
    }

    private func ask(timeout: TimeInterval, context: Context) {
        lock.lock()
        let currentProvider = provider
        if currentProvider == nil {
            hadRequestWithoutProvider = true
        }
        lock.unlock()

        guard let currentProvider else {
            Logger.common(message: "[TicketService] Ticket requested: no ticket provider", level: .info, category: .inAppMessages)
            complete(context, .noProvider, stage: .answered)
            return
        }

        context.attempts += 1
        let attempt = context.attempts
        context.stage = .asking(attempt: attempt)

        let request = TicketRequest(
            onResolve: { [weak self] answer in
                self?.queue.async {
                    self?.handleAnswer(.resolved(answer), to: attempt, context: context)
                }
            },
            onReject: { [weak self] error in
                let errorCode = Self.errorCode(of: error)
                let description = "\(String(describing: type(of: error))): \(error.localizedDescription)"
                self?.queue.async {
                    self?.handleAnswer(.rejected(errorCode: errorCode, description: description), to: attempt, context: context)
                }
            }
        )
        providerQueue.async {
            currentProvider(request)
        }
        queue.asyncAfter(deadline: .now() + timeout) { [self] in
            guard !context.isCancelled, case .asking(attempt) = context.stage else { return }
            Logger.common(message: "[TicketService] Ticket requested: provider did not answer in \(Int(timeout * 1000)) ms",
                          level: .error,
                          category: .inAppMessages)
            complete(context, .timedOut, stage: .timedOut)
        }
    }

    private func handleAnswer(_ answer: ProviderAnswer, to attempt: Int, context: Context) {
        guard !context.isCancelled else { return }

        guard attempt == context.attempts else {
            Logger.common(message: "[TicketService] Ticket provider answered a request the background had interrupted, the answer is ignored",
                          level: .info,
                          category: .inAppMessages)
            return
        }

        switch context.stage {
        case .timedOut:
            Logger.common(message: "[TicketService] Ticket provider answered after the request ended, the answer is ignored",
                          level: .error,
                          category: .inAppMessages)
        case .answered:
            Logger.common(message: "[TicketService] Ticket request was already answered, the answer is ignored",
                          level: .error,
                          category: .inAppMessages)
        case .asking:
            switch answer {
            case .resolved(let ticket?) where !ticket.isEmpty:
                Logger.common(message: "[TicketService] Ticket requested: provider returned a ticket", level: .info, category: .inAppMessages)
                complete(context, .ticket(ticket), stage: .answered)
            case .resolved:
                Logger.common(message: "[TicketService] Ticket requested: provider returned no ticket", level: .info, category: .inAppMessages)
                complete(context, .noTicket, stage: .answered)
            case let .rejected(errorCode, description):
                Logger.common(message: "[TicketService] Ticket requested: provider failed with \(description)",
                              level: .error,
                              category: .inAppMessages)
                complete(context, .providerFailed(errorCode: errorCode), stage: .answered)
            }
        case .waitingForApp:
            Logger.common(message: "[TicketService] Ticket provider answered a request the background had interrupted, the answer is ignored",
                          level: .info,
                          category: .inAppMessages)
        case .notStarted, .cancelled:
            break
        }
    }

    private func complete(_ context: Context, _ outcome: TicketOutcome, stage: Stage) {
        context.stage = stage
        let completion = context.completion
        context.completion = nil
        DispatchQueue.main.async { self.removeObservers(of: context) }
        guard !context.isCancelled else { return }

        completion?(outcome, context.appReturnWait)
    }
}

extension TicketService {
    static func errorCode(of error: Error) -> String {
        let nsError = error as NSError
        let domain = nsError.domain.replacingOccurrences(of: #"\(unknown context at \$[0-9a-f]+\)\."#,
                                                         with: "",
                                                         options: .regularExpression)
        return "\(domain) \(nsError.code)"
    }
}
