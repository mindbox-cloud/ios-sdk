//
//  MindboxNotificationContentTests.swift
//  MindboxNotificationsTests
//
//  Created by Sergei Semko on 8/13/24.
//  Copyright © 2024 Mindbox. All rights reserved.
//

import Testing
import Foundation
import UIKit
import UserNotifications
@testable import MindboxNotifications

@MainActor
@Suite("MindboxNotificationService (NotificationContent extension)", .tags(.notifications, .notificationContent))
struct MindboxNotificationContentTests {

    let service = MindboxNotificationService()
    let viewController = UIViewController()

    init() {
        service.isAnimatedImagesEnabled = { true }
    }

    @Test("didReceive wires up the view controller, image view and button actions")
    func didReceiveBuildsContentImageAndActions() throws {
        let content = NotificationTestFixtures.makeContent(
            userInfo: NotificationTestFixtures.currentFormatUserInfo(),
            title: "Test title",
            body: "Test description"
        )
        content.attachments = [try NotificationTestFixtures.makeImageAttachment()]
        let request = UNNotificationRequest(identifier: "test", content: content, trigger: nil)
        let notification = MockUNNotification(request: request)
        let context = MockExtensionContext()

        #expect(!notification.request.content.attachments.isEmpty)

        service.didReceive(notification: notification, viewController: viewController, extensionContext: context)

        #expect(service.viewController === viewController)
        #expect(service.context === context)

        #expect(service.context?.notificationActions.count == 2)
        let actionTitles = service.context?.notificationActions.map { $0.title }
        #expect(actionTitles?.contains("Documentation") == true)
        #expect(actionTitles?.contains("Button #1") == true)

        let imageView = viewController.view.subviews.first { $0 is UIImageView }
        #expect(imageView != nil, "The UIImageView should be added to the view controller")
    }

    @Test("A GIF attachment shows its first frame at once and then plays the next frames")
    func gifAttachmentStartsOnFirstFrameThenAnimates() async throws {
        try receive(NotificationTestFixtures.makeGIFAttachment(colors: [.red, .blue]))

        #expect(shownColor == .red)
        #expect(await waitUntil { shownColor == .blue })
    }

    @Test("A GIF plays as many times as the file asks for, once by default, and then stays on the last frame", arguments: [
        (loopCount: nil, plays: 1),
        (loopCount: 1, plays: 1),
        (loopCount: 2, plays: 2)
    ] as [(loopCount: Int?, plays: Int)])
    func gifFollowsLoopCountOfFile(loopCount: Int?, plays: Int) async throws {
        let endlessPush = Self()

        try receive(NotificationTestFixtures.makeGIFAttachment(colors: [.red, .blue], loopCount: loopCount))
        try endlessPush.receive(NotificationTestFixtures.makeGIFAttachment(colors: [.red, .blue], loopCount: 0))

        let shownColors = try await colorsShown(whileLooping: endlessPush)
        #expect(shownColors == Array(repeating: [.red, .blue], count: plays).flatMap { $0 })
    }

    @Test("An animated WebP plays as many times as the file asks for and then stays on the last frame", arguments: [1, 2])
    func webPFollowsLoopCountOfFile(plays: Int) async throws {
        let endlessPush = Self()

        try receive(NotificationTestFixtures.makeAnimatedWebPAttachment(colors: [.red, .blue], loopCount: plays))
        try endlessPush.receive(NotificationTestFixtures.makeAnimatedWebPAttachment(colors: [.red, .blue], loopCount: 0))

        let shownColors = try await colorsShown(whileLooping: endlessPush)
        #expect(shownColors == Array(repeating: [.red, .blue], count: plays).flatMap { $0 })
    }

    @Test(
        "An animation of 1920x1080 pixels plays, one row more keeps it on its first frame to spare extension memory",
        arguments: [
            { try NotificationTestFixtures.makeGIFAttachment(colors: [.red, .blue], loopCount: $0, size: $1) },
            { try NotificationTestFixtures.makeAnimatedWebPAttachment(colors: [.red, .blue], loopCount: $0, size: $1) }
        ] as [@Sendable (Int, CGSize) throws -> UNNotificationAttachment]
    )
    func animatesOnlyUpToPixelLimit(makeAttachment: @Sendable (Int, CGSize) throws -> UNNotificationAttachment) async throws {
        let pushAtLimit = Self()

        try receive(makeAttachment(1, CGSize(width: 1920, height: 1081)))
        try pushAtLimit.receive(makeAttachment(0, CGSize(width: 1920, height: 1080)))

        try #require(await waitUntil { pushAtLimit.shownColor == .blue })
        try #require(await waitUntil { pushAtLimit.shownColor == .red })
        #expect(shownColor == .red)
    }

