//
//  AsyncOperationTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
import Mindbox

extension OneAtATime.Operations {
    @MainActor
    @Suite("Operations without an answer")
    struct AsyncOperationTests {
        private let app: App
        private let installation: ServerRequest

        init() async throws {
            app = try await App()
            try app.launch()
            installation = try await app.server.operation("MobilePush.ApplicationInstalled")
        }

        @Test("An operation reaches the server under its name, from this phone, with the body the app wrote")
        func operationReachesTheServer() async throws {
            let json = #"{"customer": {"ids": {"mindboxId": "2305"}}, "pointOfContact": "Скидка \"50%\"", "price": 99.5, "isNew": true, "note": null}"#

            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Order", json: json)

            let operation = try await app.server.operation("Integration.Order")
            #expect(operation.method == "POST")
            #expect(operation.url.host == "api.example.com")
            #expect(operation.url.path == "/v3/operations/async")
            #expect(operation.parameterNames == ["endpointId", "operation", "deviceUUID", "transactionId", "dateTimeOffset"])
            #expect(operation.deviceUUID == installation.deviceUUID)
            #expect(operation.parameter("transactionId").flatMap(UUID.init) != nil)
            #expect(try #require(operation.parameter("dateTimeOffset").flatMap(Int.init)) >= 0)
            #expect(operation.bodyText == JSONText.of(json))
        }

        @Test("Operations reach the server in the order of the calls")
        func operationsKeepTheirOrder() async throws {
            for number in 0..<30 {
                Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Order", json: #"{"number":\#(number)}"#)
            }

            let operations = try await app.server.operations("Integration.Order", count: 30)
            #expect(operations.map { $0.body["number"] as? Int } == Array(0..<30))
        }

        @Test("An operation with a wrong name or a broken JSON is not sent and does not stop the next one")
        func wrongOperationIsNotSent() async throws {
            Mindbox.shared.executeAsyncOperation(operationSystemName: "Мой заказ", json: "{}")
            Mindbox.shared.executeAsyncOperation(operationSystemName: "Мой заказ", operationBody: OperationBodyRequest())
            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Order\n", json: "{}")
            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Broken", json: #"{"customer": "#)
            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Order", json: "{}")

            _ = try await app.server.operation("Integration.Order")
            #expect(app.server.operations.map(\.name) == ["MobilePush.ApplicationInstalled", "Integration.Order"])
        }

        @Test("An operation the server has not answered before the app died is sent again at the next launch, as the same one")
        func unansweredOperationIsSentAgain() async throws {
            app.server.holdAnswers(to: "Integration.Order")
            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Order", json: #"{"order": {"ids": {"externalId": "42"}}}"#)
            _ = try await app.server.operation("Integration.Order")

            try await app.die()
            try app.launch()

            let operations = try await app.server.operations("Integration.Order", count: 2)
            let transactions = try operations.map { try #require($0.parameter("transactionId")) }
            #expect(Set(transactions).count == 1)
            #expect(Set(operations.map(\.bodyText)) == [JSONText.of(#"{"order": {"ids": {"externalId": "42"}}}"#)])
        }
    }
}
