//
//  OperationsTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
import Mindbox

extension OneAtATime {
    @MainActor
    @Suite("Operations of the app")
    struct OperationsTests {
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

        @Test("The app receives the promotions of the answer")
        func appReceivesPromotions() async throws {
            app.server.answer("Integration.Promotions", with: """
            {"status": "Success", "promoActions": [{"name": "Spring sale", "ids": {"externalId": "spring-sale"}}]}
            """)

            let answer = try await executeInBackground("Integration.Promotions", json: #"{"customer":{"ids":{"mindboxId":"2305"}}}"#)

            let promotions = try answer.result.get().promoAction
            #expect(answer.isOnMainThread)
            #expect(promotions?.map(\.name) == ["Spring sale"])
            #expect(app.server.operations("Integration.Promotions").map(\.url.path) == ["/v3/operations/sync"])
        }

        @Test("A call the SDK cannot send is answered with an error", arguments: [
            ("not a name", "{}", "operationSystemName"),
            ("Integration.InvalidJSON", "not a json", "operationBody")
        ])
        func invalidCallIsAnswered(name: String, json: String, wrongArgument: String) async throws {
            let answer = try await executeInBackground(name, json: json)

            #expect(answer.isOnMainThread)
            guard case let .failure(.validationError(error)) = answer.result else {
                Issue.record("\(answer.result)")
                return
            }
            #expect(error.validationMessages.map(\.location) == [wrongArgument])
        }

        private struct Answer {
            let result: Result<OperationResponse, MindboxError>
            let isOnMainThread: Bool
        }

        private func executeInBackground(_ name: String, json: String) async throws -> Answer {
            try await callback("the answer to \(name)") { done in
                Task.detached {
                    Mindbox.shared.executeSyncOperation(operationSystemName: name, json: json) { result in
                        done(Answer(result: result, isOnMainThread: Thread.isMainThread))
                    }
                }
            }
        }
    }
}