    @Test("With auto-play of animated images turned off in the iOS settings a GIF stays on its first frame")
    func gifStaysOnFirstFrameWhenAnimatedImagesAreOff() async throws {
        let animatedPush = Self()
        service.isAnimatedImagesEnabled = { false }

        try receive(NotificationTestFixtures.makeGIFAttachment(colors: [.red, .blue]))
        try animatedPush.receive(NotificationTestFixtures.makeGIFAttachment(colors: [.red, .blue], loopCount: 0))

        try #require(await waitUntil { animatedPush.shownColor == .blue })
        try #require(await waitUntil { animatedPush.shownColor == .red })
        #expect(shownColor == .red)
    }

    @Test("A GIF above 3600x3600 pixels is left out, so the push keeps its text and buttons and no blank area")
    func gifTooLargeForExtensionMemoryIsLeftOut() async throws {
        let pushAtLimit = Self()
        let context = MockExtensionContext()
        let tooLargeGIF = try await NotificationTestFixtures.makeStripedGIFAttachmentOffMain(
            size: CGSize(width: 3600, height: 3601)
        )
        let gifAtLimit = try await NotificationTestFixtures.makeStripedGIFAttachmentOffMain(
            size: CGSize(width: 3600, height: 3600)
        )

        receive(tooLargeGIF, context: context)
        pushAtLimit.receive(gifAtLimit)

        #expect(imageViews(in: viewController).isEmpty)
        #expect(context.notificationActions.count == 2)
        #expect(pushAtLimit.imageViews(in: pushAtLimit.viewController).first?.image != nil)
    }

    @Test(
        "A WebP above 3600x3600 pixels, an animated one above 2400x2400, is left out: the push keeps its buttons and no blank area",
        arguments: [(isAnimated: false, side: 3600), (isAnimated: true, side: 2400)]
    )
    func webPTooLargeForExtensionMemoryIsLeftOut(isAnimated: Bool, side: Int) throws {
        let pushAtLimit = Self()
        let context = MockExtensionContext()
        let makeAttachment = { (size: CGSize) in
            isAnimated
                ? try NotificationTestFixtures.makeAnimatedWebPAttachment(colors: [.red, .blue], size: size)
                : try NotificationTestFixtures.makeStillWebPAttachment(size: size)
        }

        try receive(makeAttachment(CGSize(width: side, height: side + 1)), context: context)
        try pushAtLimit.receive(makeAttachment(CGSize(width: side, height: side)))

        #expect(imageViews(in: viewController).isEmpty)
        #expect(context.notificationActions.count == 2)
        #expect(pushAtLimit.imageViews(in: pushAtLimit.viewController).first?.image != nil)
    }

    @Test("A PNG has no GIF pixel limit: it takes half the memory and stays in the push")
    func largePNGIsShown() async throws {
        let largePNG = try await NotificationTestFixtures.makeStripedPNGAttachmentOffMain(
            size: CGSize(width: 3600, height: 3601)
        )

        receive(largePNG)

        #expect(imageViews(in: viewController).first?.image != nil)
    }

    @Test("The service does not keep the host view controller alive, so a dismissed GIF push stops animating")
    func serviceReleasesViewControllerAndGIFImageView() throws {
        weak var releasedController: UIViewController?
        weak var releasedImageView: UIImageView?

        try autoreleasepool {
            let controller = UIViewController()
            try receive(NotificationTestFixtures.makeGIFAttachment(colors: [.red, .blue]), in: controller)
            releasedController = controller
            releasedImageView = imageViews(in: controller).first
            try #require(releasedImageView != nil)
        }

        #expect(releasedController == nil)
        #expect(releasedImageView == nil)
    }

    @Test("Another push of the thread leaves the picture and the buttons of the open push alone")
    func anotherPushOfThreadDoesNotChangeOpenPush() throws {
        let contextOfAnother = MockExtensionContext()

        try receive(NotificationTestFixtures.makeGIFAttachment(colors: [.red, .blue]), requestIdentifier: "open")
        try receive(
            NotificationTestFixtures.makeGIFAttachment(colors: [.blue, .red]),
            requestIdentifier: "another",
            context: contextOfAnother
        )

        #expect(imageViews(in: viewController).count == 1)
        #expect(shownColor == .red)
        #expect(contextOfAnother.notificationActions.isEmpty)
    }

