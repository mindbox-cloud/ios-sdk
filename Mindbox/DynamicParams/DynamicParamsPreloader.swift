//
//  DynamicParamsPreloader.swift
//  Mindbox
//
//  Created by Akylbek Utekeshev on 18.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation

struct DynamicParamsPreloader {

    static let timeoutSeconds = 3

    private let makeLoader: (DynamicParamsLoadingStrategy.ByUrl) -> DynamicParamsLoader
    private let timeout: TimeInterval

    init(timeout: TimeInterval = TimeInterval(DynamicParamsPreloader.timeoutSeconds),
         makeLoader: @escaping (DynamicParamsLoadingStrategy.ByUrl) -> DynamicParamsLoader = { ByUrlDynamicParamsLoader(strategy: $0) }) {
        self.timeout = timeout
        self.makeLoader = makeLoader
    }

    func load(_ strategy: DynamicParamsLoadingStrategy.ByUrl) -> DynamicParamsLoadResult {
        let loader = makeLoader(strategy)
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox()

        loader.load { result in
            box.set(result)
            semaphore.signal()
        }

        guard semaphore.wait(timeout: .now() + timeout) == .success, let result = box.value else {
            loader.cancel()
            return .failure(DynamicParamsLoadFailure(
                kind: .network,
                details: "Dynamic params were not loaded within \(String(format: "%g", timeout))s, url: \(strategy.url.absoluteString)"
            ))
        }
        return result
    }
}

private final class ResultBox {
    private let lock = NSLock()
    private var result: DynamicParamsLoadResult?

    var value: DynamicParamsLoadResult? {
        lock.lock()
        defer { lock.unlock() }
        return result
    }

    func set(_ newValue: DynamicParamsLoadResult) {
        lock.lock()
        result = newValue
        lock.unlock()
    }
}
