//
//  PushDeliveryTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing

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
    }
}