    @Test("An update of the open push replaces its GIF, so the old frames stop taking extension memory")
    func updateOfOpenPushReplacesGIF() throws {
        weak var firstImageView: UIImageView?

        try autoreleasepool {
            try receive(NotificationTestFixtures.makeGIFAttachment(colors: [.red, .blue]), requestIdentifier: "open")
            firstImageView = imageViews(in: viewController).first
            try #require(firstImageView != nil)
            try receive(NotificationTestFixtures.makeGIFAttachment(colors: [.blue, .red]), requestIdentifier: "open")
        }

        #expect(imageViews(in: viewController).count == 1)
        #expect(shownColor == .blue)
        #expect(firstImageView == nil)
    }

    @Test("didReceive creates actions but no image view when there is no attachment")
    func didReceiveButtonsNoAttachment() {
        let request = NotificationTestFixtures.makeRequest(userInfo: NotificationTestFixtures.currentFormatUserInfo())
        let notification = MockUNNotification(request: request)
        let context = MockExtensionContext()

        service.didReceive(notification: notification, viewController: viewController, extensionContext: context)

        #expect(service.context?.notificationActions.count == 2)
        let hasImageView = viewController.view.subviews.contains { $0 is UIImageView }
        #expect(!hasImageView)
    }

    @Test("didReceive creates no actions when the payload has no buttons")
    func didReceiveNoButtons() {
        let request = NotificationTestFixtures.makeRequest(
            userInfo: NotificationTestFixtures.currentFormatUserInfo(includeButtons: false)
        )
        let notification = MockUNNotification(request: request)
        let context = MockExtensionContext()

        service.didReceive(notification: notification, viewController: viewController, extensionContext: context)

        #expect(service.context?.notificationActions.isEmpty == true)
    }

    @Test("didReceive without an extension context creates no actions and does not crash")
    func didReceiveNilContext() {
        let request = NotificationTestFixtures.makeRequest(userInfo: NotificationTestFixtures.currentFormatUserInfo())
        let notification = MockUNNotification(request: request)

        service.didReceive(notification: notification, viewController: viewController, extensionContext: nil)

        #expect(service.context == nil)
        #expect(service.viewController === viewController)
    }

    private func receive(
        _ attachment: UNNotificationAttachment,
        requestIdentifier: String = "test",
        in viewController: UIViewController? = nil,
        context: MockExtensionContext = MockExtensionContext()
    ) {
        let content = NotificationTestFixtures.makeContent(userInfo: NotificationTestFixtures.currentFormatUserInfo())
        content.attachments = [attachment]
        let request = UNNotificationRequest(identifier: requestIdentifier, content: content, trigger: nil)
        service.didReceive(
            notification: MockUNNotification(request: request),
            viewController: viewController ?? self.viewController,
            extensionContext: context
        )
    }

    private func imageViews(in viewController: UIViewController) -> [UIImageView] {
        viewController.view.subviews.compactMap { $0 as? UIImageView }
    }

    private enum ShownColor {
        case red, blue, other

        init?(of image: UIImage?) {
            guard let frame = image?.cgImage,
                  let context = CGContext(
                    data: nil,
                    width: 1,
                    height: 1,
                    bitsPerComponent: 8,
                    bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return nil }
            context.draw(frame, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            guard let pixel = context.makeImage()?.dataProvider?.data as Data? else { return nil }
            switch (pixel[0], pixel[2]) {
            case (200..., ..<60): self = .red
            case (..<60, 200...): self = .blue
            default: self = .other
            }
        }
    }

    @MainActor
    private final class ShownColorHistory {
        private(set) var colors: [ShownColor?] = []
        private var observation: NSKeyValueObservation?

        init(of imageView: UIImageView) {
            observation = imageView.observe(\.image, options: .initial) { [weak self] imageView, _ in
                MainActor.assumeIsolated {
                    self?.append(ShownColor(of: imageView.image))
                }
            }
        }

        private func append(_ color: ShownColor?) {
            if colors.last != color {
                colors.append(color)
            }
        }
    }

    private var shownColor: ShownColor? {
        ShownColor(of: imageViews(in: viewController).first?.image)
    }

    private func colorsShown(whileLooping endlessPush: Self) async throws -> [ShownColor?] {
        let history = try ShownColorHistory(of: #require(imageViews(in: viewController).first))
        let endlessHistory = try ShownColorHistory(of: #require(endlessPush.imageViews(in: endlessPush.viewController).first))
        try #require(await waitUntil { endlessHistory.colors.filter { $0 == .red }.count >= 5 })
        return history.colors
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(120)
        while !condition() {
            guard Date() < deadline else { return false }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return true
    }
}
