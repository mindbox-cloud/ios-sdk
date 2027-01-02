//
//  PushReadingTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
import Mindbox

extension OneAtATime.Pushes {
    @MainActor
    @Suite("Reading a push in the app")
    struct PushReadingTests {
        private nonisolated static let alert = #""alert": {"title": "Sale", "body": "Up to 50%"}, "sound": "default", "mutable-content": 1, "content-available": 0"#
        private nonisolated static let fields = """
        "clickUrl": "https://example.com/sale",
        "imageUrl": "https://example.com/picture.png",
        "payload": "kind=promo",
        "buttons": [{"text": "To the cart", "url": "https://example.com/cart", "uniqueKey": "9a2c9215-46cf-4af8-8a45-2ef7a5b6dd0a"}],
        "uniqueKey": "3f2a9c1e-7b4d-4e8a-9c21-5d6e7f809a1b"
        """

        init() async throws {
            _ = try await App()
        }

        @Test("The app reads the text, the link, the data and the buttons of a push, in the old format too", arguments: [
            "{\"aps\": {\(alert)}, \(fields)}",
            "{\"aps\": {\(alert), \(fields)}}"
        ])
        func appReadsThePush(_ push: String) throws {
            let userInfo = try userInfo(of: push)

            #expect(Mindbox.shared.isMindboxPush(userInfo: userInfo))
            let data = try #require(Mindbox.shared.getMindboxPushData(userInfo: userInfo))
            #expect(data.aps?.alert?.title == "Sale")
            #expect(data.aps?.alert?.body == "Up to 50%")
            #expect(data.clickUrl == "https://example.com/sale")
            #expect(data.imageUrl == "https://example.com/picture.png")
            #expect(data.payload == "kind=promo")
            #expect(data.uniqueKey == "3f2a9c1e-7b4d-4e8a-9c21-5d6e7f809a1b")
            let button = try #require(data.buttons?.first)
            #expect(data.buttons?.count == 1)
            #expect(button.text == "To the cart")
            #expect(button.url == "https://example.com/cart")
            #expect(button.uniqueKey == "9a2c9215-46cf-4af8-8a45-2ef7a5b6dd0a")
        }

        @Test("A push without a link, without a text or, in the old format, without a key is not taken for ours", arguments: [
            #"{"aps": {"alert": {"title": "New message", "body": "Hello"}}, "gcm.message_id": "1798842027275"}"#,
            #"{"aps": {"alert": {"title": "New message", "body": "Hello"}}, "uniqueKey": "3f2a9c1e"}"#,
            #"{"aps": {"alert": {"title": "New message"}}, "clickUrl": "https://example.com/chat", "uniqueKey": "3f2a9c1e"}"#,
            #"{"aps": {"alert": {"title": "New message", "body": "Hello"}, "clickUrl": "https://example.com/chat"}}"#,
            #"{"aps": {"alert": {"title": "New message", "body": "Hello"}, "uniqueKey": "3f2a9c1e"}}"#,
            #"{"aps": {"alert": {"title": "New message"}, "clickUrl": "https://example.com/chat", "uniqueKey": "3f2a9c1e"}}"#,
            "{}"
        ])
        func pushOfAnotherKindIsNotOurs(_ push: String) throws {
            let userInfo = try userInfo(of: push)

            #expect(!Mindbox.shared.isMindboxPush(userInfo: userInfo))
            #expect(Mindbox.shared.getMindboxPushData(userInfo: userInfo) == nil)
        }

        private func userInfo(of push: String) throws -> [AnyHashable: Any] {
            try #require(try JSONSerialization.jsonObject(with: Data(push.utf8)) as? [AnyHashable: Any])
        }
    }
}
