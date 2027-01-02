//
//  ExpandedPushTests.swift
//  MindboxNotificationsIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Testing
import UIKit
import MindboxNotifications

@MainActor
@Suite("An expanded push", .tags(.notifications))
struct ExpandedPushTests {
    private let server = PushServer()
    private let service = MindboxNotificationService()
    private let size = CGSize(width: 30, height: 20)
    private let buttons = [
        ExpandedPush.Button(id: "9a2c9215-46cf-4af8-8a45-2ef7a5b6dd0a", text: "To the cart"),
        ExpandedPush.Button(id: "0c8d1f3e-52a7-4b19-8f6d-7e94b2a1c35f", text: "All sales")
    ]

    @Test("An expanded push shows its picture and its buttons", arguments: [Push.Format.current, .old])
    func expandedPushShowsPictureAndButtons(in format: Push.Format) async throws {
        let picture = try answerWithPicture()

        let content = try await show(.withButtons(from: server, in: format))
        let expanded = try ExpandedPush(content, size: size)

        #expect(expanded.screen.pngData() == picture.pngData())
        #expect(expanded.buttons == buttons)
    }

    @Test("An expanded push without buttons shows its picture")
    func expandedPushWithoutButtonsShowsPicture() async throws {
        let picture = try answerWithPicture()

        let content = try await show(.withPicture(from: server))
        let expanded = try ExpandedPush(content, size: size)

        #expect(expanded.screen.pngData() == picture.pngData())
        #expect(expanded.buttons.isEmpty)
    }

    @Test("An expanded push whose picture did not load still shows its buttons")
    func expandedPushWithoutPictureShowsButtons() async throws {
        server.answer(Push.picturePath, with: .status(404))

        let content = try await show(.withButtons(from: server, in: .current))

        #expect(content.attachments.isEmpty)
        #expect(try ExpandedPush(content, size: size).buttons == buttons)
    }

    private func answerWithPicture() throws -> UIImage {
        let picture = ExpandedPush.picture(of: size) { context in
            UIColor.orange.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        server.answer(Push.picturePath, with: .data(try #require(picture.pngData())))
        return picture
    }

    private func show(_ push: Push) async throws -> UNNotificationContent {
        try await callback("the push") { done in
            service.didReceive(push.request) { @Sendable content in done(content) }
        }
    }
}
