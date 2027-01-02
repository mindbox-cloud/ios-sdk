//
//  GivenIdentifierTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
import Mindbox

extension OneAtATime.AdvertisingIdentifier {
    @MainActor
    @Suite("Advertising id the user lets the app give")
    struct GivenIdentifierTests {
        private let id = AdvertisingIdentifier.ofThePhone
        private let app: App

        init() async throws {
            app = try await App(trackingDomains: ["api-tracking.example.com"])
        }

        @Test("The advertising id goes to the tracking host once, and nothing else goes there")
        func identifierGoesToTheTrackingHost() async throws {
            try app.launch()
            let installation = try await app.server.operation("MobilePush.ApplicationInstalled")
            Mindbox.shared.setAdvertisingIdentifier(id)
            Mindbox.shared.setAdvertisingIdentifier(id)
            let update = try await app.server.operation("MobilePush.ApplicationInfoUpdated")
            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Order", json: "{}")
            try await app.relaunch()
            Mindbox.shared.setAdvertisingIdentifier(id)
            Mindbox.shared.apnsTokenUpdate(deviceToken: Data([0x0A]))
            try await app.quit()

            #expect(app.server.operations.map { "\($0.url.host ?? ""): \($0.name)" } == [
                "api.example.com: MobilePush.ApplicationInstalled",
                "api-tracking.example.com: MobilePush.ApplicationInfoUpdated",
                "api.example.com: Integration.Order",
                "api.example.com: MobilePush.ApplicationInfoUpdated"
            ])
            #expect(app.server.advertisingIdentifiers == ["api-tracking.example.com: apple A1B2C3D4-E5F6-4A1B-8C2D-3E4F5A6B7C8D"])
            #expect(update.deviceUUID == installation.deviceUUID)
            #expect(update.bodyText == JSONText.of("""
            {
              "instanceId": "<UUID>",
              "version": 1,
              "isNotificationsEnabled": true,
              "tokens": [],
              "ids": [{"type": "apple", "value": "<UUID>"}]
            }
            """))
        }

        @Test("An advertising id given before the first start is sent once, after the registration of the app")
        func earlyIdentifierIsSentAfterTheRegistration() async throws {
            Mindbox.shared.setAdvertisingIdentifier(id)
            try app.launch()
            try app.launch()
            try await app.quit()

            #expect(app.server.operations.map(\.name) == ["MobilePush.ApplicationInstalled", "MobilePush.ApplicationInfoUpdated"])
            #expect(app.server.advertisingIdentifiers == ["api-tracking.example.com: apple \(id.uuidString)"])
        }

        @Test("An advertising id given before the start of an installed app is sent at that start")
        func identifierGivenBeforeTheStartIsSentAtIt() async throws {
            try app.launch()
            try await app.quit()

            Mindbox.shared.setAdvertisingIdentifier(id)
            try app.launch()
            try await app.quit()

            #expect(app.server.advertisingIdentifiers == ["api-tracking.example.com: apple \(id.uuidString)"])
        }

        @Test("A new advertising id of the phone replaces the one the server has")
        func newIdentifierIsSent() async throws {
            try app.launch()
            Mindbox.shared.setAdvertisingIdentifier(id)
            try await app.relaunch()
            Mindbox.shared.setAdvertisingIdentifier(AdvertisingIdentifier.renewed)
            try await app.quit()

            #expect(app.server.advertisingIdentifiers == [id, AdvertisingIdentifier.renewed].map { "api-tracking.example.com: apple \($0.uuidString)" })
        }

        @Test("The logs support gets from the phone do not show the advertising id")
        func logsDoNotShowTheIdentifier() async throws {
            try LogFolder.replace()
            try app.launch()
            Mindbox.shared.setAdvertisingIdentifier(id)

            let answer = try #require(try await app.answers(to: [LogRequest(id: "1")]).first)

            #expect(app.server.advertisingIdentifiers.count == 1)
            #expect(answer.lines.contains { $0.contains("api-tracking.example.com") && $0.contains("apple") })
            #expect(!answer.lines.contains { $0.localizedCaseInsensitiveContains(id.uuidString.prefix(8)) })
        }

        enum NoTrackingHost: CaseIterable {
            case notInTheManifest
            case operationsGoThroughAnotherDomain
        }

        @Test("The advertising id does not leave the phone when there is no tracking host for it", arguments: NoTrackingHost.allCases)
        func identifierStaysOnThePhone(reason: NoTrackingHost) async throws {
            switch reason {
            case .notInTheManifest:
                app.trackingDomains = ["api-tracking.example.org"]
                try await app.die()
                try app.launch()
            case .operationsGoThroughAnotherDomain:
                try app.launch(operationsDomain: "anonymizer.example.com")
            }
            Mindbox.shared.setAdvertisingIdentifier(id)
            try await app.quit()

            #expect(app.server.operations.map(\.name) == ["MobilePush.ApplicationInstalled"])
            #expect(app.server.advertisingIdentifiers == [])
        }

        @Test("An app that moves to another endpoint gives the advertising id to the new one too")
        func anotherEndpointGetsTheIdentifier() async throws {
            try app.launch()
            Mindbox.shared.setAdvertisingIdentifier(id)
            try await app.quit()

            try app.launch(endpoint: "\(app.endpoint)-moved")
            Mindbox.shared.setAdvertisingIdentifier(id)
            try await app.quit()

            #expect(app.server.operations("MobilePush.ApplicationInfoUpdated").map(\.endpoint) == [app.endpoint, "\(app.endpoint)-moved"])
            #expect(app.server.advertisingIdentifiers == Array(repeating: "api-tracking.example.com: apple \(id.uuidString)", count: 2))
        }

        @Test("An app that moves to another endpoint while it runs need not give the advertising id again")
        func anotherEndpointGetsTheIdentifierAtOnce() async throws {
            try app.launch()
            Mindbox.shared.setAdvertisingIdentifier(id)
            _ = try await app.server.operation("MobilePush.ApplicationInfoUpdated")

            try app.launch(endpoint: "\(app.endpoint)-moved")
            try await app.quit()

            #expect(app.server.operations("MobilePush.ApplicationInfoUpdated").map(\.endpoint) == [app.endpoint, "\(app.endpoint)-moved"])
            #expect(app.server.advertisingIdentifiers == Array(repeating: "api-tracking.example.com: apple \(id.uuidString)", count: 2))
        }

        @Test("An app whose manifest lists the main host as a tracking one is told so at the start, since iOS blocks that host")
        func wrongManifestIsReported() async throws {
            app.trackingDomains = ["api.example.com"]
            try await app.die()
            try app.launch()
            try await app.quit()

            #expect(app.complaintsAboutManifest.count == 1)
        }
    }
}
