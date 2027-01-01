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
        #expect(server.hasAnswered(Push.picturePath))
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

    @Test("A push waits for the server to answer its delivery")
    func pushWaitsForTheDelivery() async throws {
        defer { AppGroup.removeDeliveryConfirmations() }
        server.answer(Push.deliveredPath, with: .status(200))
        server.holdAnswers(to: Push.deliveredPath)

        async let isAnsweredWhenShown = isDeliveryAnsweredWhenShown()
        try await server.waitForRequest(to: Push.deliveredPath)
        try await showPushWithoutDelivery()
        server.releaseAnswers(to: Push.deliveredPath)

        #expect(try await isAnsweredWhenShown)
        #expect(server.requests(to: Push.deliveredPath).first?.httpMethod == "POST")
    }

    @Test("A push is shown when the server refuses its delivery")
    func pushWithRefusedDeliveryIsShown() async throws {
        defer { AppGroup.removeDeliveryConfirmations() }
        server.answer(Push.deliveredPath, with: .status(404))

        let shown = try await show(.withDeliveredUrl(to: server))

        #expect(shown.title == "Your code")
        #expect(shown.body == "1234")
        #expect(server.hasAnswered(Push.deliveredPath))
    }

    @Test("An extension that shows pushes by itself confirms the delivery")
    func extensionWithOwnCodeConfirmsDelivery() async throws {
        defer { AppGroup.removeDeliveryConfirmations() }
        server.answer(Push.deliveredPath, with: .status(200))
        let push = try Push.withDeliveredUrl(to: server)

        let isAnswered = try await callback("the end of the confirmation") { done in
            service.pushDelivered(push.request) { @Sendable [server] in done(server.hasAnswered(Push.deliveredPath)) }
        }

        #expect(isAnswered)
        #expect(server.requests(to: Push.deliveredPath).first?.httpMethod == "POST")
    }

    @Test("A push in the old format is shown, confirmed and read by the app")
    func pushInOldFormatWorks() async throws {
        defer { AppGroup.removeDeliveryConfirmations() }
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).pngData { _ in }
        server.answer(Push.picturePath, with: .data(picture))
        server.answer(Push.deliveredPath, with: .status(200))
        let push = try Push.inOldFormat(from: server)

        let shown = try await show(push)

        #expect(shown.title == "Sale")
        #expect(shown.body == "Up to 50%")
        #expect(shown.pictures == [picture])
        #expect(server.hasAnswered(Push.deliveredPath))
        #expect(service.isMindboxPush(userInfo: push.userInfo))
        let data = try #require(service.getMindboxPushData(userInfo: push.userInfo))
        #expect(data.clickUrl == "https://example.com/sale")
        #expect(data.payload == "kind=promo")
        #expect(data.uniqueKey == "3f2a9c1e-7b4d-4e8a-9c21-5d6e7f809a1b")
        #expect(data.buttons?.map(\.url) == ["https://example.com/cart"])
    }

    @Test("A push of another service is shown with its text and is not taken for ours")
    func pushOfAnotherServiceIsNotOurs() async throws {
        let push = try Push.ofAnotherService()

        let shown = try await show(push)

        #expect(shown.title == "New message")
        #expect(shown.body == "Hello")
        #expect(!service.isMindboxPush(userInfo: push.userInfo))
        #expect(service.getMindboxPushData(userInfo: push.userInfo) == nil)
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

    private func isDeliveryAnsweredWhenShown() async throws -> Bool {
        let push = try Push.withDeliveredUrl(to: server)
        return try await callback("the push") { done in
            service.didReceive(push.request) { @Sendable [server] _ in done(server.hasAnswered(Push.deliveredPath)) }
        }
    }

    private func showPushWithoutDelivery() async throws {
        server.answer(Push.picturePath, with: .status(404))
        let push = try Push.withPicture(from: server)
        let _: Void = try await callback("the push without a delivery") { done in
            MindboxNotificationService().didReceive(push.request) { @Sendable _ in done(()) }
        }
    }

    private func show(_ push: Push) async throws -> ShownPush {
        try await callback("the push") { done in
            service.didReceive(push.request) { @Sendable content in done(ShownPush(content)) }
        }
    }
}
