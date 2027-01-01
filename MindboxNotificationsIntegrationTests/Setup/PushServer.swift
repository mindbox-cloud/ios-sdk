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
        case nothing
    }

    private struct State {
        var answers: [String: Answer] = [:]
        var received: [URLRequest] = []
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

    fileprivate func receive(_ request: URLRequest) -> Answer? {
        state.withLock { state in
            state.received.append(request)
            let received = state.received
            state.waiting.removeAll { $0(received) }
            return state.answers[request.url?.path ?? ""]
        }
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
        guard let url = request.url,
              let answer = Self.servers.withLock({ $0[url.host ?? ""] })?.receive(request) else {
            fatalError("A request no server answers: \(request)")
        }
        switch answer {
        case .data(let data): reply(to: url, status: 200, data: data)
        case .status(let status): reply(to: url, status: status, data: Data())
        case .nothing: break
        }
    }

    override func stopLoading() {}

    private func reply(to url: URL, status: Int, data: Data) {
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
