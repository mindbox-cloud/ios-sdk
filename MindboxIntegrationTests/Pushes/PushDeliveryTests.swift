//
//  PushDeliveryTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
import Mindbox

extension OneAtATime.Pushes {
    @MainActor
    @Suite("Delivery of a push")
    struct PushDeliveryTests {
        @Test("A delivery the push extension could not confirm is confirmed by the app at its next start")
        func appConfirmsTheDeliveryLeftByTheExtension() async throws {
            let app = try await App(folder: .sharedWithPushExtension)
            let deliveredUrl = "https://\(app.endpoint)/mp/t/delivered/3f2a9c1e7b4d4e8a9c215d6e7f809a1b/2.qMjTNn8hlmWKRxOeZc3kLA"
            try app.launch()
            try await app.quit()

            app.server.isDown = true
            let shownAt = Date()
            try await PushExtension.showPush(deliveredUrl: deliveredUrl)
            let refused = app.server.operations("Push.Delivered")

            app.server.isDown = false
            try app.launch()

            let deliveries = try await app.server.operations("Push.Delivered", count: refused.count + 1)
            let confirmed = try #require(deliveries.last)
            #expect(confirmed.url.absoluteString.hasPrefix(deliveredUrl))
            let sinceThePush = try #require(confirmed.parameter("dateTimeOffset").flatMap(Double.init))
            #expect(sinceThePush > 0)
            #expect(sinceThePush <= (Date().timeIntervalSince(shownAt) * 1000).rounded(.up))
            #expect(!refused.isEmpty)
        }

        @Test("A delivery left by the previous version of the app is confirmed after the update, with the time since the push came")
        func deliveryOfThePreviousVersionIsConfirmed() async throws {
            let app = try await App()
            let hour = 3_600_000
            try app.launch()
            try await app.quit()
            try app.leaveDelivery(record(of: 1, on: app, receivedBefore: hour))

            try app.launch()

            let delivery = try await app.server.operation("Push.Delivered")
            let passed = try #require(delivery.parameter("dateTimeOffset").flatMap(Int.init))
            #expect((hour..<2 * hour).contains(passed))
            #expect(delivery.bodyText == JSONText.of("{}"))
            let version = Mindbox.shared.sdkVersion
            #expect(delivery.headers["Mindbox-Integration"] == "iOS-SDK")
            #expect(delivery.headers["Mindbox-Integration-Version"] == version)
            #expect(delivery.headers["Content-Type"] == "application/json; charset=utf-8")
            #expect(delivery.headers["User-Agent"]?.hasPrefix("mindbox.sdk/\(version) (iOS ") == true)
        }

        @Test("A delivery that comes while the app runs is confirmed when the user returns to it, and each delivery is confirmed once")
        func deliveryIsConfirmedOnReturnToTheApp() async throws {
            let app = try await App()
            try app.leaveDelivery(record(of: 1, on: app, receivedBefore: 2000))
            try app.launch()
            _ = try await app.server.operation("Push.Delivered")

            try app.leaveDelivery(record(of: 2, on: app, receivedBefore: 1000))
            app.becomeActive()

            let deliveries = try await app.server.operations("Push.Delivered", count: 2)
            #expect(deliveries.map(\.url.lastPathComponent) == ["1", "2"])
        }

        private func record(of push: Int, on app: App, receivedBefore milliseconds: Int) -> String {
            let url = "https://\(app.endpoint)/mp/t/delivered/3f2a9c1e7b4d4e8a9c215d6e7f809a1b/\(push)"
            let receivedAt = Int(Date().timeIntervalSince1970 * 1000) - milliseconds
            return """
            {"version": 1, "url": "\(url)", "receivedAt": \(receivedAt), "lastAttemptAt": \(receivedAt + 500), "lastStatusCode": 500}
            """
        }
    }
}
