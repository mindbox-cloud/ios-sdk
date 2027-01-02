//
//  StartTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
import Mindbox

extension OneAtATime {
    @MainActor
    @Suite("Start of the app")
    struct StartTests {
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
            #expect(installation.endpoint == app.endpoint)
            #expect(installation.deviceUUID == deviceUUID)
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

        @Test("A push token that comes after the start reaches the server")
        func pushTokenReachesTheServer() async throws {
            try app.launch()
            let installation = try await app.server.operation("MobilePush.ApplicationInstalled")

            Mindbox.shared.apnsTokenUpdate(deviceToken: Data([0x0A, 0xBC, 0xDE, 0xF1]))

            let update = try await app.server.operation("MobilePush.ApplicationInfoUpdated")
            #expect(update.deviceUUID == installation.deviceUUID)
            let instanceId = try #require(installation.body["instanceId"] as? String)
            #expect(update.body["instanceId"] as? String == instanceId)
            #expect(update.bodyText == JSONText.of("""
            {
              "instanceId": "<UUID>",
              "version": 1,
              "isNotificationsEnabled": true,
              "tokens": [{"token": "0abcdef1", "notificationProvider": "APNS"}]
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
    }
}
