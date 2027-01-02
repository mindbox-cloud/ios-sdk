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

        @Test("A new push token reaches the server, and the same one is not sent again at the next launch")
        func onlyANewTokenIsSent() async throws {
            try app.launch()
            _ = try await app.server.operation("MobilePush.ApplicationInstalled")
            Mindbox.shared.apnsTokenUpdate(deviceToken: Data([0x0A]))
            _ = try await app.server.operation("MobilePush.ApplicationInfoUpdated")

            try await app.relaunch()
            Mindbox.shared.apnsTokenUpdate(deviceToken: Data([0x0A]))
            Mindbox.shared.apnsTokenUpdate(deviceToken: Data([0x0B]))
            try await app.quit()

            let updates = app.server.operations("MobilePush.ApplicationInfoUpdated")
            #expect(updates.map(\.pushTokens) == [["0a"], ["0b"]])
            #expect(updates.map { $0.body["version"] as? Int } == [1, 2])
        }

        @Test("A push token that comes before the first start of the SDK goes to the server with the registration of the app")
        func earlyTokenGoesWithTheRegistration() async throws {
            Mindbox.shared.apnsTokenUpdate(deviceToken: Data([0x0A]))
            try app.launch()

            #expect(try await app.server.operation("MobilePush.ApplicationInstalled").pushTokens == ["0a"])
        }

        @Test("An app that asks for the push token before it has come gets it once, when it comes")
        func appWaitsForTheToken() async throws {
            let tokens = AsyncStream<String>.makeStream()
            let _: Void = try await callback("the push token") { done in
                Mindbox.shared.getAPNSToken { @Sendable token in
                    tokens.continuation.yield(token)
                    done(())
                }
                try app.launch()
                Mindbox.shared.apnsTokenUpdate(deviceToken: Data([0x0A]))
            }

            Mindbox.shared.apnsTokenUpdate(deviceToken: Data([0x0B]))
            try await app.quit()
            tokens.continuation.finish()

            var told: [String] = []
            for await token in tokens.stream { told.append(token) }
            #expect(told == ["0a"])
        }

        @Test("An app that asks for the push token at the next launch gets it at once")
        func storedTokenIsGivenAtOnce() async throws {
            let tokens = AsyncStream<String>.makeStream()
            Mindbox.shared.apnsTokenUpdate(deviceToken: Data([0x0A]))
            try app.launch()
            try await app.relaunch()

            Mindbox.shared.getAPNSToken { @Sendable token in tokens.continuation.yield(token) }
            tokens.continuation.finish()

            var told: [String] = []
            for await token in tokens.stream { told.append(token) }
            #expect(told == ["0a"])
        }
    }
}

private extension ServerRequest {
    var pushTokens: [String?]? {
        (body["tokens"] as? [[String: Any]])?.map { $0["token"] as? String }
    }
}
