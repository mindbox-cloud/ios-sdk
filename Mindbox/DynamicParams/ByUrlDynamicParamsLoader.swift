//
//  ByUrlDynamicParamsLoader.swift
//  Mindbox
//
//  Created by Akylbek Utekeshev on 17.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import MindboxLogger

final class ByUrlDynamicParamsLoader: DynamicParamsLoader {

    private let strategy: DynamicParamsLoadingStrategy.ByUrl
    private let session: URLSession
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var isCancelled = false

    init(strategy: DynamicParamsLoadingStrategy.ByUrl,
         session: URLSession = InAppWebViewHTMLFetcher.dynamicParamsSession()) {
        self.strategy = strategy
        self.session = session
    }

    func load(completion: @escaping (DynamicParamsLoadResult) -> Void) {
        let startedAt = ProcessInfo.processInfo.systemUptime
        Logger.common(message: "[DynamicParams] Loading params from \(strategy.url.absoluteString)",
                      category: .webViewInAppMessages)

        let task = session.dataTask(with: URLRequest(url: strategy.url)) { [weak self, strategy] data, response, error in
            if (error as NSError?)?.code == NSURLErrorCancelled || self?.isCancelledNow == true { return }
            let outcome = Self.makeOutcome(data: data, response: response, error: error, strategy: strategy)
            let status = (response as? HTTPURLResponse)?.statusCode
            let byteCount = data?.count ?? 0
            let duration = ProcessInfo.processInfo.systemUptime - startedAt
            guard let self, !self.isCancelledNow else { return }
            Self.log(outcome, status: status, byteCount: byteCount, duration: duration)
            completion(outcome.mapError { DynamicParamsLoadFailure(kind: $0.kind, details: "\($0.details), url: \(strategy.url.absoluteString)") })
        }

        lock.lock()
        defer { lock.unlock() }
        self.task = task
        task.resume()
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let task = task
        self.task = nil
        lock.unlock()
        task?.cancel()
    }

    private var isCancelledNow: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isCancelled
    }

    private static func makeOutcome(data: Data?,
                                    response: URLResponse?,
                                    error: Error?,
                                    strategy: DynamicParamsLoadingStrategy.ByUrl) -> DynamicParamsLoadResult {
        func fail(_ kind: DynamicParamsLoadFailure.Kind, _ reason: String) -> DynamicParamsLoadResult {
            .failure(DynamicParamsLoadFailure(kind: kind, details: reason))
        }

        if let error {
            let nsError = error as NSError
            return fail(.network, "Request failed: \(nsError.domain) \(nsError.code)")
        }

        if let status = (response as? HTTPURLResponse)?.statusCode, !(200...299).contains(status) {
            return fail(.network, "Unexpected HTTP status \(status)")
        }

        guard let data, case .object(let object)? = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return fail(.content, "Response is not a JSON object")
        }

        var loaded = [String: JSONValue]()
        for (name, path) in strategy.params {
            guard let value = value(at: path, in: object) else {
                return fail(.content, "Value at path '\(path)' is missing, null or empty")
            }
            loaded[name] = value
        }
        return .success(loaded)
    }

    private static func value(at path: String, in object: [String: JSONValue]) -> JSONValue? {
        var current = JSONValue.object(object)
        for key in path.split(separator: ".", omittingEmptySubsequences: false) {
            guard case .object(let fields) = current, let next = fields[String(key)] else { return nil }
            current = next
        }

        switch current {
        case .null: return nil
        case .string(let text) where text.isEmpty: return nil
        default: return current
        }
    }

    private static func log(_ outcome: DynamicParamsLoadResult,
                            status: Int?,
                            byteCount: Int,
                            duration: TimeInterval) {
        switch outcome {
        case .success:
            let statusText = status.map { "status \($0), " } ?? ""
            Logger.common(message: "[DynamicParams] Loaded: \(statusText)\(byteCount) bytes, \(String(format: "%.2f", duration))s",
                          category: .webViewInAppMessages)
        case .failure(let failure):
            Logger.common(message: "[DynamicParams] Loading failed: \(failure.details)",
                          level: .error, category: .webViewInAppMessages)
        }
    }
}
