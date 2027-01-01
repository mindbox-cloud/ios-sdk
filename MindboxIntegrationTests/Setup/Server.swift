//
//  Server.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Synchronization
import Testing

struct ServerRequest: Sendable {
    let url: URL
    fileprivate let data: Data

    var body: [String: Any] { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:] }
    var bodyText: String { JSONText.of(data, uuidsHidden: true) }

    var name: String { parameter("operation") ?? url.deletingPathExtension().lastPathComponent }
    var endpoint: String? { parameter("endpointId") ?? body["endpointId"] as? String }
    var deviceUUID: String? { parameter("deviceUUID") }

    fileprivate var isConfig: Bool { url.path.hasPrefix("/mobile/byendpoint/") }
    fileprivate var isOperation: Bool { parameter("operation") != nil || url.path == "/v1.1/customer/mobile-track-visit" }

    private func parameter(_ name: String) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }
}

final class Server: Sendable {
    private struct State {
        var received: [ServerRequest] = []
        var answers: [String: String] = [:]
        var waiting: [@Sendable ([ServerRequest]) -> Bool] = []
        var held: [String: [@Sendable () -> Void]] = [:]
    }

    private let state = Mutex(State())

    var operations: [ServerRequest] {
        state.withLock { $0.received.filter(\.isOperation) }
    }

    func operations(_ name: String) -> [ServerRequest] {
        operations.filter { $0.name == name }
    }

    func answer(_ operation: String, with json: String) {
        state.withLock { $0.answers[operation] = json }
    }

    func holdAnswers(to operation: String) {
        state.withLock { $0.held[operation] = [] }
    }

    func releaseAnswers(to operation: String) {
        let answers = state.withLock { $0.held.removeValue(forKey: operation) }
        answers?.forEach { $0() }
    }

    @MainActor
    func operation(_ name: String) async throws -> ServerRequest {
        try #require(try await operations(name, count: 1).first)
    }

    @MainActor
    func operations(_ name: String, count: Int) async throws -> [ServerRequest] {
        try await callback("\(count) of \(name), the server has \(self.operations.map(\.name))") { done in
            self.state.withLock { state in
                let isDone: @Sendable ([ServerRequest]) -> Bool = { received in
                    let found = received.filter { $0.name == name }
                    guard found.count >= count else { return false }
                    done(found)
                    return true
                }
                if !isDone(state.received) {
                    state.waiting.append(isDone)
                }
            }
        }
    }

    fileprivate func receive(_ request: ServerRequest, answer: @escaping @Sendable (_ status: Int, _ json: String) -> Void) {
        let reply: (@Sendable () -> Void)? = state.withLock { state in
            state.received.append(request)
            let received = state.received
            state.waiting.removeAll { $0(received) }
            guard request.isOperation else {
                return { answer(404, "") }
            }
            let json = state.answers[request.name] ?? #"{"status":"Success"}"#
            guard state.held[request.name] == nil else {
                state.held[request.name]?.append { answer(200, json) }
                return nil
            }
            return { answer(200, json) }
        }
        reply?()
    }
}

final class Network: URLProtocol, @unchecked Sendable {
    private static let servers = Mutex<[String: Server]>([:])

    static func connect(_ server: Server, endpoint: String) {
        takeOver
        servers.withLock { $0[endpoint] = server }
    }

    private static let takeOver: Void = {
        URLProtocol.registerClass(Network.self)
        for name in ["defaultSessionConfiguration", "ephemeralSessionConfiguration"] {
            let selector = NSSelectorFromString(name)
            guard let getter = class_getClassMethod(URLSessionConfiguration.self, selector) else {
                fatalError("URLSessionConfiguration has no \(name)")
            }
            typealias Getter = @convention(c) (AnyObject, Selector) -> URLSessionConfiguration
            let original = unsafeBitCast(method_getImplementation(getter), to: Getter.self)
            let replacement: @convention(block) (AnyObject) -> URLSessionConfiguration = { owner in
                let configuration = original(owner, selector)
                configuration.protocolClasses = [Network.self]
                return configuration
            }
            method_setImplementation(getter, imp_implementationWithBlock(replacement))
        }
    }()

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let received = ServerRequest(url: url, data: Self.body(of: request))
        let endpoint = received.isConfig ? received.name : received.endpoint ?? ""
        guard received.isConfig || received.isOperation,
              let server = Self.servers.withLock({ $0[endpoint] }) else {
            Issue.record("A request no server answers: \(url)")
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        server.receive(received) { status, json in
            guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else { return }
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: Data(json.utf8))
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}

    private static func body(of request: URLRequest) -> Data {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                data.append(buffer, count: count)
            }
        }
        return data
    }
}
