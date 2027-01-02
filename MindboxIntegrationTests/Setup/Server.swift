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
    let method: String?
    let url: URL
    let headers: [String: String]
    fileprivate let data: Data

    var body: [String: Any] { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:] }
    var size: Int { data.count }
    var bodyText: String { JSONText.of(data, uuidsHidden: true) }
    var parameterNames: Set<String> { Set((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map(\.name)) }

    var name: String { isDelivery ? "Push.Delivered" : parameter("operation") ?? url.deletingPathExtension().lastPathComponent }
    var endpoint: String? { isDelivery ? url.host : parameter("endpointId") ?? body["endpointId"] as? String }
    var deviceUUID: String? { parameter("deviceUUID") }

    fileprivate var isConfig: Bool { url.path.hasPrefix("/mobile/byendpoint/") }
    fileprivate var isDelivery: Bool { url.path.hasPrefix("/mp/t/delivered/") }
    fileprivate var isOperation: Bool { parameter("operation") != nil || url.path == "/v1.1/customer/mobile-track-visit" || isDelivery }

    func parameter(_ name: String) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }
}

final class Server: Sendable {
    enum Failure: Sendable {
        case status(Int)
        case noConnection
    }

    fileprivate enum Reply {
        case json(String)
        case failure(Failure)
    }

    private struct State {
        var received: [ServerRequest] = []
        var answers: [String: String] = [:]
        var failures: [String: [Failure]] = [:]
        var waiting: [@Sendable ([ServerRequest]) -> Bool] = []
        var held: [String: [@Sendable () -> Void]] = [:]
        var isDown = false
    }

    private let state = Mutex(State())

    var operations: [ServerRequest] {
        state.withLock { $0.received.filter(\.isOperation) }
    }

    func operations(_ name: String) -> [ServerRequest] {
        operations.filter { $0.name == name }
    }

    var isDown: Bool {
        get { state.withLock { $0.isDown } }
        set { state.withLock { $0.isDown = newValue } }
    }

    func answer(_ operation: String, with json: String) {
        state.withLock { $0.answers[operation] = json }
    }

    func fail(_ operation: String, with failures: [Failure]) {
        state.withLock { $0.failures[operation] = failures }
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

    fileprivate func receive(_ request: ServerRequest, answer: @escaping @Sendable (Reply) -> Void) {
        let reply: (@Sendable () -> Void)? = state.withLock { state in
            state.received.append(request)
            let received = state.received
            state.waiting.removeAll { $0(received) }
            guard !state.isDown else {
                return { answer(.failure(.status(503))) }
            }
            if let failure = state.failures[request.name]?.first {
                state.failures[request.name]?.removeFirst()
                return { answer(.failure(failure)) }
            }
            guard let json = state.answers[request.name] ?? (request.isOperation ? #"{"status":"Success"}"# : nil) else {
                return { answer(.failure(.status(404))) }
            }
            guard state.held[request.name] == nil else {
                state.held[request.name]?.append { answer(.json(json)) }
                return nil
            }
            return { answer(.json(json)) }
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

    private static let takeOver: Void = takeOverNetwork()

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let received = ServerRequest(method: request.httpMethod, url: url, headers: request.allHTTPHeaderFields ?? [:], data: request.sentBody)
        let endpoint = received.isConfig ? received.name : received.endpoint ?? ""
        guard received.isConfig || received.isOperation,
              let server = Self.servers.withLock({ $0[endpoint] }) else {
            fatalError("A request no server answers: \(url)")
        }
        server.receive(received) { reply in
            switch reply {
            case let .json(json): self.answer(url, status: 200, text: json)
            case let .failure(.status(status)): self.answer(url, status: status, text: "")
            case .failure(.noConnection): self.client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            }
        }
    }

    private func answer(_ url: URL, status: Int, text: String) {
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
