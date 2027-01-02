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
@Suite("A push on the phone", .tags(.notifications))
struct PushTests {
    private let server = PushServer()
    private let service = MindboxNotificationService()

    enum Picture: String, CaseIterable {
        case png
        case jpg
        case gif

        var data: Data? {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
            return switch self {
            case .png: image.pngData()
            case .jpg: image.jpegData(compressionQuality: 1)
            case .gif: Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")
            }
        }
    }

    @Test("A push is shown with its text and picture", arguments: Picture.allCases)
    func pushIsShownWithPicture(_ picture: Picture) async throws {
        let data = try #require(picture.data)
        server.answer(Push.picturePath, with: .data(data))

        let shown = try await show(.withPicture(from: server))

        #expect(shown.title == "Sale")
        #expect(shown.body == "Up to 50%")
        #expect(shown.category == "MindBoxCategoryIdentifier")
        #expect(shown.pictures == [data])
        #expect(shown.pictureTypes == [picture.rawValue])
    }

    @Test("A push whose picture does not load is shown with its text", arguments: [
        PushServer.Answer.data(Data("<html>Not found</html>".utf8)),
        .noConnection
    ])
    func pushWithoutItsPictureIsShown(answer: PushServer.Answer) async throws {
        server.answer(Push.picturePath, with: answer)

        let shown = try await show(.withPicture(from: server))

        #expect(shown.title == "Sale")
        #expect(shown.body == "Up to 50%")
        #expect(shown.category == "MindBoxCategoryIdentifier")
        #expect(shown.pictures.isEmpty)
        #expect(server.hasAnswered(Push.picturePath))
    }

    @Test("A push with nothing to load or to confirm is shown with its text")
    func pushWithTextOnlyIsShown() async throws {
        let push = try Push(#"{"aps": {"alert": {"title": "Sale", "body": "Up to 50%"}}, "clickUrl": "https://example.com/sale", "uniqueKey": "3f2a9c1e"}"#)

        let shown = try await show(push)

        #expect(shown.title == "Sale")
        #expect(shown.body == "Up to 50%")
        #expect(shown.category == "MindBoxCategoryIdentifier")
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
        #expect(shown.category == "MindBoxCategoryIdentifier")
        #expect(shown.pictures.isEmpty)
    }

    enum Extension {
        case showsWithSDK
        case showsByItself
    }

    @Test("A push waits for the server to answer its delivery", arguments: [Extension.showsWithSDK, .showsByItself])
    func pushWaitsForTheDelivery(in pushExtension: Extension) async throws {
        server.answer(Push.deliveredPath, with: .status(200))
        server.holdAnswers(to: Push.deliveredPath)

        async let isAnsweredWhenShown = isDeliveryAnsweredWhenShown(by: pushExtension)
        try await server.waitForRequest(to: Push.deliveredPath)
        try await showPushWithoutDelivery()
        server.releaseAnswers(to: Push.deliveredPath)

        #expect(try await isAnsweredWhenShown)
        #expect(server.requests(to: Push.deliveredPath).first?.httpMethod == "POST")
    }

    @Test("A push is shown when the server refuses its delivery")
    func pushWithRefusedDeliveryIsShown() async throws {
        server.answer(Push.deliveredPath, with: .status(404))

        let shown = try await show(.withDeliveredUrl(to: server))

        #expect(shown.title == "Your code")
        #expect(shown.body == "1234")
        try await server.waitForRequest(to: Push.deliveredPath)
    }

    @Test("A push in the old format is shown with its picture and confirmed")
    func pushInOldFormatWorks() async throws {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).pngData { _ in }
        server.answer(Push.picturePath, with: .data(picture))
        server.answer(Push.deliveredPath, with: .status(200))

        let shown = try await show(.inOldFormat(from: server))

        #expect(shown.title == "Sale")
        #expect(shown.body == "Up to 50%")
        #expect(shown.pictures == [picture])
        try await server.waitForRequest(to: Push.deliveredPath)
    }

    @Test("A push without a link, without a text or, in the old format, without a key is shown with its own text and is not taken for ours", arguments: [
        (push: #"{"aps": {"alert": {"title": "New message", "body": "Hello"}, "mutable-content": 1}, "gcm.message_id": "1798842027275"}"#, text: "Hello"),
        (push: #"{"aps": {"alert": {"title": "New message", "body": "Hello"}}, "uniqueKey": "3f2a9c1e"}"#, text: "Hello"),
        (push: #"{"aps": {"alert": {"title": "New message"}}, "clickUrl": "https://example.com/chat", "uniqueKey": "3f2a9c1e"}"#, text: ""),
        (push: #"{"aps": {"alert": {"title": "New message", "body": "Hello"}, "clickUrl": "https://example.com/chat"}}"#, text: "Hello"),
        (push: #"{"aps": {"alert": {"title": "New message"}, "clickUrl": "https://example.com/chat", "uniqueKey": "3f2a9c1e"}}"#, text: "")
    ])
    func pushOfAnotherKindIsNotOurs(json: String, text: String) async throws {
        let push = try Push(json)

        let shown = try await show(push)

        #expect(shown.title == "New message")
        #expect(shown.body == text)
        #expect(!service.isMindboxPush(userInfo: push.userInfo))
        #expect(service.getMindboxPushData(userInfo: push.userInfo) == nil)
    }

    @Test("The app reads the text, the link, the data and the buttons of a push, in the old format too", arguments: [Push.Format.current, .old])
    func appReadsThePush(in format: Push.Format) throws {
        let push = try Push.withButtons(from: server, in: format)

        #expect(service.isMindboxPush(userInfo: push.userInfo))
        let data = try #require(service.getMindboxPushData(userInfo: push.userInfo))
        #expect(data.aps?.alert?.title == "Sale")
        #expect(data.aps?.alert?.body == "Up to 50%")
        #expect(data.aps?.sound == "default")
        #expect(data.aps?.mutableContent == 1)
        #expect(data.aps?.contentAvailable == 0)
        #expect(data.clickUrl == "https://example.com/sale")
        #expect(data.imageUrl == "https://\(server.host)\(Push.picturePath)")
        #expect(data.payload == "kind=promo")
        #expect(data.uniqueKey == "dc546afd-3e95-467d-bb1d-fcc56754b74b")
        #expect(data.buttons?.map(\.text) == ["To the cart", "All sales"])
        #expect(data.buttons?.map(\.url) == ["https://example.com/cart", "https://example.com/sales"])
        #expect(data.buttons?.map(\.uniqueKey) == ["9a2c9215-46cf-4af8-8a45-2ef7a5b6dd0a", "0c8d1f3e-52a7-4b19-8f6d-7e94b2a1c35f"])
    }

    private func isDeliveryAnsweredWhenShown(by pushExtension: Extension) async throws -> Bool {
        let push = try Push.withDeliveredUrl(to: server)
        let service = MindboxNotificationService.withoutTimeLimit()
        return try await callback("the push") { done in
            let show = { @Sendable [server] in done(server.hasAnswered(Push.deliveredPath)) }
            switch pushExtension {
            case .showsWithSDK: service.didReceive(push.request) { @Sendable _ in show() }
            case .showsByItself: service.pushDelivered(push.request, completion: show)
            }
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
