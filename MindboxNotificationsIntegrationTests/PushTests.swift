//
//  PushTests.swift
//  MindboxNotificationsIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Testing
import UIKit
import MindboxNotifications

@MainActor
@Suite("A push on the phone")
struct PushTests {
    private let server = PushServer()
    private let service = MindboxNotificationService()

    @Test("A push is shown with its text and picture")
    func pushIsShownWithPicture() async throws {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).pngData { _ in }
        server.answer(Push.picturePath, with: .data(picture))

        let shown = try await show(.withPicture(from: server))

        #expect(shown.title == "Sale")
        #expect(shown.body == "Up to 50%")
        #expect(shown.category == "MindBoxCategoryIdentifier")
        #expect(shown.pictures == [picture])
    }

    @Test("A push whose picture is broken is shown with its text")
    func pushWithBrokenPictureIsShown() async throws {
        server.answer(Push.picturePath, with: .data(Data("<html>Not found</html>".utf8)))

        let shown = try await show(.withPicture(from: server))

        #expect(shown.title == "Sale")
        #expect(shown.body == "Up to 50%")
        #expect(shown.pictures.isEmpty)
        #expect(server.requests(to: Push.picturePath).count == 1)
    }

    @Test("When the time of the system runs out, a push is shown without waiting for its picture")
    func pushIsShownWhenTimeRunsOut() async throws {
        server.answer(Push.picturePath, with: .nothing)

        async let push = show(.withPicture(from: server))
        try await server.waitForRequest(to: Push.picturePath)
        service.serviceExtensionTimeWillExpire()

        let shown = try await push
        #expect(shown.title == "Sale")
        #expect(shown.body == "Up to 50%")
        #expect(shown.pictures.isEmpty)
    }

    @Test("The server learns of the delivery before the push is shown")
    func serverLearnsOfDelivery() async throws {
        server.answer(Push.deliveredPath, with: .status(200))
        let push = try Push.withDeliveredUrl(to: server)

        let receivedBeforeShown = try await callback("the push") { done in
            service.didReceive(push.request) { @Sendable [server] _ in done(server.requests(to: Push.deliveredPath)) }
        }

        #expect(receivedBeforeShown.first?.httpMethod == "POST")
        try AppGroup.removeDeliveryConfirmations()
    }

    @Test("The app reads the link, the data and the buttons of a push")
    func appReadsThePush() throws {
        let push = try Push("""
        {
          "aps": {"alert": {"title": "Sale", "body": "Up to 50%"}, "sound": "default", "mutable-content": 1, "content-available": 0},
          "clickUrl": "https://example.com/sale",
          "imageUrl": "https://example.com/picture.png",
          "payload": "kind=promo",
          "buttons": [{"text": "To the cart", "url": "https://example.com/cart", "uniqueKey": "9a2c9215-46cf-4af8-8a45-2ef7a5b6dd0a"}],
          "uniqueKey": "dc546afd-3e95-467d-bb1d-fcc56754b74b"
        }
        """)

        #expect(service.isMindboxPush(userInfo: push.userInfo))
        let data = try #require(service.getMindboxPushData(userInfo: push.userInfo))
        #expect(data.aps?.alert?.title == "Sale")
        #expect(data.aps?.alert?.body == "Up to 50%")
        #expect(data.clickUrl == "https://example.com/sale")
        #expect(data.imageUrl == "https://example.com/picture.png")
        #expect(data.payload == "kind=promo")
        #expect(data.uniqueKey == "dc546afd-3e95-467d-bb1d-fcc56754b74b")
        #expect(data.buttons?.map(\.text) == ["To the cart"])
        #expect(data.buttons?.map(\.url) == ["https://example.com/cart"])
        #expect(data.buttons?.map(\.uniqueKey) == ["9a2c9215-46cf-4af8-8a45-2ef7a5b6dd0a"])
    }

    private func show(_ push: Push) async throws -> ShownPush {
        try await callback("the push") { done in
            service.didReceive(push.request) { @Sendable content in done(ShownPush(content)) }
        }
    }
}
