//
//  WithdrawnIdentifierTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
import Mindbox

extension OneAtATime.AdvertisingIdentifier {
    @MainActor
    @Suite("Advertising id the user does not let the app give")
    struct WithdrawnIdentifierTests {
        private let id = AdvertisingIdentifier.ofThePhone
        private let given = "api-tracking.example.com: apple \(AdvertisingIdentifier.ofThePhone.uuidString)"
        private let cleared = "api.example.com: none"
        private let app: App

        init() async throws {
            app = try await App(trackingDomains: ["api-tracking.example.com"])
        }

        @Test("An app whose user has never allowed tracking sends nothing about it", arguments: [nil, AdvertisingIdentifier.withoutConsent])
        func nothingIsSentWithoutConsent(answer: UUID?) async throws {
            try app.launch()
            Mindbox.shared.setAdvertisingIdentifier(answer)
            try await app.quit()

            #expect(app.server.operations.map(\.name) == ["MobilePush.ApplicationInstalled"])
        }

        @Test("When the user allows tracking after all, the advertising id is sent at once", arguments: [nil, AdvertisingIdentifier.withoutConsent])
        func identifierIsSentAfterALateConsent(answer: UUID?) async throws {
            try app.launch()
            Mindbox.shared.setAdvertisingIdentifier(answer)
            Mindbox.shared.setAdvertisingIdentifier(id)
            try await app.quit()

            #expect(app.server.advertisingIdentifiers == [given])
        }

        @Test("When the user takes the consent back, the server is asked once to clear the advertising id", arguments: [nil, AdvertisingIdentifier.withoutConsent])
        func withdrawnIdentifierIsCleared(answer: UUID?) async throws {
            try app.launch()
            Mindbox.shared.setAdvertisingIdentifier(id)
            try await app.relaunch()
            Mindbox.shared.setAdvertisingIdentifier(answer)
            Mindbox.shared.setAdvertisingIdentifier(answer)
            try await app.relaunch()
            Mindbox.shared.setAdvertisingIdentifier(answer)
            try await app.quit()

            #expect(app.server.advertisingIdentifiers == [given, cleared])
        }

        @Test("When the user allows tracking again, the advertising id is sent again, the same or a new one", arguments: [
            AdvertisingIdentifier.ofThePhone, AdvertisingIdentifier.renewed
        ])
        func identifierIsSentAgainAfterTheWithdrawal(next: UUID) async throws {
            try app.launch()
            for (count, answer) in [id, nil, next].enumerated() {
                Mindbox.shared.setAdvertisingIdentifier(answer)
                _ = try await app.server.operations("MobilePush.ApplicationInfoUpdated", count: count + 1)
            }
            try await app.quit()

            #expect(app.server.advertisingIdentifiers == [given, cleared, "api-tracking.example.com: apple \(next.uuidString)"])
        }

        enum Update: CaseIterable {
            case movedToAnotherEndpoint
            case noLongerListsTheTrackingHost
        }

        @Test("The consent taken back reaches the server after an update of the app too", arguments: Update.allCases)
        func identifierIsClearedAfterAnUpdate(update: Update) async throws {
            try app.launch()
            Mindbox.shared.setAdvertisingIdentifier(id)
            try await app.quit()

            switch update {
            case .movedToAnotherEndpoint:
                try app.launch(endpoint: "\(app.endpoint)-moved")
            case .noLongerListsTheTrackingHost:
                app.trackingDomains = []
                try await app.die()
                try app.launch()
            }
            Mindbox.shared.setAdvertisingIdentifier(nil)
            try await app.quit()

            #expect(app.server.advertisingIdentifiers == [given, cleared])
        }
    }
}
