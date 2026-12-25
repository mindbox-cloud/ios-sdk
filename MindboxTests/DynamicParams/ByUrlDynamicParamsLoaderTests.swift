//
//  ByUrlDynamicParamsLoaderTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 17.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import Testing
@_spi(Internal) @testable import Mindbox

@Suite("By-url dynamic params loader")
struct ByUrlDynamicParamsLoaderTests {

    private static func uniqueUrl() -> URL {
        URL(string: "https://params.test/\(UUID().uuidString).json")!
    }

    private func makeLoader(url: URL, params: [String: String]) -> ByUrlDynamicParamsLoader {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DynamicParamsStubURLProtocol.self]
        return ByUrlDynamicParamsLoader(strategy: .init(url: url, params: params),
                                        session: URLSession(configuration: configuration))
    }

    private func load(body: String, status: Int = 200, params: [String: String]) async -> DynamicParamsLoadResult {
        await load(data: Data(body.utf8), status: status, params: params)
    }

    private func load(data: Data, status: Int = 200, params: [String: String]) async -> DynamicParamsLoadResult {
        await load(url: Self.uniqueUrl(), data: data, status: status, params: params)
    }

    private func load(url: URL, data: Data, status: Int = 200, params: [String: String]) async -> DynamicParamsLoadResult {
        DynamicParamsStubURLProtocol.register(url, .response(status: status, data: data))
        let loader = makeLoader(url: url, params: params)
        return await withCheckedContinuation { continuation in
            loader.load { continuation.resume(returning: $0) }
        }
    }

    private func failureDetails(_ result: DynamicParamsLoadResult) -> String? {
        if case .failure(let failure) = result { return failure.details }
        return nil
    }

    private func failureKind(_ result: DynamicParamsLoadResult) -> DynamicParamsLoadFailure.Kind? {
        if case .failure(let failure) = result { return failure.kind }
        return nil
    }

    private func values(_ result: DynamicParamsLoadResult) -> [String: JSONValue]? {
        if case .success(let values, _) = result { return values }
        return nil
    }

    @Test("Each param name gets the value at its path")
    func topLevelValues() async {
        let result = await load(body: #"{ "html": "<b>hi</b>", "title": "T", "extra": "x" }"#,
                                params: ["html": "html", "caption": "title"])

        #expect(values(result) == ["html": .string("<b>hi</b>"), "caption": .string("T")])
    }

    @Test("Nested paths are joined with dots")
    func nestedPaths() async {
        let result = await load(body: #"{ "a": { "b": { "c": "deep" } }, "a.b": "flat" }"#,
                                params: ["value": "a.b.c"])

        #expect(values(result) == ["value": .string("deep")])
    }

    @Test("Non-string values pass through")
    func nonStringValues() async {
        let body = #"{ "n": 5, "f": 1.5, "t": true, "off": false, "o": { "k": "v" }, "list": [1, 2] }"#
        let result = await load(body: body, params: ["n": "n", "f": "f", "t": "t", "off": "off", "o": "o", "list": "list"])

        let loaded = values(result)
        #expect(loaded?["n"] == .int(5))
        #expect(loaded?["f"] == .double(1.5))
        #expect(loaded?["t"] == .bool(true))
        #expect(loaded?["off"] == .bool(false))
        #expect(loaded?["o"] == .object(["k": .string("v")]))
        #expect(loaded?["list"] == .array([.int(1), .int(2)]))
    }

    @Test("A request is a plain GET to the url")
    func requestIsAGet() async {
        let url = Self.uniqueUrl()
        DynamicParamsStubURLProtocol.register(url, .response(status: 200, data: Data(#"{ "a": "b" }"#.utf8)))
        let loader = makeLoader(url: url, params: ["a": "a"])

        _ = await withCheckedContinuation { continuation in
            loader.load { continuation.resume(returning: $0) }
        }

        let request = DynamicParamsStubURLProtocol.lastRequest(for: url)
        #expect(request?.httpMethod == "GET")
        #expect(request?.url == url)
        #expect(request?.httpBody == nil)
    }

    @Test("A network error fails the load")
    func networkError() async {
        let url = Self.uniqueUrl()
        DynamicParamsStubURLProtocol.register(url, .error(code: NSURLErrorNotConnectedToInternet))
        let loader = makeLoader(url: url, params: ["a": "a"])

        let result = await withCheckedContinuation { continuation in
            loader.load { continuation.resume(returning: $0) }
        }

        #expect(failureDetails(result) == "Request failed: NSURLErrorDomain \(NSURLErrorNotConnectedToInternet), url: \(url.absoluteString)")
    }

    @Test("A non-2xx status fails the load and the details mention the code",
          arguments: [199, 301, 400, 404, 500, 503])
    func nonSuccessStatus(status: Int) async {
        let result = await load(body: #"{ "a": "b" }"#, status: status, params: ["a": "a"])

        #expect(failureDetails(result)?.contains("\(status)") == true)
    }

    @Test("Any 2xx status with a valid body succeeds", arguments: [200, 201, 202, 299])
    func successStatuses(status: Int) async {
        let result = await load(body: #"{ "a": "b" }"#, status: status, params: ["a": "a"])

        #expect(values(result) == ["a": .string("b")])
    }

    @Test("A body that is not a JSON object fails the load",
          arguments: ["", "not json", "[]", #"["a"]"#, "5", #""text""#, "null", "true", "{ broken"])
    func bodyIsNotAnObject(body: String) async {
        let result = await load(body: body, params: ["a": "a"])

        #expect(failureDetails(result) != nil)
    }

    @Test("A missing, null or empty value fails the load and the details mention the path",
          arguments: [#"{}"#, #"{ "x": {} }"#, #"{ "x": { "y": null } }"#, #"{ "x": { "y": "" } }"#,
                      #"{ "x": "text" }"#, #"{ "x": [ { "y": "v" } ] }"#, #"{ "x": { "y": 1 } }"#])
    func badValue(body: String) async {
        let result = await load(body: body, params: ["a": "x.y.z"])

        #expect(failureDetails(result)?.contains("x.y.z") == true)
    }

    @Test("A top-level null or empty string fails the load")
    func topLevelNullAndEmpty() async {
        let nullResult = await load(body: #"{ "a": null }"#, params: ["a": "a"])
        let emptyResult = await load(body: #"{ "a": "" }"#, params: ["a": "a"])

        #expect(failureDetails(nullResult)?.contains("a") == true)
        #expect(failureDetails(emptyResult)?.contains("a") == true)
    }

    @Test("One bad value among good ones fails the whole load")
    func oneBadValueFailsAll() async {
        let result = await load(body: #"{ "good": "v", "bad": "" }"#, params: ["g": "good", "b": "bad"])

        #expect(values(result) == nil)
        #expect(failureDetails(result)?.contains("bad") == true)
    }

    @Test("Every kind of failure ends with the file url")
    func detailsEndWithUrl() async {
        let cases: [(body: String, status: Int, params: [String: String])] = [
            (#"{ "a": "b" }"#, 404, ["a": "a"]),
            ("not json", 200, ["a": "a"]),
            (#"{ "a": "" }"#, 200, ["a": "a"])
        ]

        for item in cases {
            let url = Self.uniqueUrl()
            let result = await load(url: url, data: Data(item.body.utf8), status: item.status, params: item.params)
            #expect(failureDetails(result)?.hasSuffix(", url: \(url.absoluteString)") == true)
        }
    }

    @Test("The file content never appears in the failure details")
    func contentNeverInDetails() async {
        let secret = "SECRET-CONTENT-12345"
        let bodies = [
            "{ \"other\": \"\(secret)\" }",
            "[\"\(secret)\"]",
            "\(secret) is not json",
            "{ \"a\": { \"b\": \"\(secret)\" } }"
        ]

        for body in bodies {
            let result = await load(body: body, params: ["a": "a.b.c"])
            let details = failureDetails(result)
            #expect(details != nil)
            #expect(details?.contains(secret) == false)
        }

        let httpResult = await load(body: "{ \"a\": \"\(secret)\" }", status: 500, params: ["a": "a"])
        #expect(failureDetails(httpResult)?.contains(secret) == false)
    }

    @Test("A request error is a network failure", arguments: [NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut])
    func requestErrorKind(code: Int) async {
        let url = Self.uniqueUrl()
        DynamicParamsStubURLProtocol.register(url, .error(code: code))
        let loader = makeLoader(url: url, params: ["a": "a"])

        let result = await withCheckedContinuation { continuation in
            loader.load { continuation.resume(returning: $0) }
        }

        #expect(failureKind(result) == .network)
    }

    @Test("A non-2xx status is a network failure even with a good body", arguments: [199, 301, 404, 500])
    func nonSuccessStatusKind(status: Int) async {
        let result = await load(body: #"{ "a": "b" }"#, status: status, params: ["a": "a"])

        #expect(failureKind(result) == .network)
    }

    @Test("A 2xx body that is not a JSON object is a content failure",
          arguments: ["", "not json", "[]", "5", "null", "{ broken"])
    func notAnObjectKind(body: String) async {
        let result = await load(body: body, params: ["a": "a"])

        #expect(failureKind(result) == .content)
    }

    @Test("A missing, null or empty path value is a content failure",
          arguments: [#"{}"#, #"{ "a": null }"#, #"{ "a": "" }"#])
    func badValueKind(body: String) async {
        let result = await load(body: body, params: ["a": "a"])

        #expect(failureKind(result) == .content)
    }

    @Test("A file that does not arrive in time is a network failure")
    func preloaderTimeoutKind() {
        let url = Self.uniqueUrl()
        DynamicParamsStubURLProtocol.register(url, .delayed(seconds: 1, status: 200, data: Data(#"{ "a": "b" }"#.utf8)))
        let preloader = DynamicParamsPreloader(timeout: 0.05, makeLoader: { _ in makeLoader(url: url, params: ["a": "a"]) })

        let result = preloader.load(.byUrl(.init(url: url, params: ["a": "a"])), inSession: nil)

        guard case .failed(let failure) = result else { Issue.record("not failed: \(result)"); return }
        #expect(failure.kind == .network)
    }

    @Test("After cancel the completion is never called, even if the response comes later")
    func cancelSilencesALateResponse() async throws {
        let url = Self.uniqueUrl()
        DynamicParamsStubURLProtocol.register(url, .delayed(seconds: 0.3, status: 200, data: Data(#"{ "a": "b" }"#.utf8)))
        let loader = makeLoader(url: url, params: ["a": "a"])
        let counter = CompletionCounter()

        loader.load { _ in counter.hit() }
        loader.cancel()
        try await Task.sleep(nanoseconds: 800_000_000)

        #expect(counter.count == 0)
    }

    @Test("After cancel a failing response is not reported either")
    func cancelSilencesALateFailure() async throws {
        let url = Self.uniqueUrl()
        DynamicParamsStubURLProtocol.register(url, .delayed(seconds: 0.3, status: 500, data: Data()))
        let loader = makeLoader(url: url, params: ["a": "a"])
        let counter = CompletionCounter()

        loader.load { _ in counter.hit() }
        loader.cancel()
        try await Task.sleep(nanoseconds: 800_000_000)

        #expect(counter.count == 0)
    }

    @Test("A cancel after the completion changes nothing and does not crash")
    func cancelAfterCompletion() async {
        let url = Self.uniqueUrl()
        DynamicParamsStubURLProtocol.register(url, .response(status: 200, data: Data(#"{ "a": "b" }"#.utf8)))
        let loader = makeLoader(url: url, params: ["a": "a"])

        let result = await withCheckedContinuation { continuation in
            loader.load { continuation.resume(returning: $0) }
        }
        loader.cancel()
        loader.cancel()

        #expect(values(result) == ["a": .string("b")])
    }
}

private final class CompletionCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var hits = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return hits
    }

    func hit() {
        lock.lock()
        hits += 1
        lock.unlock()
    }
}

private final class DynamicParamsStubURLProtocol: URLProtocol {

    enum Behavior {
        case response(status: Int, data: Data)
        case delayed(seconds: Double, status: Int, data: Data)
        case error(code: Int)
    }

    private static let lock = NSLock()
    private static var behaviors: [String: Behavior] = [:]
    private static var requests: [String: URLRequest] = [:]

    static func register(_ url: URL, _ behavior: Behavior) {
        lock.lock()
        behaviors[url.absoluteString] = behavior
        lock.unlock()
    }

    static func lastRequest(for url: URL) -> URLRequest? {
        lock.lock()
        defer { lock.unlock() }
        return requests[url.absoluteString]
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.lock.lock()
        Self.requests[url.absoluteString] = request
        let behavior = Self.behaviors[url.absoluteString]
        Self.lock.unlock()

        switch behavior {
        case .response(let status, let data):
            deliver(url: url, status: status, data: data)
        case .delayed(let seconds, let status, let data):
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in
                self?.deliver(url: url, status: status, data: data)
            }
        case .error(let code):
            client?.urlProtocol(self, didFailWithError: NSError(domain: NSURLErrorDomain, code: code))
        case nil:
            client?.urlProtocol(self, didFailWithError: NSError(domain: NSURLErrorDomain, code: NSURLErrorBadURL))
        }
    }

    override func stopLoading() {}

    private func deliver(url: URL, status: Int, data: Data) {
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
