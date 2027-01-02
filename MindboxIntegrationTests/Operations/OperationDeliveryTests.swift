//
//  OperationDeliveryTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Testing
import Mindbox

extension OneAtATime.Operations {
    @MainActor
    @Suite("Operations the server does not take at once")
    struct OperationDeliveryTests {
        private let app: App

        init() async throws {
            app = try await App(pauseBeforeResending: 0)
            try app.launch()
            _ = try await app.server.operation("MobilePush.ApplicationInstalled")
        }

        @Test("An operation the server could not take is sent again, as the same one, until the server takes it", arguments: [
            [.status(500), .status(503)],
            [.noConnection, .noConnection]
        ] as [[Server.Failure]])
        func operationIsSentAgain(after failures: [Server.Failure]) async throws {
            app.server.fail("Integration.Order", with: failures)

            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Order", json: #"{"order": {"ids": {"externalId": "42"}}}"#)
            _ = try await app.server.operations("Integration.Order", count: failures.count + 1)
            try await app.quit()

            let attempts = app.server.operations("Integration.Order")
            let ages = attempts.compactMap { $0.parameter("dateTimeOffset").flatMap(Int.init) }
            #expect(attempts.count == failures.count + 1)
            #expect(Set(attempts.map { $0.parameter("transactionId") }).count == 1)
            #expect(Set(attempts.map(\.bodyText)) == [JSONText.of(#"{"order": {"ids": {"externalId": "42"}}}"#)])
            #expect(ages.count == attempts.count && ages == ages.sorted())
        }

        @Test("An operation the server rejects is not sent again and does not hold the next one", arguments: [400, 404])
        func rejectedOperationIsNotSentAgain(status: Int) async throws {
            app.server.fail("Integration.Rejected", with: [.status(status)])

            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Rejected", json: "{}")
            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Order", json: "{}")
            _ = try await app.server.operation("Integration.Order")
            try await app.quit()

            #expect(app.server.operations.map(\.name) == ["MobilePush.ApplicationInstalled", "Integration.Rejected", "Integration.Order"])
        }

        @Test("When the server asks to slow down, the app stops sending that operation and goes on with the others")
        func onlyTheNamedOperationSlowsDown() async throws {
            app.server.fail("Integration.Order", with: [.status(429)])

            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Order", json: "{}")
            _ = try await app.server.operation("Integration.Order")
            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Order", json: "{}")
            for name in ["Integration.Cart", "Integration.Favorites"] {
                Mindbox.shared.executeAsyncOperation(operationSystemName: name, json: "{}")
                _ = try await app.server.operation(name)
            }

            #expect(app.server.operations.map(\.name) == [
                "MobilePush.ApplicationInstalled", "Integration.Order", "Integration.Cart", "Integration.Favorites"
            ])
        }

        @Test("An app that moves to another endpoint starts without the pauses of the previous one")
        func anotherEndpointStartsWithoutPauses() async throws {
            app.server.fail("Integration.Order", with: [.status(429)])
            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Order", json: "{}")
            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Cart", json: "{}")
            _ = try await app.server.operation("Integration.Cart")

            try app.launch(endpoint: "\(app.endpoint)-moved")
            _ = try await app.server.operations("MobilePush.ApplicationInstalled", count: 2)
            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Order", json: "{}")

            let orders = try await app.server.operations("Integration.Order", count: 2)
            #expect(orders.map(\.endpoint) == [app.endpoint, "\(app.endpoint)-moved"])
        }

        @Test("Operations that piled up while the server was slow all reach it, each once, in the order of the calls")
        func piledUpOperationsReachTheServer() async throws {
            app.server.holdAnswers(to: "Integration.Cart")
            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Cart", json: "{}")
            _ = try await app.server.operation("Integration.Cart")

            for number in 0..<45 {
                Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Order", json: #"{"number": \#(number)}"#)
            }
            try await app.storeCalledOperations()
            app.server.releaseAnswers(to: "Integration.Cart")
            _ = try await app.server.operations("Integration.Order", count: 45)
            try await app.quit()

            #expect(app.server.operations("Integration.Order").map { $0.body["number"] as? Int } == Array(0..<45))
        }
    }
}
