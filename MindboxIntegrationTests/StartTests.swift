//
//  StartTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
import Mindbox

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
        #expect(installation.body["version"] as? Int == 0)
        #expect(installation.body["isNotificationsEnabled"] as? Bool == true)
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
        #expect(update.body["version"] as? Int == 1)
        let tokens = try #require(update.body["tokens"] as? [[String: String]])
        #expect(tokens.map { $0["token"] } == ["0abcdef1"])
        #expect(tokens.map { $0["notificationProvider"]?.lowercased() } == ["apns"])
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
