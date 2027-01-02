//
//  PushClickTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Testing
import UserNotifications
import Mindbox

extension OneAtATime.Pushes {
    @MainActor
    @Suite("Tap on a push")
    struct PushClickTests {
        private nonisolated static let push = "3f2a9c1e-7b4d-4e8a-9c21-5d6e7f809a1b"
        private nonisolated static let button = "9a2c9215-46cf-4af8-8a45-2ef7a5b6dd0a"
        private static let laterPush = "0c8d1f3e-52a7-4b19-8f6d-7e94b2a1c35f"
        private nonisolated static let current = #"{"aps": {"alert": {"title": "Sale", "body": "Up to 50%"}}, "uniqueKey": "\#(push)"}"#
        private nonisolated static let old = #"{"aps": {"alert": {"title": "Sale", "body": "Up to 50%"}, "uniqueKey": "\#(push)"}}"#
        private nonisolated static let ofAnotherService = #"{"aps": {"alert": {"title": "New message", "body": "Hello"}}, "gcm.message_id": "1798842027275"}"#

        private let app: App

        init() async throws {
            app = try await App()
            try app.launch()
            _ = try await app.server.operation("MobilePush.ApplicationInstalled")
        }

        @Test("A tap on a push or on its button reaches the server as one click on it", arguments: [
            (push: current, action: UNNotificationDefaultActionIdentifier, click: ["messageUniqueKey": push]),
            (push: current, action: button, click: ["messageUniqueKey": push, "buttonUniqueKey": button]),
            (push: old, action: button, click: ["messageUniqueKey": push, "buttonUniqueKey": button])
        ])
        func tapIsAClick(push: String, action: String, click: [String: String]) async throws {
            Mindbox.shared.pushClicked(response: try tap(on: push, action: action))

            #expect(try await clicksBeforeTheLaterOne(count: 1) == [click])
        }

        @Test("A click the app reports by the keys of the push and its button reaches the server")
        func clickByKeysReachesTheServer() async throws {
            Mindbox.shared.pushClicked(uniqueKey: Self.push, buttonUniqueKey: Self.button)

            let clicks = try await clicksBeforeTheLaterOne(count: 1)
            #expect(clicks == [["messageUniqueKey": Self.push, "buttonUniqueKey": Self.button]])
        }

        @Test("A tap on a push of another service and a push swiped away are not clicks", arguments: [
            (push: ofAnotherService, action: UNNotificationDefaultActionIdentifier),
            (push: current, action: UNNotificationDismissActionIdentifier)
        ])
        func notAClick(push: String, action: String) async throws {
            Mindbox.shared.pushClicked(response: try tap(on: push, action: action))

            #expect(try await clicksBeforeTheLaterOne(count: 0).isEmpty)
        }

        @Test("A tap that starts the app reaches the server, though it is reported before the SDK is initialized")
        func tapBeforeTheStartReachesTheServer() async throws {
            try await app.quit()

            Mindbox.shared.pushClicked(response: try tap(on: Self.current, action: UNNotificationDefaultActionIdentifier))
            try app.launch()

            #expect(try await clicksBeforeTheLaterOne(count: 1) == [["messageUniqueKey": Self.push]])
        }

        @Test("A tap on a push is one visit, from the push: the opening of the app is not counted as one more")
        func tapIsOneVisit() async throws {
            Mindbox.shared.track(.push(try tap(on: Self.current, action: UNNotificationDefaultActionIdentifier)))
            app.becomeActive()
            try await app.quit()

            let visits = app.server.operations("mobile-track-visit")
            #expect(visits.map { $0.body["source"] as? String } == ["push"])
        }

        private func clicksBeforeTheLaterOne(count: Int) async throws -> [[String: String]] {
            Mindbox.shared.pushClicked(uniqueKey: Self.laterPush)
            var clicks = try await app.server.operations("MobilePush.TrackClick", count: count + 1).map { $0.body as? [String: String] ?? [:] }
            #expect(clicks.popLast() == ["messageUniqueKey": Self.laterPush])
            return clicks
        }

        private func tap(on push: String, action: String) throws -> UNNotificationResponse {
            let content = UNMutableNotificationContent()
            content.userInfo = try #require(try JSONSerialization.jsonObject(with: Data(push.utf8)) as? [AnyHashable: Any])
            return try TappedPush.make(with: content, action: action)
        }
    }
}
