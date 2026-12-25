//
//  DynamicParamsPreloader.swift
//  Mindbox
//
//  Created by Akylbek Utekeshev on 18.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import MindboxLogger

enum DynamicParamsPreload: Equatable {
    case loaded([String: JSONValue], warnings: [InappShowWarning] = [])
    case failed(DynamicParamsLoadFailure)
    case sessionEnded
}

struct DynamicParamsPreloader {

    static let timeoutSeconds = 3

    private let timeout: TimeInterval
    private let notificationCenter: NotificationCenter
    private let makeLoader: (DynamicParamsLoadingStrategy.ByUrl) -> DynamicParamsLoader
    private let makeByOperationLoader: (DynamicParamsLoadingStrategy.ByOperation) -> DynamicParamsLoader

    init(timeout: TimeInterval = TimeInterval(DynamicParamsPreloader.timeoutSeconds),
         notificationCenter: NotificationCenter = .default,
         makeLoader: @escaping (DynamicParamsLoadingStrategy.ByUrl) -> DynamicParamsLoader = { ByUrlDynamicParamsLoader(strategy: $0) },
         makeByOperationLoader: @escaping (DynamicParamsLoadingStrategy.ByOperation) -> DynamicParamsLoader = Self.byOperationLoader) {
        self.timeout = timeout
        self.notificationCenter = notificationCenter
        self.makeLoader = makeLoader
        self.makeByOperationLoader = makeByOperationLoader
    }

    static func byOperationLoader(_ strategy: DynamicParamsLoadingStrategy.ByOperation) -> DynamicParamsLoader {
        ByOperationDynamicParamsLoader(strategy: strategy,
                                       ticketService: DI.injectOrFail(TicketServiceProtocol.self),
                                       eventRepository: DI.injectOrFail(EventRepository.self))
    }

    func load(_ strategy: DynamicParamsLoadingStrategy,
              inSession sessionEpoch: Int?,
              onAppReturnWait: (TimeInterval) -> Void = { _ in }) -> DynamicParamsPreload {
        let semaphore = DispatchSemaphore(value: 0)
        let observer = notificationCenter.addObserver(forName: .shouldDiscardInapps, object: nil, queue: nil) { _ in
            semaphore.signal()
        }
        defer { notificationCenter.removeObserver(observer) }

        guard !hasEnded(sessionEpoch) else { return .sessionEnded }

        let (loader, deadline) = makeLoader(for: strategy)
        let answer = Locked<DynamicParamsLoadResult?>(wrappedValue: nil)
        loader.load { result in
            answer.wrappedValue = result
            semaphore.signal()
        }

        while answer.wrappedValue == nil, !hasEnded(sessionEpoch), semaphore.wait(timeout: deadline) == .success {}
        onAppReturnWait(loader.appReturnWait)

        guard !hasEnded(sessionEpoch) else {
            loader.cancel()
            return .sessionEnded
        }

        switch answer.wrappedValue {
        case .success(let params, let warnings):
            return .loaded(params, warnings: warnings)
        case .failure(let failure):
            return .failed(failure)
        case nil:
            loader.cancel()
            return .failed(timeoutFailure(of: strategy))
        }
    }

    private func makeLoader(for strategy: DynamicParamsLoadingStrategy) -> (loader: DynamicParamsLoader, deadline: DispatchTime) {
        switch strategy {
        case .byUrl(let byUrl): return (makeLoader(byUrl), .now() + timeout)
        case .byOperation(let byOperation): return (makeByOperationLoader(byOperation), .distantFuture)
        }
    }

    private func hasEnded(_ sessionEpoch: Int?) -> Bool {
        sessionEpoch.map(SessionTemporaryStorage.shared.ledger.hasEnded) ?? false
    }

    private func timeoutFailure(of strategy: DynamicParamsLoadingStrategy) -> DynamicParamsLoadFailure {
        let source = strategy.byUrl.map { ", url: \($0.url.absoluteString)" } ?? ""
        return DynamicParamsLoadFailure(kind: .network, details: "Dynamic params were not loaded within \(String(format: "%g", timeout))s\(source)")
    }
}
