//
//  DynamicParamsOperationLogTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 23.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import Testing
@_spi(Internal) @testable import Mindbox
@testable import MindboxLogger

@Suite("Logs of a confidential operation", .serialized)
struct DynamicParamsOperationLogTests {

    init() {
        TestConfiguration.configure()
    }

    private func send(isConfidential: Bool, operation: String, secret: String, statusCode: Int) async throws -> [String] {
        let storage = MockPersistenceStorage()
        storage.configuration = try MBConfiguration(endpoint: "test-endpoint", domain: "api.mindbox.ru")
        storage.deviceUUID = UUID().uuidString
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OperationAnswerProtocol.self]
        OperationAnswerProtocol.answer = (statusCode, Data(#"{"answer":"\#(secret)"}"#.utf8))
        let fetcher = MBNetworkFetcher(persistenceStorage: storage, session: URLSession(configuration: configuration))
        var event = Event(type: .syncEvent, body: BodyEncoder(encodable: CustomEvent(name: operation, payload: #"{"ticket":"\#(secret)"}"#)).body)
        event.isConfidential = isConfidential
        let route = EventRoute(EventWrapper(event: event, endpoint: "test-endpoint", deviceUUID: "device"))
        #expect(route.body == Data(#"{"ticket":"\#(secret)"}"#.utf8))

        let startedAt = Date()
        _ = await withCheckedContinuation { continuation in
            fetcher.requestRaw(route: route) { continuation.resume(returning: $0) }
        }

        var lines: [String] = []
        for _ in 0..<100 {
            try await Task.sleep(nanoseconds: 50_000_000)
            MBLoggerCoreDataManager.shared.debugWriteBufferToCD()
            lines = try MBLoggerCoreDataManager.shared.fetchPeriod(startedAt, Date().addingTimeInterval(5)).map(\.message)
            if lines.contains(where: { $0.contains("[Status code]: HTTP \(statusCode)") && $0.contains(operation) }) { break }
        }
        return lines
    }

    @Test("The request, the answer and the server error are logged without their bodies", arguments: [200, 400, 500])
    func bodiesAreHidden(statusCode: Int) async throws {
        let operation = "Op.\(UUID().uuidString)"
        let secret = "secret-\(UUID().uuidString)"

        let lines = try await send(isConfidential: true, operation: operation, secret: secret, statusCode: statusCode)

        #expect(lines.contains { $0.contains("[Method]: POST") && $0.contains(operation) })
        #expect(lines.contains { $0.contains("[Status code]: HTTP \(statusCode)") && $0.contains(operation) })
        #expect(!lines.contains { $0.contains(secret) })
    }

    @Test("An ordinary operation keeps its bodies in the logs")
    func ordinaryBodiesStay() async throws {
        let secret = "secret-\(UUID().uuidString)"

        let lines = try await send(isConfidential: false, operation: "Op.\(UUID().uuidString)", secret: secret, statusCode: 200)

        #expect(lines.filter { $0.contains(secret) }.count == 2)
    }
}

private final class OperationAnswerProtocol: URLProtocol {

    nonisolated(unsafe) static var answer: (statusCode: Int, body: Data) = (200, Data())

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if let url = request.url,
           let response = HTTPURLResponse(url: url, statusCode: Self.answer.statusCode, httpVersion: nil, headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Self.answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
