//
//  DeviceUUIDTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
import Mindbox

extension OneAtATime.Start {
    @MainActor
    @Suite("deviceUUID the app asks for")
    struct DeviceUUIDTests {
        private let app: App

        init() async throws {
            app = try await App()
        }

        @Test("An app that asks for deviceUUID before the first start gets it once, and may ask for the push token from that answer")
        func appWaitsForDeviceUUID() async throws {
            let told = AsyncStream<String>.makeStream()
            let _: Void = try await callback("deviceUUID and the push token") { done in
                Mindbox.shared.getDeviceUUID { @Sendable deviceUUID in
                    told.continuation.yield(deviceUUID)
                    Mindbox.shared.getAPNSToken { @Sendable token in
                        told.continuation.yield(token)
                        done(())
                    }
                }
                try app.launch()
                Mindbox.shared.apnsTokenUpdate(deviceToken: Data([0x0A]))
            }
            try await app.quit()
            told.continuation.finish()

            var answers: [String] = []
            for await answer in told.stream { answers.append(answer) }
            #expect(answers == [try #require(app.server.operations.first?.deviceUUID), "0a"])
        }

        @Test("An app that asks for deviceUUID at the next launch gets it at once")
        func storedDeviceUUIDIsGivenAtOnce() async throws {
            try app.launch()
            let installation = try await app.server.operation("MobilePush.ApplicationInstalled")
            try await app.relaunch()

            let told = AsyncStream<String>.makeStream()
            Mindbox.shared.getDeviceUUID { @Sendable deviceUUID in told.continuation.yield(deviceUUID) }
            told.continuation.finish()

            var answers: [String] = []
            for await answer in told.stream { answers.append(answer) }
            #expect(answers == [installation.deviceUUID])
        }

        @Test("An app whose first start was cut off is registered under the deviceUUID it has already got")
        func cutOffStartKeepsDeviceUUID() async throws {
            try app.launch()
            let first = try await app.server.operation("MobilePush.ApplicationInstalled")
            try await app.quit()
            app.forgetRegistration()

            try app.launch()

            let next = try #require(try await app.server.operations("MobilePush.ApplicationInstalled", count: 2).last)
            #expect(next.deviceUUID == first.deviceUUID)
        }
    }
}
