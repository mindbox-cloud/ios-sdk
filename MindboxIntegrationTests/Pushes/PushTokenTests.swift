//
//  PushTokenTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
import Mindbox

extension OneAtATime.Pushes {
    @MainActor
    @Suite("Push token")
    struct PushTokenTests {
        private let app: App

        init() async throws {
            app = try await App()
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
    }
}
