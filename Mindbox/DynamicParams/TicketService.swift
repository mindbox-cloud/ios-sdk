//
//  TicketService.swift
//  Mindbox
//
//  Created by Akylbek Utekeshev on 09.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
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
    func requestTicket(timeout: TimeInterval, completion: @escaping (TicketOutcome) -> Void) -> TicketRequestCancellation
}

final class TicketService: TicketServiceProtocol {

    private enum Finish {
        case answered
        case timedOut
    }

    private enum ProviderAnswer {
        case resolved(String?)
        case rejected(errorCode: String, description: String)
    }

    private final class Context {
        var finish: Finish?
        var completion: ((TicketOutcome) -> Void)?
        private let lock = NSLock()
        private var cancelled = false

        init(completion: @escaping (TicketOutcome) -> Void) {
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

    private final class ObserverBox {
        var token: NSObjectProtocol?
        var fired = false
    }

    private let applicationState: () -> UIApplication.State
    private let notificationCenter: NotificationCenter
    private let providerQueue: DispatchQueue
    private let queue = DispatchQueue(label: "com.Mindbox.ticketService")
    private let lock = NSLock()
    private var provider: TicketProvider?
    private var hadRequestWithoutProvider = false

    init(applicationState: @escaping () -> UIApplication.State = { UIApplication.shared.applicationState },
         notificationCenter: NotificationCenter = .default,
         providerQueue: DispatchQueue = .global(qos: .userInitiated)) {
        self.applicationState = applicationState
        self.notificationCenter = notificationCenter
        self.providerQueue = providerQueue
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
    func requestTicket(timeout: TimeInterval, completion: @escaping (TicketOutcome) -> Void) -> TicketRequestCancellation {
        let context = Context(completion: completion)
        let box = ObserverBox()
        DispatchQueue.main.async { [self] in
            guard !context.isCancelled else { return }

            if applicationState() == .active {
                start(timeout: timeout, context: context)
                return
            }

            Logger.common(message: "[TicketService] Ticket requested: waiting for the app to resume",
                          level: .info,
                          category: .inAppMessages)
            box.token = notificationCenter.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                       object: nil,
                                                       queue: .main) { [weak self, box] _ in
                guard !box.fired else { return }
                box.fired = true
                if let token = box.token {
                    self?.notificationCenter.removeObserver(token)
                    box.token = nil
                }
                self?.start(timeout: timeout, context: context)
            }
        }
        return TicketRequestCancellation { [weak self, box] in
            context.cancel()
            self?.queue.async { context.completion = nil }
            box.fired = true
            if let token = box.token {
                self?.notificationCenter.removeObserver(token)
                box.token = nil
            }
        }
    }

    private func start(timeout: TimeInterval, context: Context) {
        guard !context.isCancelled else { return }

        lock.lock()
        let currentProvider = provider
        if currentProvider == nil {
            hadRequestWithoutProvider = true
        }
        lock.unlock()

        guard let currentProvider else {
            Logger.common(message: "[TicketService] Ticket requested: no ticket provider", level: .info, category: .inAppMessages)
            queue.async { [self] in
                complete(context, .noProvider, finish: .answered)
            }
            return
        }

        let request = TicketRequest(
            onResolve: { [weak self] answer in
                self?.queue.async {
                    self?.handleAnswer(.resolved(answer), context: context)
                }
            },
            onReject: { [weak self] error in
                let errorCode = Self.errorCode(of: error)
                let description = "\(String(describing: type(of: error))): \(error.localizedDescription)"
                self?.queue.async {
                    self?.handleAnswer(.rejected(errorCode: errorCode, description: description), context: context)
                }
            }
        )
        providerQueue.async {
            currentProvider(request)
        }
        queue.asyncAfter(deadline: .now() + timeout) { [self] in
            guard context.finish == nil, !context.isCancelled else { return }
            Logger.common(message: "[TicketService] Ticket requested: provider did not answer in \(Int(timeout * 1000)) ms",
                          level: .error,
                          category: .inAppMessages)
            complete(context, .timedOut, finish: .timedOut)
        }
    }

    private func handleAnswer(_ answer: ProviderAnswer, context: Context) {
        guard !context.isCancelled else { return }

        switch context.finish {
        case .timedOut:
            Logger.common(message: "[TicketService] Ticket provider answered after the request ended, the answer is ignored",
                          level: .error,
                          category: .inAppMessages)
        case .answered:
            Logger.common(message: "[TicketService] Ticket request was already answered, the answer is ignored",
                          level: .error,
                          category: .inAppMessages)
        case nil:
            switch answer {
            case .resolved(let ticket?) where !ticket.isEmpty:
                Logger.common(message: "[TicketService] Ticket requested: provider returned a ticket", level: .info, category: .inAppMessages)
                complete(context, .ticket(ticket), finish: .answered)
            case .resolved:
                Logger.common(message: "[TicketService] Ticket requested: provider returned no ticket", level: .info, category: .inAppMessages)
                complete(context, .noTicket, finish: .answered)
            case let .rejected(errorCode, description):
                Logger.common(message: "[TicketService] Ticket requested: provider failed with \(description)",
                              level: .error,
                              category: .inAppMessages)
                complete(context, .providerFailed(errorCode: errorCode), finish: .answered)
            }
        }
    }

    private func complete(_ context: Context, _ outcome: TicketOutcome, finish: Finish) {
        context.finish = finish
        let completion = context.completion
        context.completion = nil
        guard !context.isCancelled else { return }

        completion?(outcome)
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
