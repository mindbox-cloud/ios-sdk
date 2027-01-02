//
//  RegistrationTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
@_spi(Internal) import Mindbox

extension OneAtATime.Start {
    @MainActor
    @Suite("Registration of the app")
    struct RegistrationTests {
        private let app: App

        init() async throws {
            app = try await App()
        }

        @Test("The first launch registers the app on the device")
        func firstLaunchRegistersTheApp() async throws {
            try app.launch()

            let installation = try await app.server.operation("MobilePush.ApplicationInstalled")
            let deviceUUID = try await callback("deviceUUID") { Mindbox.shared.getDeviceUUID($0) }
            #expect(installation.url.host == "api.example.com")
            #expect(installation.url.path == "/v3/operations/async")
            #expect(installation.deviceUUID == deviceUUID)
            #expect(UUID(uuidString: deviceUUID) != nil)
            #expect(installation.bodyText == JSONText.of("""
            {
              "instanceId": "<UUID>",
              "version": 0,
              "isNotificationsEnabled": true,
              "subscribe": false,
              "ianaTimeZone": "\(TimeZone.current.identifier)",
              "installationId": "",
              "tokens": []
            }
            """))
        }

        @Test("The next launch keeps deviceUUID and does not register the app again")
        func nextLaunchDoesNotRegisterAgain() async throws {
            try app.launch()
            let installation = try await app.server.operation("MobilePush.ApplicationInstalled")

            try await app.relaunch()
            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.NextLaunch", json: "{}")

            let operation = try await app.server.operation("Integration.NextLaunch")
            #expect(operation.deviceUUID == installation.deviceUUID)
            #expect(app.server.operations.map(\.name) == ["MobilePush.ApplicationInstalled", "Integration.NextLaunch"])
        }

        @Test("The app installed on another phone gets another deviceUUID")
        func anotherPhoneGetsAnotherDeviceUUID() async throws {
            try app.launch()
            let installation = try await app.server.operation("MobilePush.ApplicationInstalled")

            let anotherPhone = try await App()
            try anotherPhone.launch()

            #expect(try await anotherPhone.server.operation("MobilePush.ApplicationInstalled").deviceUUID != installation.deviceUUID)
        }

        enum Move: CaseIterable {
            case endpoint
            case domain
        }

        @Test("An app that changes its endpoint or domain registers the same phone anew at the next launch", arguments: Move.allCases)
        func movedAppRegistersAnew(_ move: Move) async throws {
            try app.launch()
            let installation = try await app.server.operation("MobilePush.ApplicationInstalled")

            try await app.quit()
            let moved = switch move {
            case .endpoint: try MBConfiguration(endpoint: "\(app.endpoint)-moved", domain: "api.example.com")
            case .domain: try MBConfiguration(endpoint: app.endpoint, domain: "api.example.org")
            }
            app.launch(moved)

            let next = try #require(try await app.server.operations("MobilePush.ApplicationInstalled", count: 2).last)
            #expect(next.endpoint == moved.endpoint)
            #expect(next.url.host == moved.domain)
            #expect(next.deviceUUID == installation.deviceUUID)
            #expect(next.bodyText == installation.bodyText)
            #expect(next.body["instanceId"] as? String != installation.body["instanceId"] as? String)
        }

        @Test("An app that changes any other setting is not registered again")
        func otherSettingsDoNotRegisterAgain() async throws {
            try app.launch()
            _ = try await app.server.operation("MobilePush.ApplicationInstalled")

            try await app.quit()
            app.launch(try otherSettings(shouldCreateCustomer: true))
            try await app.quit()
            app.launch(try otherSettings(shouldCreateCustomer: false))
            try await app.quit()

            #expect(app.server.operations.map(\.name) == ["MobilePush.ApplicationInstalled"])
        }

        private func otherSettings(shouldCreateCustomer: Bool) throws -> MBConfiguration {
            var settings = try MBConfiguration(
                endpoint: app.endpoint,
                domain: "api.example.com",
                operationsDomain: "anonymizer.example.com",
                previousInstallationId: "F47AC10B-58CC-4372-A567-0E02B2C3D479",
                previousDeviceUUID: "6BA7B810-9DAD-41D1-80B4-00C04FD430C8",
                subscribeCustomerIfCreated: true,
                shouldCreateCustomer: shouldCreateCustomer,
                imageLoadingMaxTimeInSeconds: 10,
                uuidDebugEnabled: false
            )
            settings.integrationFramework = "flutter/3.47.8; mindbox-flutter/2.16.0"
            return settings
        }
    }
}
