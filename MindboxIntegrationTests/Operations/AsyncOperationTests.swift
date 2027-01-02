//
//  AsyncOperationTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Testing
import Mindbox

extension OneAtATime.Operations {
    @MainActor
    @Suite("Operations without an answer")
    struct AsyncOperationTests {
        private let app: App

        init() async throws {
            app = try await App()
            try app.launch()
            _ = try await app.server.operation("MobilePush.ApplicationInstalled")
        }

        @Test("Operations reach the server in the order of the calls")
        func operationsKeepTheirOrder() async throws {
            for number in 0..<30 {
                Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Order", json: #"{"number":\#(number)}"#)
            }

            let operations = try await app.server.operations("Integration.Order", count: 30)
            #expect(operations.map { $0.body["number"] as? Int } == Array(0..<30))
        }
    }
}
