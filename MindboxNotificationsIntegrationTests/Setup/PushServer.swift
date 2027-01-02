//
//  PushServer.swift
//  MindboxNotificationsIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Synchronization

final class PushServer: Sendable {
    enum Answer {
        case data(Data)
        case status(Int)
        case noConnection
        case nothing
    }

    private struct State {
        var answers: [String: Answer] = [:]
        var received: [URLRequest] = []
        var answered: [String] = []
        var held: [String: [@Sendable () -> Void]] = [:]
        var waiting: [@Sendable ([URLRequest]) -> Bool] = []
    }

    private static let startedCount = Atomic(0)

    let host: String
    private let state = Mutex(State())

    init() {
        host = "push-\(Self.startedCount.add(1, ordering: .relaxed).newValue).example.com"
        Network.connect(self)
    }

    func answer(_ path: String, with answer: Answer) {
        state.withLock { $0.answers[path] = answer }
    }

    func holdAnswers(to path: String) {
        state.withLock { $0.held[path] = [] }
    }

    func releaseAnswers(to path: String) {
        let answers = state.withLock { $0.held.removeValue(forKey: path) }
        answers?.forEach { $0() }
    }

    func hasAnswered(_ path: String) -> Bool {
        state.withLock { $0.answered.contains(path) }
    }

    func requests(to path: String) -> [URLRequest] {
        state.withLock { $0.received.filter { $0.url?.path == path } }
    }

    @MainActor
    func waitForRequest(to path: String) async throws {
        let _: Void = try await callback("a request to \(path), the server has \(self.receivedPaths)") { done in
            self.state.withLock { state in
                let isDone: @Sendable ([URLRequest]) -> Bool = { received in
                    guard received.contains(where: { $0.url?.path == path }) else { return false }
                    done(())
                    return true
                }
                if !isDone(state.received) {
                    state.waiting.append(isDone)
                }
            }
        }
    }

    private var receivedPaths: [String] {
        state.withLock { $0.received.compactMap { $0.url?.path } }
    }

    fileprivate func receive(_ request: URLRequest, reply: @escaping @Sendable (Answer) -> Void) -> Bool {
        let path = request.url?.path ?? ""
        let (isKnown, send): (Bool, (@Sendable () -> Void)?) = state.withLock { state in
            state.received.append(request)
            let received = state.received
            state.waiting.removeAll { $0(received) }
            guard let answer = state.answers[path] else { return (false, nil) }
            let send: @Sendable () -> Void = { [self] in
                self.state.withLock { $0.answered.append(path) }
                reply(answer)
            }
            guard state.held[path] == nil else {
                state.held[path]?.append(send)
                return (true, nil)
            }
            return (true, send)
        }
        send?()
        return isKnown
    }
}

private final class Network: URLProtocol, @unchecked Sendable {
    private static let servers = Mutex<[String: PushServer]>([:])

    static func connect(_ server: PushServer) {
        takeOver
        servers.withLock { $0[server.host] = server }
    }

    private static let takeOver: Void = takeOverNetwork()

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let server = request.url?.host.flatMap { host in Self.servers.withLock { $0[host] } }
        var received = request
        received.httpBody = request.sentBody
        guard let url = request.url, server?.receive(received, reply: { self.reply(to: url, with: $0) }) == true else {
            fatalError("A request no server answers: \(request)")
        }
    }

    override func stopLoading() {}

    private func reply(to url: URL, with answer: PushServer.Answer) {
        switch answer {
        case .data(let data): reply(to: url, status: 200, data: data)
        case .status(let status): reply(to: url, status: status, data: Data())
        case .noConnection: client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        case .nothing: break
        }
    }

    private func reply(to url: URL, status: Int, data: Data) {
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
