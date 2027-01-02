//
//  UnconfirmedIdentifierTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
import Mindbox

extension OneAtATime.AdvertisingIdentifier {
    @MainActor
    @Suite("Advertising id the server has not confirmed")
    struct UnconfirmedIdentifierTests {
        private nonisolated static let given = "api-tracking.example.com: apple \(AdvertisingIdentifier.ofThePhone.uuidString)"
        private nonisolated static let cleared = "api.example.com: none"

        private let id = AdvertisingIdentifier.ofThePhone
        private let app: App

        init() async throws {
            app = try await App(pauseBeforeResending: 0, trackingDomains: ["api-tracking.example.com"])
        }

        enum Answer: CaseIterable {
            case serverError
            case rejection
            case noConnection
            case notFromOurServer
        }

        @Test("An advertising id the server has not confirmed is not repeated by itself, the next launch tells the server what holds then", arguments:
            Answer.allCases, [(AdvertisingIdentifier.ofThePhone, given), (nil, cleared)] as [(UUID?, String)]
        )
        func nextLaunchTellsTheServerAnew(answer: Answer, next: (identifier: UUID?, sent: String)) async throws {
            switch answer {
            case .serverError: app.server.fail("MobilePush.ApplicationInfoUpdated", with: [.status(500)])
            case .rejection: app.server.fail("MobilePush.ApplicationInfoUpdated", with: [.status(400)])
            case .noConnection: app.server.fail("MobilePush.ApplicationInfoUpdated", with: [.noConnection])
            case .notFromOurServer: app.server.answer("MobilePush.ApplicationInfoUpdated", with: "<html></html>")
            }
            try app.launch()
            Mindbox.shared.setAdvertisingIdentifier(id)
            try await app.quit()
            #expect(app.server.advertisingIdentifiers == [Self.given])
            #expect(app.server.operations("MobilePush.ApplicationInfoUpdated").count == 1)

            try app.launch()
            Mindbox.shared.setAdvertisingIdentifier(next.identifier)
            try await app.quit()

            #expect(app.server.advertisingIdentifiers == [Self.given, next.sent])
        }

        @Test("An app that dies before the server has answered tells it at the next launch what holds then", arguments: [
            (AdvertisingIdentifier.ofThePhone, given), (nil, cleared)
        ] as [(UUID?, String)])
        func nextLaunchAfterADeathTellsTheServerAnew(identifier: UUID?, sent: String) async throws {
            app.server.holdAnswers(to: "MobilePush.ApplicationInfoUpdated")
            try app.launch()
            Mindbox.shared.setAdvertisingIdentifier(id)
            let unanswered = try await app.server.operation("MobilePush.ApplicationInfoUpdated")
            try await app.die()
            app.server.releaseAnswers(to: "MobilePush.ApplicationInfoUpdated")

            try app.launch()
            Mindbox.shared.setAdvertisingIdentifier(identifier)
            try await app.quit()

            let last = app.server.operations("MobilePush.ApplicationInfoUpdated").last
            #expect(last?.parameter("transactionId") != unanswered.parameter("transactionId"))
            #expect(app.server.advertisingIdentifiers.last == sent)
        }

        enum AnswerToTheIdentifier: CaseIterable {
            case beforeTheWithdrawal
            case afterTheWithdrawal
        }

        @Test("When the withdrawal was lost on its way, the same advertising id is sent again at the next launch", arguments: AnswerToTheIdentifier.allCases)
        func identifierIsSentAgainAfterALostWithdrawal(answer: AnswerToTheIdentifier) async throws {
            try app.launch()
            _ = try await app.server.operation("MobilePush.ApplicationInstalled")
            switch answer {
            case .beforeTheWithdrawal:
                Mindbox.shared.setAdvertisingIdentifier(id)
                try await app.relaunch()
                app.server.fail("MobilePush.ApplicationInfoUpdated", with: [.noConnection])
                Mindbox.shared.setAdvertisingIdentifier(nil)
            case .afterTheWithdrawal:
                app.server.holdAnswers(to: "MobilePush.ApplicationInfoUpdated")
                Mindbox.shared.setAdvertisingIdentifier(id)
                _ = try await app.server.operation("MobilePush.ApplicationInfoUpdated")
                Mindbox.shared.setAdvertisingIdentifier(nil)
                try await app.finishStart()
                app.server.fail("MobilePush.ApplicationInfoUpdated", with: [.noConnection])
                app.server.releaseAnswers(to: "MobilePush.ApplicationInfoUpdated")
            }
            try await app.relaunch()
            Mindbox.shared.setAdvertisingIdentifier(id)
            try await app.quit()

            #expect(app.server.advertisingIdentifiers == [Self.given, Self.cleared, Self.given])
        }
    }
}
